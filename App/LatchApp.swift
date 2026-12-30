import AppKit
import SafariServices
import SwiftUI
import UniformTypeIdentifiers

@main
struct LatchApp: App {
    @StateObject private var updates = AppUpdates()
    @Environment(\.scenePhase) private var phase
    @State private var automaticSaving = SavePreference.defaultChoice
    @State private var state: SetupState = .loading
    @State private var changingPreference = false
    @State private var preferenceError: String?

    private enum SetupState { case loading, choosing, ready, unavailable }

    private var updateBinding: Binding<Bool> {
        Binding(get: { updates.automatic }, set: updates.setAutomatic)
    }

    private var saveBinding: Binding<Bool> {
        Binding(get: { automaticSaving }, set: { enabled in
            if state == .choosing { automaticSaving = enabled }
            else if state == .ready && automaticSaving != enabled { saveChoice(enabled) }
        })
    }

    var body: some Scene {
        Window("Latch", id: "main") {
            Group {
                switch state {
                case .loading:
                    ProgressView().controlSize(.small)
                case .choosing:
                    LatchSetup(automaticSaving: saveBinding, automaticUpdates: updateBinding) {
                        saveChoice(automaticSaving)
                    }
                    .disabled(changingPreference)
                case .ready, .unavailable:
                    LibraryView()
                }
            }
            .frame(minWidth: 674, maxWidth: .infinity, minHeight: 436, maxHeight: .infinity)
            .task { if state == .loading { await readPreference() } }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active && state == .unavailable { Task { await readPreference() } }
            }
            .alert("Latch", isPresented: Binding(get: { preferenceError != nil },
                                                 set: { if !$0 { preferenceError = nil } })) {
                Button("OK") { preferenceError = nil }
            } message: { Text(preferenceError ?? "") }
        }
        .defaultSize(width: 820, height: 526)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: updates.check)
                    .disabled(!updates.canCheck)
                Toggle("Automatically Update Latch", isOn: updateBinding)
                Toggle("Automatically Save Logins", isOn: saveBinding)
                    .disabled(state == .loading || state == .unavailable || changingPreference)
            }
        }
    }

    @MainActor private func readPreference() async {
        do {
            let choice = try await Task.detached { try SavePreference.shared.savedChoice() }.value
            automaticSaving = choice ?? SavePreference.defaultChoice
            state = choice == nil ? .choosing : .ready
        } catch {
            automaticSaving = false
            state = .unavailable
            preferenceError = error.localizedDescription
        }
    }

    private func saveChoice(_ enabled: Bool) {
        guard !changingPreference else { return }
        changingPreference = true
        Task {
            defer { changingPreference = false }
            do {
                try await Task.detached { try SavePreference.shared.setEnabled(enabled) }.value
                automaticSaving = enabled
                state = .ready
            } catch { preferenceError = error.localizedDescription }
        }
    }
}

private struct Editor: Identifiable {
    let id = UUID()
    var origin = ""
    var existing: Login?
}

private struct Review: Identifiable {
    let id = UUID()
    let result: AppleImport.Result
}

struct AccountID: Hashable {
    let origin: String
    let username: String?
}

struct AccountRow: Identifiable {
    let site: SiteLogins
    let login: Login?
    var compactDomain: String?
    var id: AccountID { AccountID(origin: site.origin, username: login?.username) }
    var host: String { Site.label(site.origin) }
    var sidebarHost: String { compactDomain ?? host }
    var isPinned: Bool {
        guard let login else { return false }
        return site.pinnedAccounts?.contains(login.username) == true
    }
    var pinActionTitle: String { isPinned ? "Unpin Login" : "Pin Login" }

    static func rows(for sites: [SiteLogins], search: String) -> [AccountRow] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = term.lowercased()
        let www = query.hasPrefix("www.") ? "https://" + query : query
        let wwwRoot = www.hasPrefix("https://www.") ? Site.wwwCounterpart(www).map(Site.label) : nil

