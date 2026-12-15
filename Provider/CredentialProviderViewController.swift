import AuthenticationServices
import LocalAuthentication
import SwiftUI

/// The system picker is optional. Safari's own Latch extension handles automatic filling.
@MainActor
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private let picker = CredentialPicker()

    override func loadView() {
        let content = AccountList(picker: picker) { [weak self] username in
            self?.finish(with: username)
        }
        let host = NSHostingView(rootView: content)
        preferredContentSize = host.fittingSize
        view = host
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        picker.prepare(for: serviceIdentifiers)
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        picker.lock()
    }

    private func finish(with username: String?) {
        guard let username else {
            picker.lock()
            extensionContext.cancelRequest(withError: NSError(
                domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue
            ))
            return
        }
        guard let credential = picker.selection(username) else { return }
        picker.lock()
        extensionContext.completeRequest(withSelectedCredential: credential, completionHandler: nil)
    }
}

@MainActor
private final class CredentialPicker: ObservableObject {
    @Published private(set) var origin: String?
    @Published private(set) var usernames: [String] = []
    @Published private(set) var unlocking = false
    @Published private(set) var message: String?

    private var authentication: LAContext?
    private var unlockedUntil: ContinuousClock.Instant?
    private var expiry: Task<Void, Never>?

    func prepare(for identifiers: [ASCredentialServiceIdentifier]) {
        lock()
        // The first service is the most specific. A later parent domain must never
        // be used to fill a subdomain, and a bare domain cannot establish HTTPS.
        guard let first = identifiers.first, first.type == .URL else {
            origin = nil
            return
        }
        origin = Site.origin(first.identifier)
    }

    func lock() {
        expiry?.cancel()
        expiry = nil
        authentication?.invalidate()
        authentication = nil
        unlockedUntil = nil
        usernames = []
        unlocking = false
        message = nil
    }

    func unlock() {
        guard let origin, !unlocking else { return }
        lock()
        let context = LAContext()
        authentication = context
        unlocking = true
        Task { [weak self] in
            do {
                let success = try await context.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: "Choose a Latch login for \(Site.label(origin))."
                )
                guard let self, self.authentication === context else { return }
                guard success else {
                    self.lock()
                    return
                }
                self.unlocking = false
                let site = try Vault.shared.site(origin)
                self.usernames = site.paused ? [] : site.logins.compactMap { login in
                    guard let password = login.password, !password.isEmpty else { return nil }
                    return login.username
                }
                if self.usernames.isEmpty {
                    self.message = site.paused ? "Filling is paused for this website." : "No password saved for this website."
                } else {
                    self.unlockedUntil = .now.advanced(by: .seconds(60))
                    self.expiry = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(60)) }
                        catch { return }
                        self?.lock()
                    }
                }
            } catch {
                guard let self, self.authentication === context else { return }
                self.lock()
                self.message = error is LAError ? "Unlock to choose a login." : "Latch couldn’t read the saved login."
            }
        }
    }

    func selection(_ username: String) -> ASPasswordCredential? {
        guard let origin, let unlockedUntil, .now < unlockedUntil,
              usernames.contains(username) else {
            lock()
            return nil
        }
        // Revalidate the selected account and pause setting at click time.
        guard let site = try? Vault.shared.site(origin),
              let login = site.match(username: username), login.username == username,
              let password = login.password, !password.isEmpty else {
            lock()
            message = "This login is no longer available."
            return nil
        }
        return ASPasswordCredential(user: username, password: password)
    }
}

private struct AccountList: View {
    @ObservedObject var picker: CredentialPicker
    let finish: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Latch", systemImage: "lock.fill").font(.headline)
            if let origin = picker.origin {
                Text(Site.label(origin)).font(.title3.bold()).lineLimit(2).truncationMode(.middle)
                if picker.usernames.isEmpty {
                    Spacer()
                    if let message = picker.message {
                        Text(message).foregroundStyle(.secondary)
                    }
                    Button(picker.unlocking ? "Unlocking…" : "Unlock Latch") {
                        picker.unlock()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(picker.unlocking)
                    .keyboardShortcut(.defaultAction)
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(picker.usernames, id: \.self) { username in
                                Button {
                                    finish(username)
                                } label: {
                                    Text(username).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Open the exact HTTPS website in Safari to use this login.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380, height: 250)
    }
}
