#if LATCH_LIBRARY_TESTS
import AppKit
import SwiftUI

/// See run-library-tests.sh. Only synthetic records are passed to this view.
private extension LoginDetail {
    init(fixture row: AccountRow, showHistory: Bool) {
        self.init(row: row, edit: {}, delete: {}, resume: {}, clearHistory: {}, togglePin: {})
        _expanded = State(initialValue: showHistory)
    }
}

@main @MainActor
enum LibraryTests {
    static func main() throws {
        if CommandLine.arguments.count == 2, let id = UUID(uuidString: CommandLine.arguments[1]) {
            let changes = testChanges(id)
            changes.post()
            changes.post()
            return
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        checkSearch()
        checkLoginCount()
        try checkBackgroundRefresh()
        checkPinnedOrder()
        checkPasteboard()
        try checkDetail()
        print("Search, saved login counts, background refresh, pinned login order, clipboard expiry, Last Used and masked login detail checks passed.")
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

    private static func checkLoginCount() {
        func label(_ sites: [SiteLogins], search: String = "") -> String {
            let rows = AccountRow.rows(for: sites, search: search)
            return AccountRow.countLabel(for: sites, rows: rows, search: search)
        }
        let empty = SiteLogins(origin: "https://paused.test", paused: true)
        let work = SiteLogins(origin: "https://work.test", logins: [Login(username: "zoe", password: nil)],
                              paused: true, pinnedAccounts: ["zoe"])
        let sites = [empty, work, fixture("count").site]
        precondition(label([]) == "0 saved logins")
        precondition(label([empty]) == "0 saved logins")
        precondition(label([work]) == "1 saved login")
        precondition(label([work], search: "missing") == "0 of 1 saved login")
        precondition(label(sites, search: " \n") == "3 saved logins")
        precondition(label(sites, search: "ZOe") == "2 of 3 saved logins")
        precondition(label(sites, search: "test") == "3 of 3 saved logins")
        precondition(label(sites, search: "paused") == "0 of 3 saved logins")
        precondition(label(sites, search: "missing") == "0 of 3 saved logins")
    }

    private static func testChanges(_ id: UUID) -> LibraryChanges {
        LibraryChanges(name: Notification.Name("LibraryTests.\(id.uuidString)"))
    }

    private static func checkBackgroundRefresh() throws {
        let id = UUID()
        let changes = testChanges(id)
        let center = DistributedNotificationCenter.default()
        // AppKit suspends normal distributed notifications while the app is inactive.
        let previous = center.suspended
        center.suspended = true
        defer { center.suspended = previous }

        var signals = 0
        let observer = center.publisher(for: changes.name).sink { message in
            precondition(message.object == nil && message.userInfo == nil, "A refresh must carry no login data")
            signals += 1
        }
        var labels = [String]()
        let refresh = changes.updates.sink {
            precondition(!NSApplication.shared.isActive && Thread.isMainThread)
            let sites = [fixture("refresh").site]
            let rows = AccountRow.rows(for: sites, search: "zoe")
            labels.append(AccountRow.countLabel(for: sites, rows: rows, search: "zoe"))
        }
        defer { observer.cancel(); refresh.cancel() }

        // Post from a separate process, just as the Safari extension does.
        let sender = Process()
        sender.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        sender.arguments = [id.uuidString]
        try sender.run()
        sender.waitUntilExit()
        precondition(sender.terminationStatus == 0)
        let deadline = Date(timeIntervalSinceNow: 3)
        while labels.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        precondition(signals == 2, "Both changes must arrive while Latch is inactive")
        precondition(labels == ["1 of 2 saved logins"], "A burst of saves should refresh filtered counts once")
    }

    private static func checkPinnedOrder() {
        let first = Login(username: "alex", password: "fixture")
        let second = Login(username: "zoe", password: nil)
        var mail = SiteLogins(origin: "https://mail.example.test", logins: [second, first],
                              lastUsed: first.username, pinnedAccounts: [second.username])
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
                              logins: [current, Login(username: "zoe", password: nil)], lastUsed: name)
        return AccountRow(site: site, login: current)
    }

    private static func checkDetail() throws {
        // A closed More menu won't expose its commands in a rendered snapshot.
        for path in ["App/LoginDetail.swift", "App/LatchApp.swift", "Extension/SafariExtensionHandler.swift"] {
            let source = try String(contentsOfFile: path, encoding: .utf8)
            for text in ["Default Login", "Use by Default", "Use Last Login"] {
                precondition(!source.contains(text), "Retired login option \(text) returned in \(path)")
            }
            if path != "App/LatchApp.swift" {
                precondition(source.contains("\"Last Used\""), "Missing Last Used label in \(path)")
            }
        }
        let row = fixture("example")
        var pinnedSite = row.site
        pinnedSite.pinnedAccounts = [row.login!.username]
        let pinned = AccountRow(site: pinnedSite, login: row.login)
        let differentSecrets = fixture("another-test-password-with-a-different-length")
        let output = ProcessInfo.processInfo.environment["LATCH_PREVIEW_DIR"]
        for scheme in [ColorScheme.light, .dark] {
            let expanded = render(row, scheme: scheme, showHistory: true)
            // Keep the account and credentials fixed so only the status can change.
            func detail(lastUsed: String?, single: Bool = false) -> Data {
                var site = row.site
                site.lastUsed = lastUsed
                if single { site.logins = [row.login!] }
                return render(AccountRow(site: site, login: row.login), scheme: scheme, showHistory: true)
            }
            let unmarked = detail(lastUsed: nil)
            precondition(expanded != unmarked, "Show Last Used on the most recently used account")
            precondition(detail(lastUsed: "zoe") == unmarked, "Another account was last used")
            precondition(detail(lastUsed: row.login!.username, single: true) == detail(lastUsed: nil, single: true),
                         "A single login should never display Last Used")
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
