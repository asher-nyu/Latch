import SafariServices
import SwiftUI

final class SafariExtensionHandler: SFSafariExtensionHandler {
    private static let panel = LoginPopover()
    private static var selected: (page: SFSafariPage, origin: String, username: String, until: Date)?
    private static var flow = SignInFlow<SFSafariTab>()
    // A redirect can invalidate Safari's page properties before it delivers
    // the submission event. Only a previously verified same-page request may
    // authorize a save proposal. It can never be used to retrieve a login.
    private struct VerifiedRequest {
        let page: SFSafariPage
        let tab: SFSafariTab
        let origin: String
        let path: String
        let documentID: String
        let kind: String
        let expiry: Date
    }
    private static var verified = [String: VerifiedRequest]()
    private static var reviewable: [SFSafariTab: (page: SFSafariPage, route: Site.FormRoute, until: Date)] = [:]

    static func form(in tab: SFSafariTab, page: SFSafariPage, url: URL) -> Site.FormRoute? {
        guard let item = reviewable[tab], item.page == page, item.until > Date(),
              item.route.page == url.absoluteString else { return nil }
        return item.route
    }

    override func messageReceived(withName name: String, from page: SFSafariPage, userInfo: [String: Any]?) {
        guard let info = userInfo, let origin = info["origin"] as? String,
              let id = info["id"] as? String, UUID(uuidString: id) != nil,
              let kind = info["kind"] as? String,
              ["username", "login", "password", "change", "signup"].contains(kind),
              ["request", "step", "candidate", "finished", "rejected"].contains(name) else { return }

        if name == "candidate" || name == "step" {
            guard let requestID = info["requestID"] as? String else { return }
            guard (name == "step") == (kind == "username") else { return }
            func propose(in tab: SFSafariTab, path: String, documentID: String?) {
                guard let site = try? Vault.shared.safariSite(origin), !site.paused else { return }
                let automatic = SavePreference.shared.isEnabled
                guard documentID != nil || !automatic else { return }
                if Self.flow.propose(tab: tab, site: site, id: id, kind: kind,
                                     username: info["username"] as? String ?? "",
                                     password: info["password"] as? String,
                                     automatic: automatic) != nil {
                    Self.watchNavigation(tab: tab, id: id, original: page, start: origin,
                                         originalPath: path, submittedDocument: documentID)
                }
                for seconds in [46, 121] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) { Self.flow.expire() }
                }
            }
            DispatchQueue.main.async {
                if let request = Self.verified[requestID], request.expiry > Date(),
                   request.page == page, request.origin == origin, request.kind == kind {
                    propose(in: request.tab, path: request.path, documentID: request.documentID)
                    return
                }
                // Long-lived pages or a restarted extension can lose the
                // original request. Re-check the active page in that case.
                page.getContainingTab { tab in
                    page.getPropertiesWithCompletionHandler { properties in
                        guard let properties, properties.isActive, let url = properties.url,
                              Site.origin(url.absoluteString) == origin else { return }
                        DispatchQueue.main.async { propose(in: tab, path: url.path, documentID: nil) }
                    }
                }
            }
            return
        }
        // Safari controls whether Latch is available in a private window. Access
        // still requires an active page with an exactly matching HTTPS origin.
        page.getContainingTab { tab in
            page.getPropertiesWithCompletionHandler { properties in
                guard let properties, properties.isActive, let url = properties.url,
                      Site.origin(url.absoluteString) == origin else { return }
                DispatchQueue.main.async {
                    do {
                        if name == "finished" || name == "rejected" {
                            guard Self.flow.pending(tab: tab, id: id)?.origin == origin else { return }
                            if name == "rejected" {
                                // A later navigation must never complete a rejected submission.
                                _ = Self.flow.take(tab: tab, id: id)
                                return
                            }
                            Self.review(tab: tab, id: id)
                            return
                        }
                        var site = try Vault.shared.safariSite(origin)
                        if name == "request" {
                            Self.reviewable[tab] = nil
                            if info["destination"] != nil || info["source"] != nil {
                                guard kind == "login", let destination = info["destination"] as? String,
                                      let source = info["source"] as? String, source == url.absoluteString,
                                      let route = Site.FormRoute(page: source, destination: destination) else { return }
                                let expiry = Date().addingTimeInterval(300)
                                Self.reviewable[tab] = (page, route, expiry)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 301) {
                                    Self.reviewable = Self.reviewable.filter { $0.value.until > Date() }
                                }
                                let limited = site.limited(to: route)
                                if !site.paused && !site.logins.isEmpty && limited.logins.isEmpty {
                                    page.dispatchMessageToScript(withName: "result", userInfo: [
                                        "id": id, "origin": origin, "paused": true
                                    ])
                                    return
                                }
                                site = limited
                            }
                            if !site.paused && info["destination"] == nil,
                               let documentID = info["documentID"] as? String, UUID(uuidString: documentID) != nil {
                                Self.verified = Self.verified.filter {
                                    $0.value.expiry > Date() && $0.value.tab != tab
                                }
                                Self.verified[id] = VerifiedRequest(page: page, tab: tab, origin: origin, path: url.path,
                                                                    documentID: documentID, kind: kind,
                                                                    expiry: Date().addingTimeInterval(900))
                                DispatchQueue.main.asyncAfter(deadline: .now() + 901) { Self.verified[id] = nil }
                            }
                            Self.provide(site, kind: kind, page: page, tab: tab, id: id, info: info)
                        }
                    } catch {
                        if name == "request" {
                            page.dispatchMessageToScript(withName: "result", userInfo: [
                                "id": id, "origin": origin, "error": error.localizedDescription
                            ])
                        }
                    }
                }
            }
        }
    }

    private static func provide(_ site: SiteLogins, kind: String, page: SFSafariPage,
                                tab: SFSafariTab, id: String, info: [String: Any]) {
        let manual = info["manual"] as? Bool == true
        var result: [String: Any] = [
            "origin": site.origin, "id": id, "paused": site.paused, "multiple": site.logins.count > 1,
            "allowSave": !site.paused, "manual": manual
        ]
        if let action = info["destination"] as? String, let source = info["source"] as? String {
            result["destination"] = action
            result["source"] = source
            result["allowSave"] = false
        }
        var username = flow.lookup(tab: tab, site: site, kind: kind, hint: info["username"] as? String ?? "")
        if manual {
            guard let choice = selected, choice.page == page, choice.origin == site.origin,
                  choice.until > Date() else {
                page.dispatchMessageToScript(withName: "result", userInfo: result)
                return
            }
            username = choice.username
            selected = nil
        }
        if kind != "signup", let username {
            if let login = site.match(username: username) {
                result["account"] = login.username
                result["exists"] = login.password != nil
                if ["login", "password"].contains(kind), info["wantsPassword"] as? Bool == true,
                   let password = login.password {
                    result["password"] = password
                }
            } else if kind == "password", !username.isEmpty {
                // A first-time two-step login hasn't been saved yet.
                result["account"] = username
            } else if !manual, site.needsAccountChoice(kind: kind, username: username) {
                panel.requestChoice(tab: tab, page: page, origin: site.origin)
            }
        }
        page.dispatchMessageToScript(withName: "result", userInfo: result)
    }

    private static func watchNavigation(tab: SFSafariTab, id: String, original: SFSafariPage,
                                        start: String, originalPath: String, submittedDocument: String?) {
        // For full document transitions the submitting page is already gone.
        // Do not keep the URL (which may contain one-time parameters) in a task.
        for delay in [1.25, 2.5, 5, 9, 16, 28] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let pending = flow.pending(tab: tab, id: id) else { return }
                tab.getActivePage { page in
                    guard let page else { return }
                    page.getPropertiesWithCompletionHandler { properties in
                        guard let properties, properties.isActive, let url = properties.url,
                              let destination = Site.origin(url.absoluteString) else { return }
                        DispatchQueue.main.async {
                            guard flow.pending(tab: tab, id: id) != nil else { return }
                            if pending.automatic {
                                // Redirects can lead right back to an error page.
                                // Ask the landing page for status only, never for field values.
                                // Safari can retain its page handle and URL on a successful POST.
                                // The content script checks the document identity and the resulting UI.
                                guard destination == start, let submittedDocument else { return }
                                page.dispatchMessageToScript(withName: "checkCompletion", userInfo: [
                                    "submittedDocument": submittedDocument,
                                    "origin": start, "id": id, "kind": pending.login.password == nil ? "username" : "login"
                                ])
                            } else if page != original || start != destination || originalPath != url.path {
                                review(tab: tab, id: id)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func review(tab: SFSafariTab, id: String) {
        guard let offer = flow.pending(tab: tab, id: id) else { return }
        tab.getContainingWindow { window in
            window?.getActiveTab { active in
                guard active == tab else { return }
                DispatchQueue.main.async {
                    guard let candidate = flow.take(tab: tab, id: offer.id),
                          let site = try? Vault.shared.safariSite(candidate.origin), !site.paused else { return }
                    switch candidate.action(in: site, automaticEnabled: SavePreference.shared.isEnabled) {
                    case .skip: return
                    case .review:
                        panel.review(site: site, login: candidate.login, tab: tab, id: id)
                    case .save:
                        do {
                            try Vault.shared.saveFromSafari(candidate.login, for: candidate.origin, replacing: candidate.original)
                            window?.getToolbarItem { item in
                                item?.setBadgeText("✓")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { item?.setBadgeText(nil) }
                            }
                        } catch {
                            window?.getToolbarItem { $0?.setBadgeText("!") }
                        }
                    }
                }
            }
        }
    }

    static func choose(_ username: String, for site: SiteLogins, in page: SFSafariPage) {
        selected = (page, site.origin, username, Date().addingTimeInterval(5))
        page.dispatchMessageToScript(withName: "choose", userInfo: ["origin": site.origin])
    }

    override func popoverViewController() -> SFSafariExtensionViewController { Self.panel }

    override func popoverWillShow(in window: SFSafariWindow) { Self.panel.prepare(window: window) }
    override func popoverDidClose(in window: SFSafariWindow) { Self.panel.reset() }
}


final class LoginPopover: SFSafariExtensionViewController {
    private var generation = UUID()
    private var pending: (site: SiteLogins, login: Login, tab: SFSafariTab, id: String, expiry: Date)?
    private var lastChoice: (page: SFSafariPage, origin: String, until: Date)?

    func requestChoice(tab: SFSafariTab, page: SFSafariPage, origin: String) {
        guard pending == nil else { return }
        if let lastChoice, lastChoice.page == page, lastChoice.origin == origin, lastChoice.until > Date() { return }
        lastChoice = (page, origin, Date().addingTimeInterval(60))
        tab.getContainingWindow { window in
            window?.getActiveTab { active in
                guard active == tab else { return }
                tab.getActivePage { current in
                    guard current == page else { return }
                    page.getPropertiesWithCompletionHandler { properties in
                        guard let properties, properties.isActive, let url = properties.url,
                              Site.origin(url.absoluteString) == origin else { return }
                        window?.getToolbarItem { $0?.showPopover() }
                    }
                }
            }
        }
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 154))
        preferredContentSize = view.frame.size
    }

    func reset() {
        generation = UUID()
        pending = nil
        if isViewLoaded { view.subviews.forEach { $0.removeFromSuperview() } }
    }

    func review(site: SiteLogins, login: Login, tab: SFSafariTab, id: String) {
        let expiry = Date().addingTimeInterval(60)
        pending = (site, login, tab, id, expiry)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if self?.pending?.id == id { self?.reset(); self?.dismissPopover() }
        }
        tab.getContainingWindow { window in
            window?.getToolbarItem { $0?.showPopover() }
        }
    }

    private func display<Content: View>(_ content: Content) {
        let hosted = NSHostingView(rootView: content.frame(width: 300).padding(12))
        view.subviews.forEach { $0.removeFromSuperview() }
        let size = hosted.fittingSize
        hosted.frame = NSRect(origin: .zero, size: size)
        preferredContentSize = size
        view.addSubview(hosted)
    }

    func prepare(window: SFSafariWindow) {
        let token = UUID()
        generation = token
        window.getActiveTab { [weak self] tab in
            guard let tab else { return }
            tab.getActivePage { page in
                guard let page else { return }
                page.getPropertiesWithCompletionHandler { properties in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        guard let properties, properties.isActive,
                              let url = properties.url, let origin = Site.origin(url.absoluteString) else {
                            self.pending = nil
                            self.display(Text("Open an HTTPS sign-in page and allow Latch access in Safari.").padding())
                            return
                        }
                        if let review = self.pending, review.tab == tab,
                           review.expiry > Date() {
                            self.display(ReviewLogin(site: review.site, login: review.login) { [weak self] in
                                self?.dismissPopover()
                            })
                        } else {
                            self.pending = nil
                            do {
                                var site = try Vault.shared.safariSite(origin)
                                if let route = SafariExtensionHandler.form(in: tab, page: page, url: url),
                                   !site.logins.isEmpty, !site.paused {
                                    let limited = site.limited(to: route)
                                    if limited.logins.isEmpty {
                                        self.display(FormReview(site: site, route: route, close: { [weak self] allowed in
                                            self?.dismissPopover()
                                            if allowed {
                                                page.dispatchMessageToScript(withName: "refresh", userInfo: ["origin": origin])
                                            }
                                        }))
                                        return
                                    }
                                    site = limited
                                }
                                self.display(SiteMenu(site: site, select: { [weak self] username in
                                    SafariExtensionHandler.choose(username, for: site, in: page)
                                    self?.dismissPopover()
                                }, refresh: { [weak self] in
                                    page.dispatchMessageToScript(withName: "refresh", userInfo: ["origin": origin])
                                    self?.dismissPopover()
                                }))
                            } catch { self.display(Text(error.localizedDescription).padding()) }
                        }
                    }
                }
            }
        }
    }
}

