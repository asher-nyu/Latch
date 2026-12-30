#if LATCH_VAULT_TESTS
    import AppKit
    import WebKit

    /// No server. In-memory pages with default-src and form-action disabled. The site and Safari transport are simulated.
    /// Only the isolated vault test host can run this with its temporary access group.
    /// Only records retrieved from the test Keychain supply return-visit autofill.
    @MainActor final class ReturnVisits: NSObject, WKNavigationDelegate {
        private var pageReady = false
        private var sawReload = false
        private var pendingHTML: URL?

        private func loadFixture(_ url: URL) {
            let body: String
            if url == Self.profileURL {
                body = #"<main><h2>My Account</h2><h1>Profile</h1><a href="/account/profile">Profile</a></main>"#
            } else if url == Self.surveyHomeURL {
                body = """
                    <header><button aria-label="My Account">Profile</button></header>
                    <main><h1>Home</h1><button>Create survey</button></main>
                    """
            } else if url == Self.homeURL {
                // The closed profile menu has no account/profile link.
                body = """
                    <header data-automation="top-nav">
                        <button type="button" data-automation="SiteHeader_ProfileButton" aria-label="User profile">
                            <div><span data-automation="user_Avatar"><svg aria-hidden="true" width="20" height="20"
                               data-automation="icon-person"></svg></span></div>
                        </button>
                    </header>
                    """
            } else {
                body = ""
            }
            pendingHTML = url
            // SurveyMonkey's disabled button uses inline styles. All external
            // resources and real form submissions remain blocked.
            let styles = url == loginURL && origin == Self.surveyOrigin ? "; style-src 'unsafe-inline'" : ""
            web.loadHTMLString("""
                <html><head><meta http-equiv="Content-Security-Policy"
                content="default-src 'none'; form-action 'none'; base-uri 'none'\(styles)"></head><body>\(body)</body></html>
                """, baseURL: url)
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async
            -> WKNavigationActionPolicy
        {
            guard let url = action.request.url, action.targetFrame?.isMainFrame == true else { return .cancel }
            // Cancel reloads before WebKit can contact the host. Allow only
            // one main-frame navigation for each explicit loadHTMLString.
            if action.navigationType == .reload && url == loginURL {
                sawReload = true
                DispatchQueue.main.async { self.loadFixture(url) }
                return .cancel
            }
            guard action.navigationType == .other, url == pendingHTML else { return .cancel }
            pendingHTML = nil
            return .allow
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { pageReady = true }
        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            Self.fail("\(key), \(visit): navigation: \(error.localizedDescription)")
        }
        nonisolated private static let accountOrigin = "https://accounts.shutterstock.com"
        nonisolated private static let stockLanding = "https://www.shutterstock.com"
        nonisolated private static let surveyOrigin = "https://auth-us.surveymonkey.com"
        nonisolated private static let surveyLanding = "https://www.surveymonkey.com"
        private static let profileURL = URL(string: stockLanding + "/account/profile")!
        private static let homeURL = URL(string: stockLanding + "/")!
        private static let surveyHomeURL = URL(string: surveyLanding + "/home/")!
        nonisolated private static let layouts = ["doxy", "elementor", "cloud", "business", "istock", "shutterstock"]
            .map { ($0, "https://" + $0 + ".example.invalid") } + [
                ("shutterstock-username", accountOrigin), ("shutterstock-email", accountOrigin),
                ("shutterstock", accountOrigin), ("shutterstock-home", accountOrigin),
                ("surveymonkey", surveyOrigin)
            ]
        // The isolated host also uses this list for cleanup after a failed test.
        nonisolated static var origins: [String] { Array(Set(layouts.map { $0.1 })) + [stockLanding, surveyLanding] }
        private let web: WKWebView
        private let window: NSWindow
        private let world = WKContentWorld.world(name: "LatchReturnTest")
        private let vault: Vault
        private let preference: SavePreference
        private let origin: String
        private var accountReturn: Bool { origin == Self.accountOrigin || origin == Self.surveyOrigin }
        private var landingOrigin: String { origin == Self.surveyOrigin ? Self.surveyLanding : Self.stockLanding }
        private var landingURL: URL {
            if origin == Self.surveyOrigin { return Self.surveyHomeURL }
            return key == "shutterstock-home" ? Self.homeURL : Self.profileURL
        }
        private var loginURL: URL {
            let path = key == "shutterstock-home" ? "/login?next=fixture" : (accountReturn ? "/login" : "/signin")
            return URL(string: origin + path)!
        }
        private let key: String
        private let user: String
        private let password: String
        private var flow = SignInFlow<Int>()
        private var documentID: String?
        private var requestID: String?
        private var saves = 0
        private var filledLogin: Login?
        private var visit = "first sign-in"
        private let tab = 1
        private let bridge = """
            Object.defineProperty(document,'visibilityState',{get:()=>'visible'});
            // Observe the extension's isolated world only. Never read or write a challenge value.
            globalThis.challengeAccesses = 0;
            const input = HTMLInputElement.prototype;
            const value = Object.getOwnPropertyDescriptor(input, 'value');
            Object.defineProperty(input, 'value', {
                ...value,
                get() {
                    if (this.hasAttribute('data-challenge')) { challengeAccesses++; return ''; }
                    return value.get.call(this);
                },
                set(next) {
                    if (this.hasAttribute('data-challenge')) { challengeAccesses++; return; }
                    value.set.call(this, next);
                }
            });
            globalThis.outbox = [];
            globalThis.safari = {
                extension: { dispatchMessage: (name, info) => outbox.push({name,...info}) },
                self: { addEventListener: (name, fn) => { if (name === 'message') globalThis.receive = fn; } }
            };
            """

        static func run(vault: Vault, preference: SavePreference) -> Never {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    guard preference.isEnabled, try vault.all().isEmpty else {
                        fail("expected opt-in and empty test vault")
                    }
                    for (key, origin) in layouts {
                        let token = UUID().uuidString.lowercased()
                        let user = key == "shutterstock-username"
                            ? "member" + token.replacingOccurrences(of: "-", with: "")
                            : token + "@example.invalid"
                        let secret = "fixture-" + UUID().uuidString + " "
                        @MainActor func freshTab() -> ReturnVisits {
                            ReturnVisits(key, origin, user, secret, vault, preference)
                        }
                        // Drop all page, tab and step state before a new visit.
                        try await freshTab().checkReturns(first: true)
                        try await freshTab().checkReturns(first: false)
                        if key == "cloud" {
                            // Business and Cloud can share a sign-in host. The second tab
                            // replaces the prefilled email, then reaches verification.
                            let other = UUID().uuidString.lowercased() + "@example.invalid"
                            let otherSecret = "fixture-" + UUID().uuidString
                            @MainActor func secondTab() -> ReturnVisits {
                                ReturnVisits("business", origin, other, otherSecret, vault, preference)
                            }
                            try await secondTab().checkReturns(first: true)
                            try await secondTab().checkReturns(first: false)
                            let beforeSwitch = try vault.site(origin)
                            guard beforeSwitch.lastUsed == other, beforeSwitch.logins.count == 2 else {
                                fail("second account was not remembered")
                            }
                            let switchBack = freshTab()
                            try await switchBack.load()
                            try await switchBack.signIn(first: false, newDocument: true, switchAccount: true)
                            let afterSwitch = try vault.site(origin)
                            guard afterSwitch.lastUsed == user, afterSwitch.logins == beforeSwitch.logins else {
                                fail("switching back changed a password or left the wrong account selected")
                            }
                            try await freshTab().checkReturns(first: false)
                            print("Simulated two accounts on one host passed second save, verification, reload, switch and fresh visit")
                        }
                        try vault.change(origin) { $0.logins.removeAll() }
                        guard try vault.all().isEmpty else { fail("test record left over") }
                        let result = key == "surveymonkey" ? "two-step login and redirect to Home" :
                            key == "shutterstock-home" ? "return to signed-in homepage" :
                            origin == accountOrigin ? "redirect to account profile" :
                            ["elementor", "business"].contains(key)
                            ? "password accepted, verification challenge untouched" : "signed in"
                        print("Simulated \(key) (\(result)) passed automatic save, logout, refresh and fresh visit")
                    }
                    exit(0)
                } catch { fail("return test: \(error.localizedDescription)") }
            }
            RunLoop.main.run()
            fail("run loop stopped")
        }

        private static func fail(_ reason: String) -> Never {
            print("FAIL: " + reason)
            exit(1)
        }

        private init(
            _ key: String, _ origin: String, _ user: String, _ password: String,
            _ vault: Vault, _ preference: SavePreference
        ) {
            self.key = key
            self.origin = origin
            self.user = user
            self.password = password
            self.vault = vault
            self.preference = preference
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.inactiveSchedulingPolicy = .none
            let size = NSSize(width: 980, height: 620)
            web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
            window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -15000, y: -15000), size: size),
                styleMask: .borderless, backing: .buffered, defer: false)
            super.init()
            web.navigationDelegate = self
            window.isExcludedFromWindowsMenu = true
            window.contentView = web
        }

        private func check(_ condition: Bool, _ reason: String) {
            if !condition { Self.fail("\(key), \(visit): \(reason)") }
        }

        private func js(_ script: String, _ args: [String: Any] = [:], page: Bool = false) async throws -> Any? {
            do {
                return try await web.callAsyncJavaScript(
                    script, arguments: args, in: nil, contentWorld: page ? .page : world)
            } catch { Self.fail("\(key), \(visit): \(script.prefix(22)): \(error.localizedDescription)") }
        }

        private func script(_ name: String) throws -> String {
            try String(contentsOf: Bundle.main.url(forResource: name, withExtension: "js")!, encoding: .utf8)
        }

        private func load(refresh: Bool = false, profile: Bool = false) async throws {
            let url = profile ? landingURL : loginURL
            pageReady = false
            if refresh {
                check(web.reload() != nil, "WebKit could not reload")
            } else {
                loadFixture(url)
            }
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(25))
                if pageReady { break }
            }
            check(pageReady && web.url == url && (!refresh || sawReload), "expected document completion")
            check(
                try await js(
                    "return location.origin === expected && !('fixture' in globalThis)",
                    ["expected": profile ? landingOrigin : origin],
                    page: true) as? Bool == true,
                "did not load a new document")
            // Exercise discovery when the standalone page mounts its form
            // after the content script has already scanned an empty document.
            let delayedForm = accountReturn && key != "shutterstock" && !profile
            if !profile {
                _ = try await js(script("ReturnLayouts"), page: true)
                if !delayedForm { try await resetForm() }
            }
            _ = try await js(bridge + "\n" + script("forms") + "\n" + script("content"))
            if delayedForm { try await resetForm() }
            requestID = nil
        }

        private func resetForm() async throws {
            _ = try await js(
                "makeFixture(key,user,secret);", ["key": key, "user": user, "secret": password], page: true)
            check(
                try await js("return !fixture.email.value && !fixture.password?.value", page: true) as? Bool
                    == true,
                "a return began with pre-populated fields")
        }

        private func message(_ name: String, from expectedOrigin: String? = nil) async throws -> [String: Any] {
            // Repeating page timers can be throttled for an offscreen WebView.
            // Bound a missing message with the host clock instead.
            let deadline = ContinuousClock.now + .seconds(4)
            var message: [String: Any]?
            repeat {
                message = try await js("return outbox.shift() || null") as? [String: Any]
                if message != nil { break }
                try await Task.sleep(for: .milliseconds(40))
            } while ContinuousClock.now < deadline
            guard let info = message, let id = info["id"] as? String, UUID(uuidString: id) != nil,
                info["origin"] as? String == (expectedOrigin ?? origin)
            else { Self.fail("\(key), \(visit): missing \(name)") }
            check(info["name"] as? String == name, "expected \(name), got \(info["name"] ?? "unknown")")
            return info
        }

        private func lookup(_ kind: String, newDocument: Bool = false, editedUsername: Bool = false) async throws {
            let info = try await message("request")
            check(
                info["kind"] as? String == kind && info["manual"] as? Bool == false && info["destination"] == nil
                    && info["password"] == nil, "unexpected lookup: \(kind)")
            guard let document = info["documentID"] as? String, UUID(uuidString: document) != nil else {
                Self.fail("invalid document ID")
            }
            check(newDocument ? document != documentID : document == documentID, "incorrect document lifecycle")
            if editedUsername {
                check(info["id"] as? String != requestID && info["username"] as? String == user
                        && info["usernameEdited"] as? Bool == true, "expected a lookup for the typed username")
            }
            documentID = document
            requestID = info["id"] as? String
            let site = try vault.safariSite(origin)
            let hint = info["username"] as? String ?? ""
            if origin == Self.surveyOrigin && kind == "password" {
                check(hint == user, "password lookup lost the submitted account")
            }
            let username = flow.lookup(
                tab: tab, site: site, kind: kind, hint: hint,
                usernameEdited: info["usernameEdited"] as? Bool == true)
            var reply: [String: Any] = ["id": requestID!, "origin": origin, "allowSave": preference.isEnabled,
                                        "multiple": site.logins.count > 1]
            filledLogin = nil
            let needsPassword = info["wantsPassword"] as? Bool == true
            check(needsPassword == (kind != "username"), "password requested at the wrong step")
            if let username, let found = site.match(username: username) {
                reply["account"] = found.username
                reply["exists"] = found.password != nil
                if needsPassword {
                    reply["password"] = found.password
                    filledLogin = found
                }
            } else if kind == "password" {
                reply["account"] = username
            }
            _ = try await js("receive({name:'result',message:reply})", ["reply": reply])
        }

        private func proposal(_ kind: String) async throws -> String {
            let info = try await message(kind == "username" ? "step" : "candidate")
            let id = info["id"] as! String
            check(
                info["kind"] as? String == kind && info["requestID"] as? String == requestID,
                "wrong submission source")
            let offer = flow.propose(
                tab: tab, site: try vault.safariSite(origin), id: id, kind: kind,
                username: info["username"] as? String ?? "", password: info["password"] as? String,
                usernameEdited: info["usernameEdited"] as? Bool == true, automatic: preference.isEnabled,
                verifiedPath: web.url?.path, submittedDocument: documentID)
            if kind == "username" {
                check(info["password"] == nil && info["username"] as? String == user, "email step")
            } else {
                check(offer?.login == Login(username: user, password: password), "incomplete save proposal")
            }
            return id
        }

        private func completion(id: String, kind: String) async throws -> SignInFlow<Int>.Offer {
            var expectedKeys: Set<String> = ["name", "origin", "id", "kind"]
            if accountReturn {
                guard let documentID, kind == (origin == Self.surveyOrigin ? "password" : "login"),
                      let offer = flow.pending(tab: tab, id: id) else {
                    Self.fail("missing standalone sign-in")
                }
                try await load(profile: true)
                guard let landing = web.url, offer.allowsAccountReturn(to: landing) else {
                    Self.fail("profile return was not recognized")
                }
                check(flow.accountReturn(tab: tab, to: landing, document: documentID) == nil,
                      "the submitted document should not confirm its own redirect")
                check(!offer.allowsAccountReturn(to: origin == Self.surveyOrigin ? Self.profileURL : Self.surveyHomeURL),
                      "another site's account page could confirm this submission")
                let ready = try await message("accountReady", from: landingOrigin)
                guard Set(ready.keys) == ["name", "origin", "id"], let next = ready["id"] as? String,
                      flow.accountReturn(tab: tab, to: landing, document: next)?.id == id
                else { Self.fail("profile readiness must match the pending login on this tab") }
                // Only the submission reference goes to the new document.
                _ = try await js("""
                    receive({name: 'checkCompletion', message: {
                        id, origin, kind: 'login', submittedDocument, accountReturn: true
                    }});
                    """, ["id": id, "origin": landingOrigin, "submittedDocument": documentID])
                expectedKeys.insert("accountReturn")
            }
            let info = try await message("finished", from: accountReturn ? landingOrigin : origin)
            guard info["id"] as? String == id, info["kind"] as? String == (accountReturn ? "login" : kind),
                Set(info.keys) == expectedKeys, !accountReturn || info["accountReturn"] as? Bool == true,
                let candidate = flow.take(tab: tab, id: id), candidate.origin == origin
            else { Self.fail("completion did not match the submitted pair") }
            return candidate
        }

        private func clickAction() async throws {
            guard
                let point = try await js(
                    """
                    const box=fixture.action.getBoundingClientRect();
                    if (!box.width || !box.height) return null;
                    return [box.left+box.width/2,box.top+box.height/2];
                    """, page: true) as? [Double]
            else { Self.fail("missing fixture action") }
            // Only this offscreen web view receives the click.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: point[0], y: web.bounds.height - point[1]),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
            try await Task.sleep(for: .milliseconds(85))
        }

        private func signIn(first: Bool, newDocument: Bool, switchAccount: Bool = false) async throws {
            let split = origin != Self.accountOrigin && !["istock", "shutterstock"].contains(key)
            let initial = try vault.safariSite(origin)
            try await lookup(split ? "username" : "login", newDocument: newDocument)
            if first || switchAccount {
                if !initial.logins.isEmpty {
                    check(try await js("return fixture.email.value === recent && recent !== user",
                                       ["recent": initial.lastUsed ?? "", "user": user], page: true) as? Bool == true,
                          "expected previous email before switching")
                }
                _ = try await js(
                    "fixture.email.focus();fixture.email.select();document.execCommand('insertText',false,user)", ["user": user],
                    page: true)
            }
            check(
                try await js(
                    "return fixture.email.value === user && (!split || !fixture.password?.value)",
                    ["user": user, "split": split], page: true) as? Bool == true, "email or hidden field mismatch")
            var kind = "login"
            if first && accountReturn && !split {
                // A pause before the password triggers a second lookup. Wait
                // for the actual request and reply before typing the password.
                try await lookup(kind, editedUsername: true)
            }
            if split {
                try await clickAction()
                if key == "elementor" {
                    check(try await js("return fixture.state === 'login' && fixture.password.checkVisibility()",
                                       page: true) as? Bool == true, "primary Continue did not reveal the password")
                } else if key == "surveymonkey" {
                    check(try await js("""
                        return fixture.email.type === 'hidden' && fixture.email.value === user &&
                            !fixture.password.value && fixture.action.disabled &&
                            getComputedStyle(fixture.action).pointerEvents === 'none';
                        """, ["user": user], page: true) as? Bool == true,
                        "expected hidden username and disabled Log in before password lookup")
                }
                let stepID = try await proposal("username")
                kind = ["doxy", "elementor"].contains(key) ? "login" : "password"
                try await lookup(kind)
                check(flow.pending(tab: tab, id: stepID) == nil, "email-only offer survived the password step")
                if first {
                    check(try vault.site(origin) == initial, "email alone was saved")
                }
            }
            if first {
                _ = try await js(
                    "fixture.password.focus();document.execCommand('insertText',false,secret)",
                    ["secret": password], page: true)
            }
            check(
                try await js(
                    "return fixture.password?.value === secret && (!fixture.email || fixture.email.value === user)",
                    ["secret": password, "user": user], page: true) as? Bool == true, "password or account mismatch"
            )
            if key == "surveymonkey" {
                check(try await js("""
                    return !fixture.action.disabled && getComputedStyle(fixture.action).pointerEvents !== 'none';
                    """, page: true) as? Bool == true, "password input did not enable Log in")
            } else if key == "shutterstock-username" {
                check(try await js("""
                    return fixture.email.form.noValidate && fixture.email.validity.typeMismatch &&
                        fixture.email.form.matches(':invalid') && fixture.password.validity.valid;
                    """, page: true) as? Bool == true, "expected the member name to fail only email validation")
            }
            try await clickAction()
            let state = try await js("return fixture.state", page: true) as? String
            let challenge = key == "business" || key == "elementor"
            check(state == (challenge ? "mfa" : "accepted"), "fixture rejected the submission")
            if first {
                let id = try await proposal(kind)
                let candidate = try await completion(id: id, kind: kind)
                let before = try vault.safariSite(origin)
                check(
                    before == initial
                        && candidate.action(in: before, automaticEnabled: preference.isEnabled) == .save,
                    "expected automatic save")
                try vault.saveFromSafari(candidate.login, for: candidate.origin, replacing: candidate.original)
                saves += 1
            } else if initial.logins.count > 1 {
                let usage = try await message("used")
                guard let filledLogin, let id = usage["id"] as? String,
                    Set(usage.keys) == ["name", "origin", "id", "kind", "requestID"],
                    usage["requestID"] as? String == requestID, usage["kind"] as? String == kind,
                    let proposal = flow.propose(tab: tab, site: initial, id: id, kind: kind,
                                                username: filledLogin.username, password: filledLogin.password,
                                                automatic: preference.isEnabled), proposal.usageOnly,
                    try vault.site(origin) == initial,
                    try await message("finished")["id"] as? String == id,
                    let confirmed = flow.take(tab: tab, id: id),
                    confirmed.action(in: initial, automaticEnabled: preference.isEnabled) == .remember
                else { Self.fail("incorrect account-use event or save confirmation") }
                try vault.rememberUse(confirmed.login, for: origin)
            }
            check(try await js("return outbox.length === 0") as? Bool == true, "unexpected extra message")
            if challenge {
                check(
                    try await js(
                        """
                        const root = document.querySelector('descope-wc')?.shadowRoot ?? document;
                        const boxes = root.querySelectorAll('[data-challenge]');
                        return challengeAccesses === 0 && boxes.length === count &&
                            Array.from(boxes).every(box => box.matches(':placeholder-shown')) &&
                            !root.querySelector('[data-email], [data-password], [data-action], descope-container');
                        """, ["count": key == "elementor" ? 6 : 1]) as? Bool == true,
                    "expected untouched verification controls in place of the login")
            }
            let saved = try vault.site(origin).logins.filter { $0.username == user }
            check(
                saved.count == 1 && saved.first?.username == user && saved.first?.password == password
                    && saved.first?.history.isEmpty == true, "unexpected vault record")
            if accountReturn {
                check(try vault.site(landingOrigin).logins.isEmpty, "saved a login on the profile host")
                check(try vault.safariSite(landingOrigin).logins.isEmpty, "profile host can fill the login")
            }
        }

        private func checkReturns(first: Bool) async throws {
            if !first { visit = "fresh visit" }
            try await load()
            try await signIn(first: first, newDocument: true)
            if first {
                visit = "logout"
                if accountReturn { try await load() } else { try await resetForm() }
                try await signIn(first: false, newDocument: accountReturn)
                visit = "refresh"
                try await load(refresh: true)
                try await signIn(first: false, newDocument: true)
            }
            check(saves == (first ? 1 : 0), "unexpected number of writes")
        }
    }
#endif
