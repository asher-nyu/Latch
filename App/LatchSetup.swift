import SwiftUI

/// A missing preference can mean a new Mac or an older version with saving off.
/// Keep the choice visible before anything is saved automatically.
struct LatchSetup: View {
    @Binding var automaticSaving: Bool
    @Binding var automaticUpdates: Bool
    let complete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Set up Latch").font(.title.weight(.semibold))
                    Text("You can change these options in the Latch menu.").foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                option("Automatically Update Latch", value: $automaticUpdates,
                       detail: "Check for and download new versions on this Mac.")
                option("Automatically Save Logins", value: $automaticSaving,
                       detail: "Save usernames and passwords in this Mac’s Keychain when you sign in, including in private windows where you allow Latch.")
            }
            .padding(18)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 14))
            Text("Latch requests icons directly from saved websites. Those sites can see your IP address.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Continue", action: complete)
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 468)
        .padding(20)
    }

    private func option(_ title: LocalizedStringKey, value: Binding<Bool>, detail: LocalizedStringKey) -> some View {
        Toggle(isOn: value) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

struct SafariSettingsButton: View {
    let needsSetup: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "safari") }
            .accessibilityLabel(needsSetup ? "Set Up in Safari" : "Safari Settings")
            .help(needsSetup ? "Set Up in Safari" : "Safari Extension Settings")
    }
}

/// A file with a horizontal arrow entering it, distinct from the download symbol.
struct ImportFileButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { glyph }
            .accessibilityLabel("Import File…")
            .help("Import a CSV File")
            .keyboardShortcut("i", modifiers: [.command, .shift])
    }

    private var glyph: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            var outline = Path()
            outline.move(to: .init(x: 7, y: 7))
            outline.addLine(to: .init(x: 7, y: 4))
            outline.addQuadCurve(to: .init(x: 9, y: 2), control: .init(x: 7, y: 2))
            outline.addLine(to: .init(x: 15, y: 2))
            outline.addLine(to: .init(x: 21, y: 8))
            outline.addLine(to: .init(x: 21, y: 20))
            outline.addQuadCurve(to: .init(x: 19, y: 22), control: .init(x: 21, y: 22))
            outline.addLine(to: .init(x: 9, y: 22))
            outline.addQuadCurve(to: .init(x: 7, y: 20), control: .init(x: 7, y: 22))
            outline.addLine(to: .init(x: 7, y: 18))
            outline.move(to: .init(x: 15, y: 2.5))
            outline.addLine(to: .init(x: 15, y: 6.5))
            outline.addQuadCurve(to: .init(x: 16.5, y: 8), control: .init(x: 15, y: 8))
            outline.addLine(to: .init(x: 20.5, y: 8))
            outline.move(to: .init(x: 2, y: 12.5))
            outline.addLine(to: .init(x: 14, y: 12.5))
            outline.move(to: .init(x: 10, y: 8.5))
            outline.addLine(to: .init(x: 14, y: 12.5))
            outline.addLine(to: .init(x: 10, y: 16.5))
            context.stroke(outline, with: .foreground,
                           style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 19, height: 19)
        .accessibilityHidden(true)
    }
}