private struct FormReview: View {
    let site: SiteLogins
    let route: Site.FormRoute
    let close: (Bool) -> Void
    @State private var selected = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow this sign-in form?").font(.headline)
            Text("This page sends your login to another website. Allow only if you trust both addresses.")
            Text("Page").foregroundStyle(.secondary)
            Text(verbatim: route.page).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("Sends to").foregroundStyle(.secondary)
            Text(verbatim: route.destination).font(.callout).fixedSize(horizontal: false, vertical: true)
            if site.logins.count > 1 {
                Picker("Login", selection: $selected) {
                    Text("Choose a login").tag("")
                    ForEach(site.logins) { login in Text(login.username).tag(login.username) }
                }
            } else if let account = site.logins.first {
                Text(account.username).privacySensitive()
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Not Now") { close(false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Always Allow This Form") {
                    guard let login = site.match(username: selected) else { return }
                    do {
                        try Vault.shared.approveForm(route, for: login)
                        close(true)
                    } catch { self.error = error.localizedDescription }
                }.disabled(site.logins.count > 1 && selected.isEmpty)
            }
        }.padding(6)
    }
}

private struct AccountButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0))
            }
            .onHover { hovering = $0 }
    }
}

private struct AccountList: View {
    let site: SiteLogins
    let select: (String) -> Void

