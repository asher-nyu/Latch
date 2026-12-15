#if LATCH_SETUP_TESTS
import AppKit
import SwiftUI

@main @MainActor
enum SetupTests {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.applicationIconImage = NSImage(contentsOfFile: "App/Resources/Latch.icns")
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: URL(fileURLWithPath: "Config/App-Info.plist")),
            format: nil) as! [String: Any]
        let updates = info["SUEnableAutomaticChecks"] as? Bool == true &&
            info["SUAutomaticallyUpdate"] as? Bool == true
        precondition(updates && SavePreference.defaultChoice)
        let output = ProcessInfo.processInfo.environment["LATCH_PREVIEW_DIR"]
        for scheme in [ColorScheme.light, .dark] {
            let label = scheme == .dark ? "dark" : "light"
            func render(_ saving: Bool, _ automatic: Bool) -> Data {
                let view = LatchSetup(automaticSaving: .constant(saving), automaticUpdates: .constant(automatic)) {
                    preconditionFailure()
                }
                return capture(view, scheme)
            }
            let setup = render(SavePreference.defaultChoice, updates)
            precondition(setup != render(false, true))
            precondition(setup != render(true, false))
            let button = ImportFileButton { preconditionFailure() }
                .buttonStyle(.plain).labelStyle(.titleAndIcon).environment(\.colorScheme, scheme)
            let size = NSHostingView(rootView: button).fittingSize
            precondition(size.width == size.height && size.width > 0, "Import must stay icon-only")
            func safari(_ needsSetup: Bool) -> Data {
                let control = SafariSettingsButton(needsSetup: needsSetup) { preconditionFailure() }
                    .buttonStyle(.plain).labelStyle(.titleAndIcon).environment(\.colorScheme, scheme)
                let size = NSHostingView(rootView: control).fittingSize
                precondition(size.width > 0 && size.width < 32, "Safari must stay icon-only")
                return capture(control.padding(10), scheme)
            }
            let compass = safari(true)
            precondition(compass == safari(false), "Safari icon must stay the same after setup")
            if let output {
                let folder = URL(fileURLWithPath: output, isDirectory: true)
                try setup.write(to: folder.appendingPathComponent("setup-" + label + ".png"))
                try compass.write(to: folder.appendingPathComponent("safari-" + label + ".png"))
                try capture(button.padding(10), scheme).write(to: folder.appendingPathComponent("import-" + label + ".png"))
            }
        }
        print("First-run defaults, independent controls and icon-only Safari and Import in light and dark passed.")
    }

    private static func capture<V: View>(_ content: V, _ scheme: ColorScheme) -> Data {
        let host = NSHostingView(rootView: content
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
        let bounds = NSRect(origin: .zero, size: host.fittingSize)
        precondition(bounds.width <= 674 && bounds.height <= 436 && bounds.height > 28)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        let image = host.bitmapImageRepForCachingDisplay(in: bounds)!
        host.cacheDisplay(in: bounds, to: image)
        return image.representation(using: .png, properties: [:])!
    }
}
#endif
