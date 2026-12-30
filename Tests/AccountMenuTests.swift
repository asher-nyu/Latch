#if LATCH_ACCOUNT_MENU_TESTS
import AppKit
import SwiftUI

// Keep the fixture offscreen while allowing SwiftUI to handle first clicks.
private final class SelectionPanel: NSPanel {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

@main @MainActor
enum AccountMenuTests {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let first = Login(username: "alex@example.test", password: "fixture")
        let second = Login(username: "sam@example.test", password: nil)
        let long = Login(username: String(repeating: "long.", count: 16) + "name@example.test", password: nil)
        let many = (1...18).map { Login(username: "account-\($0)@example.test", password: nil) }
        var light: Data?
        for scheme in [ColorScheme.light, .dark] {
            func menu(_ name: String, _ accounts: [Login], preferred: Login? = nil,
                      lastUsed: Login? = nil) throws -> (png: Data, height: CGFloat) {
                let site = SiteLogins(origin: "https://example.test", logins: accounts,
                                      preferred: preferred?.username, lastUsed: lastUsed?.username)
                let image = render(site, scheme: scheme)
                if let directory = ProcessInfo.processInfo.environment["LATCH_PREVIEW_DIR"] {
                    let suffix = scheme == .light ? "light" : "dark"
                    let url = URL(fileURLWithPath: directory, isDirectory: true)
                        .appendingPathComponent("account-\(name)-\(suffix).png")
                    try image.png.write(to: url, options: .atomic)
                }
                return image
            }

            let one = try menu("single", [first])
            let pair = try menu("choice", [first, second])
            let preferred = try menu("preferred", [first, second], preferred: second)
            let recentFirst = try menu("last-first", [first, second], lastUsed: first)
            let recentSecond = try menu("last-second", [first, second], lastUsed: second)
            let combined = try menu("combined", [first, second], preferred: second, lastUsed: second)
            let separate = try menu("separate", [first, second], preferred: second, lastUsed: first)
            let truncated = try menu("long", [first, long])
            let longPreferred = try menu("long-preferred", [first, long], preferred: long)
            let longRecent = try menu("long-last", [first, long], lastUsed: long)
            let longCombined = try menu("long-combined", [first, long], preferred: long, lastUsed: long)
            let scrollable = try menu("many", many)
            let lone = try menu("single-both", [first], preferred: first, lastUsed: first)
            precondition(lone.png == one.png, "A single account needs no labels")
            // A second button alone adds 36 points. Multiple accounts need heading space, too.
            precondition(pair.height > one.height + 36 && pair.height < scrollable.height)
            precondition(scrollable.height <= 260, "Long lists must scroll inside the popover")
            for variant in [preferred, recentFirst, recentSecond, combined, separate, truncated,
                            longPreferred, longRecent, longCombined] {
                precondition(variant.height == pair.height, "Account labels must not change the menu height")
            }
            precondition(preferred.png == pair.png, "A default alone must never add a menu label")
            precondition(recentFirst.png != pair.png && recentSecond.png != pair.png &&
                         recentFirst.png != recentSecond.png, "Last Used must follow the account that signed in")
            precondition(combined.png == recentSecond.png && separate.png == recentFirst.png,
                         "The default must not affect the Last Used label on either row")
            precondition(longPreferred.png == truncated.png && longCombined.png == longRecent.png,
                         "A default must not affect menu labels or email truncation")
            precondition(longRecent.png != truncated.png, "A long email must leave room for Last Used")
            if let light { precondition(light != pair.png, "Missing dark appearance") }
            else { light = pair.png }
        }
        verifySelection(first, second)
        print("Account menu single, multiple, last used only, long-name, scrollable list and row selection checks passed.")
    }

    private static func verifySelection(_ first: Login, _ second: Login) {
        let site = SiteLogins(origin: "https://example.test", logins: [first, second],
                              preferred: second.username, lastUsed: first.username)
        var choices = [String]()
        let content = AccountList(site: site, select: { choices.append($0) })
            .padding(6).frame(width: 300).padding(12)
        let host = NSHostingView(rootView: content)
        let bounds = NSRect(origin: .zero, size: host.fittingSize)
        let window = SelectionPanel(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isExcludedFromWindowsMenu = true
        window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        // Click empty space and Last Used in row one, then the name and trailing space in row two,
        // then the heading. Dispatch locally, never into the system event queue.
        for (x, y) in [(220, 71), (286, 71), (40, 35), (286, 35), (220, 110)] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.sendEvent(event)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            }
        }
        precondition(choices == [first.username, first.username, second.username, second.username])
    }

    private static func render(_ site: SiteLogins, scheme: ColorScheme) -> (png: Data, height: CGFloat) {
        let content = AccountList(site: site, select: { _ in preconditionFailure("Unexpected account selection") })
            .padding(6).frame(width: 300).padding(12)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: content)
        let bounds = NSRect(origin: .zero, size: host.fittingSize)
        precondition(bounds.width == 324 && bounds.height > 36, "Unexpected account menu size")
        // Supply the appearance and backing scale without showing or activating the window.
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        let image = host.bitmapImageRepForCachingDisplay(in: bounds)!
        host.cacheDisplay(in: bounds, to: image)
        return (image.representation(using: .png, properties: [:])!, bounds.height)
    }
}
#endif