    var body: some View {
        let multiple = site.logins.count > 1
        VStack(alignment: .leading, spacing: 6) {
            if multiple {
                Text("Choose an account to fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(site.logins) { login in
                        let isDefault = multiple && site.preferred == login.username
                        Button { select(login.username) } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: login.username)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .privacySensitive()
                                Spacer(minLength: 0)
                                if isDefault {
                                    Text("Default").font(.caption).foregroundStyle(.secondary).fixedSize()
                                }
                            }
                        }
                        .buttonStyle(AccountButtonStyle())
                        .help(Text("Fill \(login.username)"))
                        .accessibilityLabel(isDefault ? Text("Fill \(login.username), default account") : Text("Fill \(login.username)"))
                    }
                }
            }
            .frame(height: min(CGFloat(site.logins.count) * 36 - 2, 178))
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct SiteMenu: View {
    let site: SiteLogins
    let select: (String) -> Void
    let refresh: () -> Void
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(Site.label(site.origin), systemImage: "lock.fill").font(.headline).lineLimit(2)
            Divider()
            if site.paused {
                Text("Autofill is paused on this site.").foregroundStyle(.secondary)
                Button("Resume on This Site") {
                    do {
                        try Vault.shared.change(site.origin) { $0.paused = false }
                        refresh()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.link)
            } else if site.logins.isEmpty {
                Text("No login saved for this site.").foregroundStyle(.secondary)
            } else {
                AccountList(site: site, select: select)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.padding(6)
    }
}

private struct ReviewLogin: View {
    let site: SiteLogins
    let login: Login
    let close: () -> Void
    @State private var name = ""
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(Site.label(site.origin)).font(.headline)
            let existing = site.logins.first { $0.username == name }
            Text(login.password == nil ? "Save username?" :
                (existing == nil ? "Save login?" : (existing?.password == nil ? "Save password?" : "Update password?")))
                .font(.title3.weight(.semibold))
            TextField("Username or email", text: $name)
                .disabled(!login.username.isEmpty)
                .onAppear { name = login.username }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Not Now", action: close).keyboardShortcut(.cancelAction)
                Button(existing?.password == nil ? "Save" : "Update") {
                    do {
                        let current = try Vault.shared.safariSite(site.origin)
                        guard !current.paused, login.password != nil || existing == nil else { throw VaultError.changed }
                        try Vault.shared.saveFromSafari(Login(username: name, password: login.password),
                                              for: site.origin, replacing: existing)
                        close()
                    } catch { self.error = error.localizedDescription }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                 .buttonStyle(.borderedProminent)
            }
        }.padding(6)
    }
}
