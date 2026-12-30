import Foundation
import Darwin

nonisolated enum Site {
    /// Credentials belong to a single HTTPS origin, never to a parent domain.
    static func origin(_ raw: String) -> String? {
        guard raw.utf8.count <= 8192,
              raw.prefix(8).lowercased() == "https://",
              !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains),
              let url = URLComponents(string: raw),
              url.user == nil, url.password == nil, url.host != nil,
              let encodedHost = url.encodedHost?.lowercased(),
              let host = canonicalHost(encodedHost) else { return nil }

        // A syntactically present but empty or overflowing port can parse as nil.
        // Never turn an invalid address into a different origin on port 443.
        let authority = raw.unicodeScalars.dropFirst(8).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.contains("%"), !authority.contains("@"), authority.last != ":" else { return nil }
        if let port = url.port {
            guard (1...65535).contains(port) else { return nil }
            if port != 443 { return "https://\(host):\(port)" }
        } else if authority.contains(":") && authority.last != "]" {
            return nil
        }
        return "https://\(host)"
    }

    private static func canonicalHost(_ host: String) -> String? {
        if host.hasPrefix("["), host.hasSuffix("]") {
            return ipv6(String(host.dropFirst().dropLast()))
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, let last = labels.last,
              labels.allSatisfy({ label in
                  (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                  label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
              }) else { return nil }

        // Safari interprets shortened, octal, or hexadecimal IP addresses as
        // different text. Only accept canonical four-part IPv4 input.
        if last.allSatisfy(\.isNumber) || (last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) {
            guard labels.count == 4,
                  labels.allSatisfy({ component in
                      guard let value = UInt8(component) else { return false }
                      return String(value) == component
                  }) else { return nil }
        }
        return host
    }

    private static func ipv6(_ literal: String) -> String? {
        var address = in6_addr()
        guard inet_pton(AF_INET6, literal, &address) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        var text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        // Browsers serialize embedded IPv4 addresses as two hex words.
        if text.contains("."), let colon = text.lastIndex(of: ":") {
            let words = withUnsafeBytes(of: address) { bytes in
                [12, 14].map { String(Int(bytes[$0]) * 256 + Int(bytes[$0 + 1]), radix: 16) }
            }
            text = String(text[...colon]) + words.joined(separator: ":")
        }
        return "[\(text)]"
    }

    static func address(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return origin(trimmed.contains("://") ? trimmed : "https://" + trimmed)
    }

    static func label(_ origin: String) -> String {
        String(origin.dropFirst(8))
    }

    /// Registrable domain, including private suffix boundaries. Always keep
    /// the original HTTPS origin for credential lookup and storage.
    static func rootDomain(_ origin: String) -> String? {
        guard Site.origin(origin) == origin else { return nil }
        let host = label(origin)
        guard !host.contains(":"), !host.contains("_") else { return nil }
        let labels = host.split(separator: ".")
        guard labels.last?.allSatisfy(\.isNumber) == false,
              let length = suffixLength(host), labels.count > length else { return nil }
        return labels.suffix(length + 1).joined(separator: ".")
    }

    /// Same-origin frames are handled separately. Two unknown domains never match.
    static func canEmbedLogin(parent: String, account: String) -> Bool {
        guard parent != account, let root = rootDomain(parent) else { return false }
        return rootDomain(account) == root
    }

    /// A cross-site POST needs a separate user grant for this precise pair.
    /// Never store session parameters, userinfo or fragments in a rule.
    struct FormRoute: Codable, Equatable {
        let page: String
        let destination: String

        init?(page: String, destination: String) {
            guard let source = Site.origin(page), let target = Site.origin(destination),
                  source != target, [page, destination].allSatisfy({ address in
                      guard address.utf8.count <= 512, let url = URLComponents(string: address),
                            url.port == nil, url.query == nil, url.fragment == nil,
                            let origin = Site.origin(address), address == origin + url.percentEncodedPath,
                            !url.percentEncodedPath.isEmpty else { return false }
                      return url.percentEncodedPath.utf8.allSatisfy { byte in
                          (65...90).contains(byte) || (97...122).contains(byte) ||
                          (48...57).contains(byte) || [45,46,47,95,126].contains(byte)
                      }
                  }) else { return nil }
            self.page = page
            self.destination = destination
        }
    }

    /// Restrict the www convenience to one registrable site. No stripping
    /// other subdomains or ports. If the list is missing use exact origins.
    static func wwwCounterpart(_ value: String) -> String? {
        guard origin(value) == value else { return nil }
        let host = label(value)
        guard !host.contains(":"), !host.contains("_") else { return nil }
        let hasWWW = host.hasPrefix("www.")
        let base = hasWWW ? String(host.dropFirst(4)) : host
        let labels = base.split(separator: ".")
        guard labels.count >= 2, labels.first != "www",
              suffixLength(base) == labels.count - 1,
              suffixLength("www." + base) == labels.count - 1 else { return nil }
        let other = "https://" + (hasWWW ? base : "www." + base)
        return origin(other) == other ? other : nil
    }

    private static let suffixRules: Set<String> = {
        #if APPLE_IMPORT_TESTS
        let file: URL? = URL(fileURLWithPath: "Shared/public_suffix_list.txt")
        #else
        let file = Bundle.main.url(forResource: "public_suffix_list", withExtension: "txt")
        #endif
        guard let file, let source = try? String(contentsOf: file, encoding: .utf8),
              source.contains("// ===END ICANN DOMAINS==="),
              source.contains("// ===END PRIVATE DOMAINS===") else { return [] }
        var result = Set<String>()
        for line in source.split(whereSeparator: \.isNewline) where !line.hasPrefix("//") {
            let prefix = line.hasPrefix("!") ? "!" : line.hasPrefix("*.") ? "*." : ""
            let value = String(line.dropFirst(prefix.count))
            if value.utf8.allSatisfy({ $0 < 128 }) { result.insert(String(line)) }
            else if let host = URL(string: "https://" + value)?.host { result.insert(prefix + host) }
        }
        return result
    }()

    private static func suffixLength(_ hostname: String) -> Int? {
        let parts = hostname.split(separator: ".")
        for index in parts.indices {
            let name = parts[index...].joined(separator: ".")
            if suffixRules.contains("!" + name) { return parts.count - index - 1 }
            if suffixRules.contains(name) ||
                (index + 1 < parts.count && suffixRules.contains("*." + parts[(index+1)...].joined(separator: "."))) {
                return parts.count - index
            }
        }
        return nil
    }
}
