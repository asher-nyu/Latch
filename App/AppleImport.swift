import Foundation

/// Parses an explicitly selected CSV export. No file or Keychain access.
nonisolated enum AppleImport {
    struct Entry: Sendable {
        let origin: String
        let username: String
        let password: String
    }

    struct Result: Sendable {
        let entries: [Entry]
        let skipped: Int
    }

    enum ImportError: LocalizedError {
        case tooLarge
        case invalidCSV
        case missingColumns

        var errorDescription: String? {
            switch self {
            case .tooLarge: "Choose a smaller export of up to 16 MB."
            case .invalidCSV: "Choose a valid UTF-8 CSV file."
            case .missingColumns: "The CSV needs one URL, Username, and Password column each."
            }
        }
    }

    private struct Account: Hashable {
        let origin: String
        let username: String
    }

    static func parse(data: Data) throws -> Result {
        guard data.count <= 16 * 1024 * 1024 else { throw ImportError.tooLarge }
        guard let source = String(data: data, encoding: .utf8), !source.utf8.contains(0) else {
            throw ImportError.invalidCSV
        }
        var csv = CSVReader(source)
        guard let header = try csv.nextRow() else { throw ImportError.missingColumns }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func column(_ aliases: String...) throws -> Int {
            let matches = names.indices.filter { aliases.contains(names[$0]) }
            guard matches.count == 1 else { throw ImportError.missingColumns }
            return matches[0]
        }
        let url = try column("url", "website")
        let username = try column("username", "user name")
        let password = try column("password")

        var review = Review()
        while let row = try csv.nextRow() {
            guard row.count == header.count, let origin = Site.origin(row[url]) else {
                review.skip()
                continue
            }
            review.add(origin: origin, username: row[username], password: row[password])
        }
        return review.result
    }

    /// Exclude ambiguous accounts before presenting the CSV for review.
    struct Review {
        private var rows = 0
        private var entries = [Entry]()
        private var indexByAccount = [Account: Int]()
        private var conflicts = Set<Int>()

        mutating func skip() { rows += 1 }

        mutating func add(origin: String, username: String, password: String) {
            rows += 1
            guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  username.utf8.count <= 1024, (1...8192).contains(password.utf8.count),
                  !username.utf8.contains(0), !password.utf8.contains(0) else { return }

            let account = Account(origin: origin, username: username)
            if let index = indexByAccount[account] {
                // An export can't tell us which of two different passwords is current.
                if !entries[index].password.utf8.elementsEqual(password.utf8) {
                    conflicts.insert(index)
                }
                return
            }
            indexByAccount[account] = entries.count
            entries.append(Entry(origin: origin, username: username, password: password))
        }

        var result: Result {
            let accepted = entries.indices.compactMap { conflicts.contains($0) ? nil : entries[$0] }
            return Result(entries: accepted, skipped: rows - accepted.count)
        }
    }

    /// Iterate one record at a time. Parsing Unicode scalars keeps line endings
    /// inside quoted fields intact, including CRLF and leading combining marks.
    private struct CSVReader {
        private enum State { case unquoted, quoted, afterQuote }

        private var input: String.UnicodeScalarView.Iterator
        private var skipLineFeed = false

        init(_ source: String) {
            input = source.unicodeScalars.makeIterator()
            if source.unicodeScalars.first == "\u{FEFF}" { _ = input.next() }
        }

        mutating func nextRow() throws -> [String]? {
            var state = State.unquoted
            var fields: [String] = []
            var field = ""
            while let scalar = input.next() {
                if skipLineFeed {
                    skipLineFeed = false
                    if scalar == "\n" { continue }
                }
                if state == .quoted {
                    if scalar == "\"" { state = .afterQuote }
                    else { field.unicodeScalars.append(scalar) }
                    continue
                }
                switch scalar {
                case "\"":
                    if state == .afterQuote { field.append("\"") }
                    else if !field.isEmpty { throw ImportError.invalidCSV }
                    state = .quoted
                case ",":
                    guard fields.count < 63 else { throw ImportError.invalidCSV }
                    fields.append(field)
                    field = ""
                    state = .unquoted
                case "\r", "\n":
                    skipLineFeed = scalar == "\r"
                    if fields.isEmpty && field.isEmpty && state == .unquoted { continue }
                    fields.append(field)
                    return fields
                default:
                    guard state != .afterQuote else { throw ImportError.invalidCSV }
                    field.unicodeScalars.append(scalar)
                }
            }
            guard state != .quoted else { throw ImportError.invalidCSV }
            if fields.isEmpty && field.isEmpty && state == .unquoted { return nil }
            fields.append(field)
            return fields
        }
    }
}