        // Resolve ambiguity across the whole library so filtering never hides
        // which exact host a login belongs to when several share a domain.
        var originsByRoot = [String: Set<String>]()
        let roots = sites.map { site -> String? in
            guard let root = Site.rootDomain(site.origin) else { return nil }
            originsByRoot[root, default: []].insert(site.origin)
            return root
        }
        let matches = zip(sites, roots).flatMap { site, root -> [AccountRow] in
            let match = term.isEmpty || site.origin.localizedCaseInsensitiveContains(term) ||
                (wwwRoot != nil && root == wwwRoot)
            let compact = root.flatMap { originsByRoot[$0]?.count == 1 ? $0 : nil }
            if site.logins.isEmpty { return match ? [AccountRow(site: site, login: nil, compactDomain: compact)] : [] }
            return site.logins.filter { match || $0.username.localizedCaseInsensitiveContains(term) }
                .sorted { $0.username.localizedStandardCompare($1.username) == .orderedAscending }
                .map { AccountRow(site: site, login: $0, compactDomain: compact) }
        }
        return matches.filter(\.isPinned) + matches.filter { !$0.isPinned }
    }

    static func countLabel(for sites: [SiteLogins], rows: [AccountRow], search: String) -> String {
        let total = sites.reduce(0) { $0 + $1.logins.count }
        let saved = total == 1 ? "1 saved login" : "\(total.formatted()) saved logins"
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return saved }
        // Paused sites can have a sidebar row without a saved login.
        let matching = rows.count { $0.login != nil }
        return "\(matching.formatted()) of \(saved)"
    }
}

private struct LibraryView: View {
    private static let safariChanges = LibraryChanges.safari.updates
    @Environment(\.scenePhase) private var phase
    @State private var sites: [SiteLogins] = []
    @State private var selected: AccountID?
    @State private var enabled: Bool?
    @State private var searched = ""
    @State private var editor: Editor?
    @State private var removal: Editor?
    @State private var review: Review?
    @State private var filePicker = false
    @State private var busy = false
    @State private var issue: String?
    @State private var resultMessage: String?
    @State private var reloadID = UUID()

