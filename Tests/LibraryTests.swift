#if LATCH_LIBRARY_TESTS
import AppKit
import SwiftUI

/// See run-library-tests.sh. Only synthetic records are passed to this view.
private extension LoginDetail {
    init(fixture row: AccountRow, showHistory: Bool) {
        self.init(row: row, edit: {}, delete: {}, resume: {}, changeDefault: {}, clearHistory: {}, togglePin: {})
        _expanded = State(initialValue: showHistory)
    }
}

@main @MainActor
enum LibraryTests {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkSearch()
        checkPinnedOrder()
        checkPasteboard()
        try checkDetail()
        print("Search, pinned login order, clipboard expiry and masked login detail checks passed.")
    }

    private static func checkSearch() {
        let alex = Login(username: "alex@example.test", password: "hidden-fixture")
        let zoe = Login(username: "zoe", password: nil)
        let mail = SiteLogins(origin: "https://mail.example.test", logins: [zoe, alex])
        let paused = SiteLogins(origin: "https://paused.test", paused: true)
        func search(_ term: String) -> [AccountRow] {
            AccountRow.rows(for: [mail, paused], search: term)
        }
        let all = search(" \n")
        precondition(all.count == 3 && Set(all.map(\.id)).count == 3)
        precondition(search(" MaIL. \n").compactMap(\.login) == [alex, zoe])
        precondition(search("ALEX@").map(\.id) == [AccountID(origin: mail.origin, username: alex.username)])
        precondition(search("paused").map(\.id) == [AccountID(origin: paused.origin, username: nil)])
        precondition(search("hidden-fixture").isEmpty, "Passwords must not be searchable")
        precondition(AccountRow.rows(for: [fixture("example").site], search: "first-example").isEmpty,
                     "Previous passwords must not be searchable")
    }

    private static func checkPinnedOrder() {
        let first = Login(username: "alex", password: "fixture")
        let second = Login(username: "zoe", password: nil)
        var mail = SiteLogins(origin: "https://mail.example.test", logins: [second, first],
                              preferred: first.username, pinnedAccounts: [second.username])
        var work = SiteLogins(origin: "https://work.example.test", logins: [first, second],
                              pinnedAccounts: [first.username])
        func rows(_ term: String) -> [AccountRow] {
            AccountRow.rows(for: [mail, work], search: term)
        }
        let initial = rows("")
        precondition(initial.map(\.host) == ["mail.example.test", "work.example.test",
                                            "mail.example.test", "work.example.test"])
        precondition(initial.compactMap(\.login) == [second, first, first, second])
        precondition(initial.map(\.isPinned) == [true, true, false, false])
        precondition(initial.map(\.pinActionTitle) == ["Unpin Login", "Unpin Login", "Pin Login", "Pin Login"])
        precondition(rows(" ALEX ").map(\.id) == [initial[1].id, initial[2].id])
        precondition(rows("example").map(\.id) == initial.map(\.id))
        precondition(mail.match(username: nil) == first && work.match(username: nil) == nil)
        mail.pinnedAccounts = nil
        work.pinnedAccounts = nil
        precondition(rows("").map(\.id) == [initial[2].id, initial[0].id, initial[1].id, initial[3].id])
    }

    private static func checkPasteboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let secret = "  fixture-λ\n"
        let duration = 0.08
        func copySecret() {
            precondition(LoginClipboard.copy(secret, secret: true, to: board, duration: duration))
            precondition(board.string(forType: .string) == secret)
            precondition(board.types?.contains(LoginClipboard.concealed) == true)
        }
        // Run the main queue where LoginClipboard schedules its cleanup.
        func waitForExpiry() {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: duration + 0.2))
        }
        copySecret()
        waitForExpiry()
        precondition(board.string(forType: .string) == nil)
        precondition(board.types?.contains(LoginClipboard.concealed) != true)

        copySecret()
        board.clearContents()
        precondition(board.setString("unrelated copy", forType: .string))
        waitForExpiry()
        precondition(board.string(forType: .string) == "unrelated copy")

        precondition(LoginClipboard.copy("aria", secret: false, to: board, duration: duration))
        precondition(board.types?.contains(LoginClipboard.concealed) != true)
        waitForExpiry()
        precondition(board.string(forType: .string) == "aria")
    }

    private static func fixture(_ suffix: String) -> AccountRow {
        let name = "aria@example.test"
        let date = Date(timeIntervalSinceReferenceDate: 816_123_400)
        let first = Login(username: name, password: "first-" + suffix)
        let second = Login(username: name, password: "second-" + suffix)
            .recordingChange(from: first, at: date.addingTimeInterval(-6_960_000))
        let current = Login(username: name, password: "current-" + suffix)
            .recordingChange(from: second, at: date)
        precondition(current.history.count == 2)
        let site = SiteLogins(origin: "https://mail.example.test",
                              logins: [current, Login(username: "zoe", password: nil)], preferred: name)
        return AccountRow(site: site, login: current)
    }

    private static func checkDetail() throws {
        let row = fixture("example")
        var pinnedSite = row.site
        pinnedSite.pinnedAccounts = [row.login!.username]
        let pinned = AccountRow(site: pinnedSite, login: row.login)
        let differentSecrets = fixture("another-test-password-with-a-different-length")
        let output = ProcessInfo.processInfo.environment["LATCH_PREVIEW_DIR"]
        for scheme in [ColorScheme.light, .dark] {
            let expanded = render(row, scheme: scheme, showHistory: true)
            let pinnedDetail = render(pinned, scheme: scheme, showHistory: true)
            precondition(expanded != pinnedDetail, "Pin state should be visible")
            precondition(expanded != render(row, scheme: scheme, showHistory: false), "History did not expand")
            precondition(expanded == render(differentSecrets, scheme: scheme, showHistory: true),
                         "A masked field reveals its contents or length")
            if let output {
                let name = scheme == .light ? "login-light.png" : "login-dark.png"
                let url = URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent(name)
                try expanded.write(to: url, options: .atomic)
                try pinnedDetail.write(to: url.deletingLastPathComponent().appendingPathComponent("pinned-" + name),
                                       options: .atomic)
            }
        }
    }

    private static func render(_ row: AccountRow, scheme: ColorScheme, showHistory: Bool) -> Data {
        let bounds = NSRect(x: 0, y: 0, width: 560, height: 534)
        let detail = LoginDetail(fixture: row, showHistory: showHistory)
            .frame(width: bounds.width, height: bounds.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: detail)
        // The backing window supplies an appearance and scale. Never order it onscreen.
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let image = host.bitmapImageRepForCachingDisplay(in: bounds)!
        host.cacheDisplay(in: bounds, to: image)
        return image.representation(using: .png, properties: [:])!
    }
}
#endif
