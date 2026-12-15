import SwiftUI
import AppKit

struct SiteMark: View {
    let host: String
    let size: CGFloat
    private var color: Color {
        let palette: [Color] = [.indigo, .blue, .teal, .purple, .orange, .pink]
        return palette[host.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }]
    }
    var body: some View {
        Text(String(host.hasPrefix("www.") ? host.dropFirst(4).prefix(1) : host.prefix(1)).uppercased())
            .font(.system(size: size * 0.51, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

struct LoginDetail: View {
    let row: AccountRow
    let edit: () -> Void
    let delete: () -> Void
    let resume: () -> Void
    let changeDefault: () -> Void
    let clearHistory: () -> Void
    var setWWWAccess: ((Bool) -> Void)? = nil
    var revokeForm: (() -> Void)? = nil
    @State private var expanded = false
    @State private var confirmingClear = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    SiteMark(host: row.host, size: 50)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.host).font(.title2.weight(.semibold))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if row.site.paused {
                            Button("Resume Autofill", action: resume).buttonStyle(.link)
                        } else if row.site.logins.count > 1 && row.site.preferred == row.login?.username {
                            Label("Default Login", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if row.login != nil {
                        Button("Edit", action: edit)
                        Menu("More", systemImage: "ellipsis.circle") {
                            if let other = Site.wwwCounterpart(row.site.origin), let login = row.login,
                               let setWWWAccess {
                                Toggle("Also Fill on \(Site.label(other))", isOn: Binding(
                                    get: { row.site.exactOnlyAccounts?.contains(login.username) != true },
                                    set: setWWWAccess))
                            }
                            if row.site.logins.count > 1 {
                                Button(row.site.preferred == row.login?.username ? "Ask Each Time" : "Use by Default", action: changeDefault)
                            }
                            if let login = row.login, let route = row.site.approvedForms?[login.username],
                               let destination = Site.origin(route.destination), let revokeForm {
                                Button("Stop Filling Forms Sent to \(Site.label(destination))", action: revokeForm)
                            }
                            Divider()
                            Button("Delete Login…", role: .destructive, action: delete)
                        }
                        .labelStyle(.iconOnly).menuIndicator(.hidden).menuStyle(.borderlessButton)
                        .fixedSize().help("Login Options")
                    }
                }
                if let login = row.login {
                    credentialFields(login)
                    if !login.history.isEmpty { history(login) }
                } else {
                    ContentUnavailableView("Autofill Paused", systemImage: "pause.circle",
                                           description: Text("Resume to allow saving logins for this website."))
                }
            }
            .frame(maxWidth: 546, alignment: .leading)
            .padding(.horizontal, 26).padding(.vertical, 30)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: row.login) { _, _ in expanded = false; confirmingClear = false }
        .alert("Clear password history?", isPresented: $confirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive, action: clearHistory)
        } message: {
            Text("This deletes previous passwords for this login on this Mac. Your current login stays the same.")
        }
    }

    private func credentialFields(_ login: Login) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(spacing: 0) {
                CopyField(title: "Username", value: login.username, secret: false)
                Divider().padding(.horizontal, 14)
                if let password = login.password {
                    CopyField(title: "Password", value: password, secret: true)
                } else {
                    HStack {
                        Text("Username only").foregroundStyle(.secondary)
                        Spacer()
                        Button("Add Password…", action: edit)
                    }.padding(15)
                }
            }
            .background(.quaternary.opacity(0.52), in: .rect(cornerRadius: 14))
            if login.password != nil {
                Group {
                    if let date = login.passwordChangedAt {
                        Text("Password saved \(date.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Password save date unavailable")
                    }
                }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }

    private func history(_ login: Login) -> some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(login.history) { entry in
                    if entry.id != login.history.first?.id { Divider().padding(.horizontal, 14) }
                    CopyField(title: "Replaced \(entry.replacedAt.formatted(date: .abbreviated, time: .shortened))",
                              value: entry.password, secret: true)
                }
            }
            .background(.quaternary.opacity(0.52), in: .rect(cornerRadius: 14))
            .padding(.vertical, 8)
            HStack {
                Spacer()
                Button("Clear History…", role: .destructive) { confirmingClear = true }
                    .buttonStyle(.link)
            }
        } label: {
            Button { expanded.toggle() } label: {
                HStack {
                    Text("Password History").font(.headline)
                    Spacer()
                    Text(login.history.count.formatted()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

@MainActor
enum LoginClipboard {
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    @discardableResult
    static func copy(_ text: String, secret: Bool, to board: NSPasteboard = .general,
                     duration: TimeInterval = 60) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { return false }
        if secret && !item.setData(Data(), forType: concealed) { return false }
        board.prepareForNewContents(with: secret ? [.currentHostOnly] : [])
        guard board.writeObjects([item]) else { return false }
        if secret {
            let written = board.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                if board.changeCount == written { board.clearContents() }
            }
        }
        return true
    }
}

private struct CopyField: View {
    let title: String
    let value: String
    let secret: Bool
    @Environment(\.scenePhase) private var phase
    @State private var reveal = false
    @State private var copied: UUID?
    @State private var failed = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if LoginClipboard.copy(value, secret: secret) { copied = UUID() }
                else { failed = true }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.callout).foregroundStyle(.secondary)
                        Text(verbatim: secret && !reveal ? "••••••••••" : value)
                            .font(secret && reveal ? .body.monospaced() : .body)
                            .lineLimit(secret && !reveal ? 1 : nil)
                            .fixedSize(horizontal: false, vertical: true).privacySensitive()
                    }
                    Spacer(minLength: 2)
                    Image(systemName: copied == nil ? "doc.on.doc" : "checkmark")
                        .foregroundStyle(copied == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 21).accessibilityHidden(true)
                }
                .padding(.vertical, 12).padding(.leading, 15).padding(.trailing, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(secret ? "Copy Password" : "Copy Username")
            .accessibilityLabel(secret ? "Copy password, \(title)" : "Copy username")
            .accessibilityValue(copied != nil ? "Copied" : (secret ? "" : value))
            if secret {
                Button(reveal ? "Hide Password" : "Show Password", systemImage: reveal ? "eye.slash" : "eye") {
                    reveal.toggle()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .help(reveal ? "Hide Password" : "Show Password")
                .frame(width: 24)
            }
        }
        .padding(.trailing, secret ? 13 : 45)
        .onChange(of: phase) { _, state in if state != .active { reveal = false } }
        .onChange(of: value) { _, _ in reveal = false; copied = nil }
        .onDisappear { reveal = false; copied = nil }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)); copied = nil } catch {}
        }
        .task(id: reveal) {
            guard reveal else { return }
            do { try await Task.sleep(for: .seconds(15)); reveal = false } catch {}
        }
        .alert("Couldn’t copy to the clipboard", isPresented: $failed) { Button("OK") {} }
    }
}