    var body: some View {
        let accounts = AccountRow.rows(for: sites, search: searched)
        NavigationSplitView {
            List(accounts, selection: $selected) { row in
                HStack(spacing: 10) {
                    SiteMark(host: row.host, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.sidebarHost).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            .help(row.host)
                        Text(row.login?.username ?? "Paused").foregroundStyle(.secondary)
                            .font(.callout).lineLimit(1).truncationMode(.middle).privacySensitive()
                    }
                    Spacer(minLength: 0)
                    if row.isPinned {
                        Image(systemName: "pin.fill").font(.callout)
                            .foregroundStyle(.secondary).accessibilityLabel("Pinned")
                    }
                    if row.site.paused && row.login != nil {
                        Image(systemName: "pause.circle").foregroundStyle(.secondary).accessibilityLabel("Paused")
                    }
                }
                .padding(.vertical, 5)
                .contextMenu {
                    if row.login != nil {
                        Button(row.pinActionTitle, systemImage: row.isPinned ? "pin.slash" : "pin") {
                            togglePin(row)
                        }
                    }
                }
                .tag(row.id)
            }
            .overlay {
                if accounts.isEmpty {
                    Text(sites.isEmpty ? "No logins" : "No results").foregroundStyle(.secondary)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Text(AccountRow.countLabel(for: sites, rows: accounts, search: searched))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
            }
            .navigationTitle("Logins")
            .searchable(text: $searched, placement: .sidebar, prompt: "Search")
            .navigationSplitViewColumnWidth(min: 210, ideal: 254, max: 350)
            .onChange(of: accounts.map(\.id), initial: true) { _, ids in
                if !ids.contains(where: { $0 == selected }) { selected = ids.first }
            }
        } detail: {
            Group {
                if let row = accounts.first(where: { $0.id == selected }) {
                    LoginDetail(row: row, edit: {
                        editor = Editor(origin: row.site.origin, existing: row.login)
                    }, delete: {
                        removal = Editor(origin: row.site.origin, existing: row.login)
                    }, resume: {
                        update(row.site.origin) { $0.paused = false }
                    }, changeDefault: {
                        update(row.site.origin) { $0.preferred = row.login?.username == row.site.preferred ? nil : row.login?.username }
                    }, clearHistory: {
                        guard let login = row.login else { return }
                        do {
                            try Vault.shared.clearHistory(for: row.site.origin, login: login)
                            reload()
                        } catch { issue = error.localizedDescription }
                    }, togglePin: {
                        togglePin(row)
                    }, setWWWAccess: { enabled in
                        guard let login = row.login else { return }
                        do {
                            try Vault.shared.setWWWAccess(enabled, for: row.site.origin, username: login.username)
                            reload()
                        } catch { issue = error.localizedDescription }
                    }, revokeForm: {
                        guard let username = row.login?.username else { return }
                        update(row.site.origin) { $0.approvedForms?[username] = nil }
                    })
                    .id(row.id)
                } else if sites.isEmpty {
                    ContentUnavailableView {
                        Label("No Logins", systemImage: "key")
                    } description: {
                        Text("Add a login or import a CSV file.")
                    } actions: {
                        Button("Add Login") { editor = Editor() }.buttonStyle(.borderedProminent)
                        Button("Import File…") { filePicker = true }
                    }
                } else if accounts.isEmpty {
                    ContentUnavailableView.search(text: searched)
                } else {
                    ContentUnavailableView("Select a Login", systemImage: "key")
                }
            }
            .frame(minWidth: 405, maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    SafariSettingsButton(needsSetup: enabled == false, action: openSettings)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    ImportFileButton { filePicker = true }
                    Button("Add Login", systemImage: "plus") { editor = Editor() }
                        .help("Add Login").keyboardShortcut("n")
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .disabled(busy)
        .overlay { if busy { ProgressView("Reading file…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .onAppear { reload() }
        .onReceive(Self.safariChanges) { reload(fromSafari: true) }
        .onChange(of: phase) { _, newPhase in if newPhase == .active { reload() } }
        .sheet(item: $editor) { edit in
            EditLogin(edit: edit) { account in
                searched = ""
                reload(select: account)
            }
        }
        .fileImporter(isPresented: $filePicker, allowedContentTypes: [.commaSeparatedText], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let file = urls.first else {
                if case .failure(let error) = result { issue = error.localizedDescription }
                return
            }
            parse(file)
        }
        .sheet(item: $review) { item in
            ImportReview(review: item) { report in
                review = nil
                resultMessage = report
                searched = ""
                reload()
            }
        }
        .alert("Delete login?", isPresented: .init(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                update(item.origin) { record in
                    guard let old = item.existing, let index = record.logins.firstIndex(of: old) else {
                        throw VaultError.changed
                    }
                    record.logins.remove(at: index)
                }
            }
        } message: { item in
            Text("This removes \(item.existing?.username ?? "") and its password history for \(Site.label(item.origin)) from Latch.")
        }
        .alert("Latch", isPresented: .init(get: { issue != nil || resultMessage != nil }, set: { if !$0 { issue = nil; resultMessage = nil } })) {
            Button("OK") { issue = nil; resultMessage = nil }
        } message: { Text(issue ?? resultMessage ?? "") }
    }


    private func openSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: "com.asherbloom.Latch.Extension") { error in
            if let error { DispatchQueue.main.async { issue = error.localizedDescription } }
        }
    }

    private func reload(select account: AccountID? = nil, fromSafari: Bool = false) {
        let id = UUID()
        reloadID = id
        if !fromSafari {
            SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: "com.asherbloom.Latch.Extension") { state, _ in
                DispatchQueue.main.async { if reloadID == id { enabled = state?.isEnabled == true } }
            }
        }
        Task {
            let result = await Task.detached { Result { try Vault.shared.all() } }.value
            guard reloadID == id else { return }
            do {
                sites = try result.get()
                if let account { selected = account }
            } catch {
                // Keep the last snapshot if Keychain is locked. Activation retries.
                if fromSafari { return }
                sites = []
                issue = error.localizedDescription
            }
        }
    }

    private func togglePin(_ row: AccountRow) {
        guard let login = row.login else { return }
        do {
            try Vault.shared.setPinned(!row.isPinned, for: row.site.origin, username: login.username)
            reload()
        } catch { issue = error.localizedDescription }
    }

    private func update(_ origin: String, _ edit: (inout SiteLogins) throws -> Void) {
        do { try Vault.shared.change(origin, edit); reload() }
        catch { issue = error.localizedDescription }
    }

    private func parse(_ file: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let imported = try await Task.detached(priority: .userInitiated) {
                    let scoped = file.startAccessingSecurityScopedResource()
                    defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    let limit = 16 * 1024 * 1024
                    guard let data = try handle.read(upToCount: limit + 1) else { throw AppleImport.ImportError.invalidCSV }
                    return try AppleImport.parse(data: data)
                }.value
                review = Review(result: imported)
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct EditLogin: View {
    let edit: Editor
    let refresh: (AccountID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var website = ""
    @State private var username = ""
    @State private var password = ""
    @State private var removePassword = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(edit.existing == nil ? "Add Login" : "Edit Login").font(.title2.bold())
            Form {
                TextField("Website", text: $website, prompt: Text("example.com"))
                    .disabled(edit.existing != nil).textContentType(.URL)
                TextField("Username", text: $username, prompt: Text("Email or username"))
                    .disabled(edit.existing != nil).textContentType(.username)
                SecureField("Password", text: $password, prompt: Text(edit.existing?.password == nil ? "Optional" : "Enter a new password"))
                    .disabled(removePassword)
                if edit.existing?.password != nil {
                    Toggle("Remove current password", isOn: $removePassword)
                        .onChange(of: removePassword) { _, remove in if remove { password = "" } }
                }
            }.textFieldStyle(.roundedBorder)
            Text(removePassword
                 ? "Your current password will move to Password History."
                 : "Use the address where you enter your password, including the subdomain.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        guard let origin = Site.address(website) else { throw VaultError.invalid }
                        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
                        let value = Login(username: name, password: password.isEmpty || removePassword ? nil : password)
                        try Vault.shared.save(value, for: origin, replacing: edit.existing)
                        refresh(AccountID(origin: origin, username: name))
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
                 .disabled(Site.address(website) == nil || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                           (!removePassword && edit.existing?.password != nil && password.isEmpty))
            }
        }.padding(24).frame(width: 440)
        .onAppear {
            website = edit.origin
            username = edit.existing?.username ?? ""
        }
    }
}

private struct ImportReview: View {
    let review: Review
    let complete: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Logins").font(.title2.bold())
            Text("Only selected logins will be added to this Mac. Existing logins are kept.").foregroundStyle(.secondary)
            List(review.result.entries.indices, id: \.self, selection: $selected) { index in
                let entry = review.result.entries[index]
                HStack {
                    Text(Site.label(entry.origin)).fontWeight(.medium)
                    Spacer()
                    Text(entry.username).foregroundStyle(.secondary)
                }.tag(index)
            }.frame(minHeight: 195)
            HStack {
                Button("Select All") { selected = Set(review.result.entries.indices) }.buttonStyle(.link)
                Spacer()
                Text("\(review.result.skipped) skipped").foregroundStyle(.secondary)
            }
            Text("Delete the unencrypted CSV after importing.").font(.callout).foregroundStyle(.secondary)
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(selected.count)") { save() }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
            }
        }.padding(24).frame(width: 540, height: 440).disabled(saving).interactiveDismissDisabled(saving)
    }

    private func save() {
        saving = true
        let entries = selected.sorted().map { review.result.entries[$0] }
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                var imported = 0
                var existing = 0
                var failed = 0
                for entry in entries {
                    do {
                        try Vault.shared.save(Login(username: entry.username, password: entry.password), for: entry.origin)
                        imported += 1
                    } catch VaultError.changed { existing += 1 }
                    catch { failed += 1 }
                }
                return "Imported \(imported) logins. \(existing) already saved. \(failed) couldn’t be added."
            }.value
            complete(report)
        }
    }
}
