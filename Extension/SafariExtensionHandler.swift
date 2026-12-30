import SafariServices
import SwiftUI

final class SafariExtensionHandler: SFSafariExtensionHandler {
    private static let panel = LoginPopover()
    private struct PickerChoice {
        let id = UUID().uuidString
        let origin: String
        let username: String
        let until = Date().addingTimeInterval(5)
        // Keep only the identity of the reply, never the password or its history.
        var reply: (id: String, document: String, changedAt: Date?, hasPassword: Bool)?
    }
    private static var selections: [SFSafariPage: PickerChoice] = [:]
    private static var latestLookups: [SFSafariPage: String] = [:]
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
        var parentOrigin: String?
        var previousLookup: (id: String, until: Date)?
        var filled: (username: String, changedAt: Date?)?
    }

    // Expose a short-lived explanation via the existing empty-state help.
    // No login data, site text, or verification codes are logged or stored.
    private enum SaveStage: String {
        case frame = "An embedded login requested a visibility check."
        case identifier = "The email step was recognized."
        case submitted = "The password was submitted. A completed password step has not been confirmed."
        case checkingProfile = "The account page opened. Waiting for confirmation of sign-in."
        case returned = "The sign-in form reappeared before Latch could confirm the login."
        case profileAlert = "The account page displayed an alert before Latch could confirm the login."
        case rejected = "The sign-in page indicated an error."
        case skipped = "The submitted login could not be matched safely."
        case storage = "Latch could not save the login to Keychain."
    }

    // A new document can replace the verified lookup before the user returns
    // to the form. Keep only the short-lived diagnostic separate from it.
    private static var progress: [SFSafariTab: (origin: String, stage: SaveStage, until: Date)] = [:]
    private static func mark(_ stage: SaveStage?, tab: SFSafariTab, origin: String) {
        progress[tab] = stage.map { (origin, $0, Date().addingTimeInterval(180)) }
        if stage != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 181) {
                progress = progress.filter { $0.value.until > Date() }
            }
        }
    }
    private static var verified = [String: VerifiedRequest]()
    // The Safari page belongs to the parent. Its isolated script can confirm
    // which frame is visible, but cannot select the account host for a lookup.
    private struct DialogLookup {
        let page: SFSafariPage
        let tab: SFSafariTab
        let parent: String
        let parentPath: String
        let account: String
        let path: String
        let until: Date
        let request: [String: Any]
    }
    private static var dialogs = [String: DialogLookup]()
    // Only this exact active page may respond to a status-only account
    // check. Scope its lifetime to the submitted offer, without retaining URLs.
    private struct AccountProbe {
        let id: String
        let page: SFSafariPage
        let origin: String
        let path: String
    }
    private static var accountProbes = [SFSafariTab: AccountProbe]()
    private static var reviewable: [SFSafariTab: (page: SFSafariPage, route: Site.FormRoute, until: Date)] = [:]

    // Explain the last field match on demand. Reuse the tab's short-lived
    // verification rather than logging site visits, field values or accounts.
    fileprivate static func detectionHelp(in tab: SFSafariTab, page: SFSafariPage, url: URL) -> String {
        guard let origin = Site.origin(url.absoluteString) else { return "" }
        guard let match = verified.values.first(where: {
            $0.tab == tab && $0.page == page && $0.expiry > Date() &&
            ($0.parentOrigin == origin || ($0.parentOrigin == nil && $0.path == url.path && $0.origin == origin))
        }) else {
            if let event = progress[tab], event.until > Date(), event.origin == origin, event.stage == .frame {
                return event.stage.rawValue
            }
            return "No recent sign-in field match on this page."
        }
        let field: String
        switch match.kind {
        case "username": field = "Last detected a username field on this page."
        case "login": field = "Last detected username and password fields on this page."
        case "password": field = "Last detected a password field on this page."
        case "signup": field = "Last detected an account creation form on this page."
        default: field = "Last detected a password change form on this page."
        }
        let saving = SavePreference.shared.isEnabled ? "Automatic saving is on." : "Automatic saving is off."
        let status = progress[tab].flatMap {
            $0.origin == match.origin && $0.until > Date() && $0.stage != .frame ? $0.stage.rawValue : nil
        }
        return [field, saving, status].compactMap { $0 }.joined(separator: " ")
    }

    static func form(in tab: SFSafariTab, page: SFSafariPage, url: URL) -> Site.FormRoute? {
        guard let item = reviewable[tab], item.page == page, item.until > Date(),
              item.route.page == url.absoluteString else { return nil }
        return item.route
    }

    private static func dialogMessage(_ name: String, page: SFSafariPage, origin: String,
                                      id: String, info: [String: Any]) {
        page.getContainingTab { tab in
            page.getPropertiesWithCompletionHandler { properties in
                guard let properties, properties.isActive, let url = properties.url,
                      let parent = Site.origin(url.absoluteString) else { return }
                DispatchQueue.main.async {
                    if name == "dialogReady" {
                        guard info.count == 2, parent == origin, let item = dialogs[id],
                              item.page == page, item.tab == tab, item.parent == parent,
                              item.parentPath == url.path, item.until > Date() else { return }
                        dialogs[id] = nil
                        guard let parentSite = try? Vault.shared.site(parent), !parentSite.paused,
                              let site = try? Vault.shared.safariSite(item.account), !site.paused else { return }
                        provide(site, kind: "login", page: page, tab: tab, id: id, info: item.request,
                                path: item.path, parent: parent)
                        return
                    }
                    guard name == "request", info["kind"] as? String == "login",
                          info["parentOrigin"] as? String == parent,
                          Site.canEmbedLogin(parent: parent, account: origin),
                          info["source"] == nil, info["destination"] == nil, info["password"] == nil,
                          let document = info["documentID"] as? String, UUID(uuidString: document) != nil,
                          let path = info["accountPath"] as? String, path.hasPrefix("/"), path.utf8.count <= 2048,
                          let index = info["frameIndex"] as? Int, (0..<1024).contains(index),
                          let points = info["points"] as? [Int], points.count == 4,
                          points.allSatisfy({ (1...65535).contains($0) }) else { return }
                    dialogs = dialogs.filter { $0.value.until > Date() && $0.value.tab != tab }
                    mark(.frame, tab: tab, origin: parent)
                    dialogs[id] = DialogLookup(page: page, tab: tab, parent: parent, parentPath: url.path,
                                               account: origin, path: path,
                                               until: Date().addingTimeInterval(2), request: info)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { dialogs[id] = nil }
                    page.dispatchMessageToScript(withName: "checkDialog", userInfo: [
                        "origin": parent, "id": id, "accountOrigin": origin,
                        "frameIndex": index, "points": points
                    ])
                }
            }
        }
    }

    private static func authorize(page: SFSafariPage, tab: SFSafariTab, id: String, origin: String,
                                  path: String, document: String, kind: String, info: [String: Any],
                                  parent: String? = nil) {
        if kind == "login", flow.returnedToLogin(tab: tab, origin: origin, path: path, document: document) {
            accountProbes[tab] = nil
            mark(.returned, tab: tab, origin: origin)
        }
        var previous: (id: String, until: Date)?
        if kind == "login", info["manual"] as? Bool != true,
           let key = info["acknowledgedID"] as? String, let old = verified[key],
           old.tab == tab, old.page == page, old.documentID == document, old.parentOrigin == parent,
           old.kind == kind, old.origin == origin, old.path == path, old.expiry > Date() {
            previous = (key, min(old.expiry, Date().addingTimeInterval(3)))
        }
        verified = verified.filter { $0.value.expiry > Date() && $0.value.tab != tab }
        verified[id] = VerifiedRequest(page: page, tab: tab, origin: origin, path: path, documentID: document,
                                       kind: kind, expiry: Date().addingTimeInterval(900),
                                       parentOrigin: parent, previousLookup: previous)
        DispatchQueue.main.asyncAfter(deadline: .now() + 901) { verified[id] = nil }
    }

    override func messageReceived(withName name: String, from page: SFSafariPage, userInfo: [String: Any]?) {
        guard let info = userInfo, let origin = info["origin"] as? String,
              let id = info["id"] as? String, UUID(uuidString: id) != nil else { return }
        if name == "choiceFilled" {
            // The isolated script confirms the fields accepted the fill. Only
            // the native picker can name the login or authorize this update.
            guard info.count == 3, let document = info["documentID"] as? String else { return }
            DispatchQueue.main.async {
                guard let choice = Self.selections[page], let reply = choice.reply,
                      choice.until > Date(), choice.origin == origin,
                      reply.id == id, reply.document == document else { return }
                Self.selections[page] = nil
                guard let site = try? Vault.shared.safariSite(origin),
                      let login = site.match(username: choice.username),
                      login.passwordChangedAt == reply.changedAt,
                      (login.password != nil) == reply.hasPassword else { return }
                // An older response from another tab must not undo this choice.
                Self.selections = Self.selections.filter {
                    $0.value.origin != origin || $0.value.until > choice.until
                }
                try? Vault.shared.rememberUse(login, for: origin)
            }
            return
        }
        if name == "dialogReady" || (name == "request" && info["parentOrigin"] != nil) {
            Self.dialogMessage(name, page: page, origin: origin, id: id, info: info)
            return
        }
        if name == "accountReady" {
            // The landing script can ask for a check but cannot supply a
            // submission ID or authorize a save. Re-read Safari's current URL.
            guard info.count == 2,
                  origin == SiteLogins.surveyHome || SiteLogins(origin: origin).standaloneSignIn != nil else { return }
            page.getContainingTab { tab in
                page.getPropertiesWithCompletionHandler { properties in
                    guard let properties, properties.isActive, let url = properties.url,
                          Site.origin(url.absoluteString) == origin else { return }
                    DispatchQueue.main.async {
                        guard let pending = Self.flow.accountReturn(tab: tab, to: url, document: id) else { return }
                        Self.checkAccountPage(tab: tab, page: page, url: url, pending: pending)
                    }
                }
            }
            return
        }
        guard let kind = info["kind"] as? String,
              ["username", "login", "password", "change", "signup"].contains(kind),
              ["request", "step", "candidate", "used", "finished", "rejected"].contains(name) else { return }

        if name == "candidate" || name == "step" || name == "used" {
            guard let requestID = info["requestID"] as? String else { return }
            guard (name == "step") == (kind == "username") else { return }
            func propose(in tab: SFSafariTab, path: String, documentID: String?, parent: String? = nil) {
                guard let site = try? Vault.shared.safariSite(origin), !site.paused else { return }
                let automatic = SavePreference.shared.isEnabled
                guard documentID != nil || !automatic else { return }
                var username = info["username"] as? String ?? ""
                var password = info["password"] as? String
                if name == "used" {
                    // Only a verified fill for this page can identify an unchanged login.
                    guard documentID != nil, kind == "password" || kind == "login",
                          let filled = Self.verified[requestID]?.filled,
                          let login = site.match(username: filled.username), login.password != nil,
                          login.passwordChangedAt == filled.changedAt else { return }
                    username = login.username
                    password = login.password
                }
                if Self.flow.propose(tab: tab, site: site, id: id, kind: kind,
                                     username: username, password: password,
                                     usernameEdited: name != "used" && info["usernameEdited"] as? Bool == true,
                                     automatic: automatic, verifiedPath: documentID == nil ? nil : path,
                                     submittedDocument: documentID, embeddingOrigin: parent) != nil {
                    Self.accountProbes[tab] = nil
                    Self.mark(name == "step" ? .identifier : .submitted, tab: tab, origin: origin)
                    Self.watchNavigation(tab: tab, id: id, original: page, start: origin,
                                         originalPath: path)
                } else if name == "candidate" && site.logins.isEmpty {
                    Self.mark(.skipped, tab: tab, origin: origin)
                }
                for seconds in [46, 121] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds)) {
                        Self.flow.expire()
                        if Self.accountProbes[tab]?.id == id { Self.accountProbes[tab] = nil }
                    }
                }
            }
            DispatchQueue.main.async {
                // A click can arrive between the second username lookup and
                // its reply. Acknowledge only its own verified predecessor,
                // for this document's save proposal, never for a fill.
                let previous = name == "candidate" && kind == "login" ? Self.verified.values.first {
                    $0.page == page && $0.previousLookup?.id == requestID &&
                    ($0.previousLookup?.until ?? .distantPast) > Date()
                } : nil
                if let request = Self.verified[requestID] ?? previous, request.expiry > Date(),
                   request.page == page, request.origin == origin, request.kind == kind {
                    propose(in: request.tab, path: request.path, documentID: request.documentID,
                            parent: request.parentOrigin)
                    return
                }
                guard name != "used" else { return }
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
        // Safari's asynchronous property reads can finish in reverse order.
        // Don't let an earlier auto-fill evict a later verified picker lookup.
        if name == "request" {
            DispatchQueue.main.async {
                if Self.selections[page]?.reply != nil { Self.selections[page] = nil }
                Self.latestLookups[page] = id
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                    if Self.latestLookups[page] == id { Self.latestLookups[page] = nil }
                }
            }
        }
        page.getContainingTab { tab in
            page.getPropertiesWithCompletionHandler { properties in
                guard let properties, properties.isActive, let url = properties.url,
                      Site.origin(url.absoluteString) == origin else { return }
                DispatchQueue.main.async {
                    do {
                        if name == "finished" || name == "rejected" {
                            guard let pending = Self.flow.pending(tab: tab, id: id) else { return }
                            if origin != pending.origin {
                                guard kind == "login", info["accountReturn"] as? Bool == true,
                                      pending.allowsAccountReturn(to: url),
                                      let probe = Self.accountProbes[tab], probe.id == id,
                                      probe.page == page, probe.origin == origin, probe.path == url.path,
                                      try !Vault.shared.safariSite(origin).paused else { return }
                            } else if info["accountReturn"] != nil ||
                                      (pending.requiresAccountReturn && name == "finished") {
                                // An empty intermediate document on the login host
                                // cannot attest to the state of the destination.
                                return
                            }
                            Self.accountProbes[tab] = nil
                            if name == "rejected" {
                                // A later navigation must never complete a rejected submission.
                                _ = Self.flow.take(tab: tab, id: id)
                                let reason: SaveStage = info["returnedForm"] as? Bool == true
                                    ? .returned : (origin == pending.origin ? .rejected : .profileAlert)
                                Self.mark(reason, tab: tab, origin: pending.origin)
                                return
                            }
                            Self.review(tab: tab, id: id)
                            return
                        }
                        if name == "request" {
                            guard Self.latestLookups[page] == id else { return }
                            Self.latestLookups[page] = nil
                            var site = try Vault.shared.safariSite(origin)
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
                            Self.provide(site, kind: kind, page: page, tab: tab, id: id, info: info, path: url.path)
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
                                tab: SFSafariTab, id: String, info: [String: Any],
                                path: String, parent: String? = nil) {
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
        let hint = info["username"] as? String ?? ""
        let external = info["destination"] != nil
        // Validate the exact click before touching the tab's verified request
        // or its two-step login. An older lookup may finish after a newer click.
        var chosen: String?
        if manual {
            guard var choice = selections[page], choice.reply == nil, choice.id == info["choiceID"] as? String,
                  choice.origin == site.origin, choice.until > Date(),
                  let document = info["documentID"] as? String, UUID(uuidString: document) != nil,
                  kind != "signup", kind != "change", let login = site.match(username: choice.username) else {
                page.dispatchMessageToScript(withName: "result", userInfo: result)
                return
            }
            choice.reply = (id, document, login.passwordChangedAt, login.password != nil)
            selections[page] = choice
            flow.cancel(tab: tab)
            chosen = choice.username
        }
        if !site.paused && !external,
           let documentID = info["documentID"] as? String, UUID(uuidString: documentID) != nil {
            authorize(page: page, tab: tab, id: id, origin: site.origin, path: path,
                      document: documentID, kind: kind, info: info, parent: parent)
        }
        // Never carry an identifier from an earlier step onto an external form.
        let username = chosen ?? flow.lookup(tab: tab, site: site, kind: kind, hint: hint,
                                            usernameEdited: external || info["usernameEdited"] as? Bool == true)
        if kind != "signup", let username {
            if let login = site.match(username: username) {
                result["account"] = login.username
                result["exists"] = login.password != nil
                if ["login", "password"].contains(kind), info["wantsPassword"] as? Bool == true,
                   let password = login.password {
                    result["password"] = password
                    if !external && site.logins.count > 1 {
                        verified[id]?.filled = (login.username, login.passwordChangedAt)
                    }
                }
            } else if !username.isEmpty, !external, !manual,
                      kind == "password" || (kind == "login" && hint.isEmpty) {
                // A first-time two-step login hasn't been saved yet.
                result["account"] = username
            }
        }
        page.dispatchMessageToScript(withName: "result", userInfo: result)
    }

    private static func checkAccountPage(tab: SFSafariTab, page: SFSafariPage, url: URL,
                                         pending: SignInFlow<SFSafariTab>.Offer) {
        guard pending.allowsAccountReturn(to: url), let submitted = pending.submittedDocument,
              let destination = Site.origin(url.absoluteString),
              let landing = try? Vault.shared.safariSite(destination), !landing.paused else { return }
        if accountProbes[tab]?.id != pending.id {
            mark(.checkingProfile, tab: tab, origin: pending.origin)
        }
        accountProbes[tab] = AccountProbe(id: pending.id, page: page, origin: destination, path: url.path)
        var check: [String: Any] = [
            "submittedDocument": submitted, "origin": destination, "id": pending.id,
            "kind": "login", "accountReturn": true
        ]
        if pending.embeddingOrigin == destination && pending.origin != "https://accounts.shutterstock.com" {
            check["dialogOrigin"] = pending.origin
        }
        page.dispatchMessageToScript(withName: "checkCompletion", userInfo: check)
    }

    private static func watchNavigation(tab: SFSafariTab, id: String, original: SFSafariPage,
                                        start: String, originalPath: String) {
        // For full document transitions the submitting page is already gone.
        // Do not keep the URL (which may contain one-time parameters) in a task.
        for delay in [1.25, 2.5, 5, 9, 16, 28, 36, 43] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard flow.pending(tab: tab, id: id) != nil else { return }
                tab.getActivePage { page in
                    guard let page else { return }
                    page.getPropertiesWithCompletionHandler { properties in
                        guard let properties, properties.isActive, let url = properties.url,
                              let destination = Site.origin(url.absoluteString) else { return }
                        DispatchQueue.main.async {
                            guard let pending = flow.pending(tab: tab, id: id) else { return }
                            if pending.automatic || pending.usageOnly {
                                // Redirects can lead right back to an error page.
                                // Ask the landing page for status only, never for field values.
                                // Safari can retain its page handle and URL on a successful POST.
                                // The content script checks the document identity and the resulting UI.
                                if destination != start {
                                    checkAccountPage(tab: tab, page: page, url: url, pending: pending)
                                    return
                                }
                                guard let submittedDocument = pending.submittedDocument else { return }
                                page.dispatchMessageToScript(withName: "checkCompletion", userInfo: [
                                    "submittedDocument": submittedDocument,
                                    "origin": destination, "id": id, "kind": pending.login.password == nil ? "username" : "login"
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
                    case .skip:
                        mark(.skipped, tab: tab, origin: candidate.origin)
                        return
                    case .review:
                        panel.review(site: site, login: candidate.login, tab: tab, id: id)
                    case .remember:
                        do {
                            try Vault.shared.rememberUse(candidate.login, for: candidate.origin)
                            mark(nil, tab: tab, origin: candidate.origin)
                        } catch {
                            mark(.storage, tab: tab, origin: candidate.origin)
                        }
                    case .save:
                        do {
                            try Vault.shared.saveFromSafari(candidate.login, for: candidate.origin,
                                                            replacing: candidate.original, completedSignIn: candidate.signIn)
                            mark(nil, tab: tab, origin: candidate.origin)
                            window?.getToolbarItem { item in
                                item?.setBadgeText("✓")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { item?.setBadgeText(nil) }
                            }
                        } catch {
                            mark(.storage, tab: tab, origin: candidate.origin)
                            window?.getToolbarItem { $0?.setBadgeText("!") }
                        }
                    }
                }
            }
        }
    }

    // Resolve the login destination locally. Never use a frame's URL, query,
    // or redirect target, even if the parent page has a valid website grant.
    static func openSignIn(in tab: SFSafariTab, page: SFSafariPage, origin: String) {
        tab.getActivePage { current in
            guard current == page else { return }
            page.getPropertiesWithCompletionHandler { properties in
                guard let properties, properties.isActive, let url = properties.url,
                      Site.origin(url.absoluteString) == origin,
                      let parent = try? Vault.shared.safariSite(origin),
                      let destination = parent.standaloneSignIn,
                      let accountOrigin = Site.origin(destination.absoluteString),
                      let account = try? Vault.shared.safariSite(accountOrigin), !account.paused else { return }
                tab.navigate(to: destination)
            }
        }
    }

    static func choose(_ username: String, for site: SiteLogins, in page: SFSafariPage) {
        let choice = PickerChoice(origin: site.origin, username: username)
        let id = choice.id
        selections[page] = choice
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if selections[page]?.id == id { selections[page] = nil }
        }
        page.dispatchMessageToScript(withName: "choose", userInfo: ["origin": site.origin, "choiceID": id])
    }

    override func popoverViewController() -> SFSafariExtensionViewController { Self.panel }

    override func popoverWillShow(in window: SFSafariWindow) { Self.panel.prepare(window: window) }
    override func popoverDidClose(in window: SFSafariWindow) { Self.panel.reset() }
}


final class LoginPopover: SFSafariExtensionViewController {
    private var generation = UUID()
    private var pending: (site: SiteLogins, login: Login, tab: SFSafariTab, id: String, expiry: Date)?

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
                                let help = SafariExtensionHandler.detectionHelp(in: tab, page: page, url: url)
                                self.display(SiteMenu(site: site, detectionHelp: help, openSignIn: { [weak self] in
                                    self?.dismissPopover()
                                    SafariExtensionHandler.openSignIn(in: tab, page: page, origin: origin)
                                }, select: { [weak self] username in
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
                        let isLastUsed = site.showsLastUsed(for: login)
                        Button { select(login.username) } label: {
                            HStack(spacing: 8) {
                                Text(verbatim: login.username)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .privacySensitive()
                                Spacer(minLength: 0)
                                if isLastUsed {
                                    Text("Last Used")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize()
                                }
                            }
                        }
                        .buttonStyle(AccountButtonStyle())
                        .help(Text("Fill \(login.username)"))
                        .accessibilityLabel(Text("Fill \(login.username)"))
                        .accessibilityValue(isLastUsed ? Text("Last Used") : Text(""))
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
    let detectionHelp: String
    let openSignIn: () -> Void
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
                    .accessibilityLabel(Text("No login saved for this site. \(detectionHelp)"))
                    .help(detectionHelp)
            } else {
                AccountList(site: site, select: select)
            }
            if let host = site.standaloneSignIn?.host {
                Button("Sign in at \(host)", action: openSignIn).buttonStyle(.link)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .accessibilityElement(children: .contain)
        .padding(6)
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
                                              for: site.origin, replacing: existing, completedSignIn: false)
                        close()
                    } catch { self.error = error.localizedDescription }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                 .buttonStyle(.borderedProminent)
            }
        }.padding(6)
    }
}
