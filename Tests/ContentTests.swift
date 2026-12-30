// Run from the project directory with: swift Tests/ContentTests.swift
// No live website, login, installed extension, Keychain or Safari session is used.
// The isolated content world receives synthetic Safari messages and fake fields.
import AppKit
import WebKit

@MainActor
final class ContentTests: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private let testWindow: NSWindow
    private let world = WKContentWorld.world(name: "LatchTests")
    private let source: String
    private var failures = [String]()
    private var count = 0

    override init() {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Extension/Resources")
        let scripts = ["forms.js", "content.js"].map { file in
            try! String(contentsOf: directory.appending(path: file), encoding: .utf8)
        }
        source = scripts.joined(separator: "\n")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let size = NSSize(width: 980, height: 620)
        web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        testWindow = NSWindow(contentRect: NSRect(origin: NSPoint(x: -15000, y: -15000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        testWindow.isExcludedFromWindowsMenu = true
        testWindow.contentView = web
        web.navigationDelegate = self
    }

    func run() {
        let html = #"<html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; form-action 'none'"></head><body></body></html>"#
        web.loadHTMLString(html, baseURL: URL(string: "https://accounts.example.invalid/sign-in"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                try await checks()
            } catch {
                let error = error as NSError
                print(error.localizedDescription, error.userInfo["WKJavaScriptExceptionMessage"] ?? "")
                exit(1)
            }
            for failure in failures { print("FAIL: " + failure) }
            print("\(count - failures.count) of \(count) content-script integration checks passed.")
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    private func evaluate(_ js: String) async throws -> Any? {
        try await web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: world)
    }

    private func record(_ condition: Bool, _ name: String) {
        count += 1
        if !condition { failures.append(name) }
    }

    private func checks() async throws {
        // A hidden WebView has no selected tab. Supply a test tab's visibility
        // while leaving WebKit's actual field events and layout in place.
        _ = try await evaluate(Self.safariStub + "\n" + source)
        try await verify(Self.scenarios)
        try await submit("pending username lookup during sign in", prepare: """
            mount(login);
            reply(emptyVault);
            typeText(user(), profile);
            await pause(380);
            typeText(secret(), pass);
            """, verify: """
            const [first, second] = messages("request");
            check("the new request names only the acknowledged lookup on the same document",
                first.id === second?.acknowledgedID && first.documentID === second.documentID && first.id !== second.id);
            check("a submission can still reference the answered request while the second is pending",
                candidateMatches("login", profile, pass) && candidate.requestID === first.id);
            """)
        for (name, form, username, other) in [
            ("native email validation", "", "username", ""),
            ("email-only field", "novalidate", "email", ""),
            ("required checkbox", "novalidate", "username", "<input type=checkbox required>"),
            ("form marks username invalid", "novalidate", "username", "")
        ] {
            try await submit(name, prepare: """
                mount('<form method="post" \(form)><input id="person" type="email" autocomplete="\(username)" ' +
                    'aria-invalid="\(name == "form marks username invalid" ? "true" : "false")">' +
                    '<input type="password" id="secret">\(other)<button type="submit">Log in</button></form>');
                reply(emptyVault);
                typeText(user(), "fixture-user");
                typeText(secret(), pass);
                """, verify: """
                check("other validation rules still apply", !candidate);
                """)
        }
        for control in ["button", "[type=checkbox]"] {
            try await submit("login next to registration with focused " + control, prepare: """
                mount(storeLogin.replace('>Log in</button>', '><span>Log in</span></button><input type=checkbox>') + storeRegister);
                reply(emptyVault);
                typeText(user(), profile);
                typeText(secret(), pass + " ");
                document.querySelector("\(control)").focus();
                await pause(200);
                """, verify: """
                check("only the login and its literal password are proposed", candidateMatches("login", profile, pass+" "));
                check("no registration field modified", !newSecret().value && !document.getElementById("reg_email").value);
                check("submission still needs completion", !messages("finished").length && submits === 1);
                """)
        }
        try await submit("different form owns submitter", prepare: """
            mount(storeLogin.replace('<button', '<button form="other"') + storeRegister.replace('<form', '<form id="other"'));
            reply(emptyVault);
            typeText(user(), profile);
            typeText(secret(), pass);
            """, verify: """
            check("foreign submit never proposes the login", !candidate);
            """)
        try await submit("Zoom sibling Next", prepare: """
            mount(zoom);
            reply();
            user().select();
            typeText(user(), "chosen@example.invalid");
            document.querySelector("button").addEventListener("click", () => {
                document.querySelector("main").innerHTML = passwordOnly;
            });
            """, verify: """
            const steps = messages("step");
            check("Next carries only the edited identifier", steps.length === 1 &&
                steps[0].username === "chosen@example.invalid" && !("password" in steps[0]) &&
                !candidate && submits === 0);
            // The new password field triggers a debounced MutationObserver.
            // Wait for its request, without forcing a refresh of the page.
            for (let i = 0; i < 20 && current()?.kind !== "password"; ++i) await pause(40);
            check("replacement password step requests the chosen account", current()?.kind === "password" &&
                current().wantsPassword && current().username === "chosen@example.invalid");
            reply();
            check("mismatched default withheld from password step", !secret().value);
            deliver("refresh");
            reply({account: "chosen@example.invalid", password: "second-fake-password"});
            check("matching password fills without submission", secret().value === "second-fake-password" && !submits);
            """)
        try await submit("Figma alternate provider", prepare: """
            mount(figma);
            reply(emptyVault);
            typeText(user(), profile);
            typeText(secret(), pass);
            """, verify: """
            check("Continue with Google does not propose the typed password", onlyRequests() && submits === 0);
            """)
        try await submit("first login", prepare: "enterLogin(); await pause(650);", verify: """
            check("one candidate after clicking Sign In", candidateMatches("login", profile, pass));
            check("a trusted account edit accompanies the submitted pair", candidate?.usernameEdited === true);
            check("no immediate completion", !messages("finished").length);
            document.body.innerHTML = "<main>Welcome</main>";
            await pause(1250);
            const done = messages("finished");
            check("SPA completion is paired to the submitted login", done.length === 1 &&
                done[0].id === candidate?.id && done[0].kind === "login");
            """)
        try await submit("two-step with a repeated identifier", prepare: """
            mount(identifierOnly);
            reply(emptyVault);
            typeText(user(), profile);
            """, verify: """
            check("initial choice submitted", messages("step")[0]?.username === profile);
            mount(login);
            check("no invented second-page edit", !current()?.usernameEdited && !current()?.username);
            reply({account: profile, password: "", exists: false});
            check("first-time identifier repeated without a secret", user().value === profile && !secret().value);
            user().select();
            typeText(user(), "different@example.invalid");
            await pause(400);
            check("explicit correction recognized", current()?.usernameEdited === true &&
                current().username === "different@example.invalid");
            user().value = profile;
            deliver("refresh");
            check("a page rewrite cannot claim a trusted edit", !current()?.usernameEdited);
            """)
        try await submit("masked second factor", prepare: "enterLogin();", verify: """
            check("only the initial password proposed", candidateMatches("login", profile, pass));
            document.body.innerHTML = '<h1>Two-step verification</h1><form><input type="password" ' +
                'autocomplete="one-time-code" aria-label="Verification code"><button>Verify</button></form>';
            await pause(1200);
            check("password step recognized without filling the code", messages("finished").length === 1 &&
                messages("finished")[0].id === candidate?.id && !document.querySelector("input").value);
            typeText(document.querySelector("input"), "614992");
            await pause(100);
            check("no verification code in messages", !JSON.stringify(sent).includes("614992") &&
                messages("candidate").length === 1 && messages("request").length === 1);
            """)
        try await submit("alternate submitter", prepare: """
            mount(login.replace("<button>", "<button>Use a verification code</button><button>"));
            reply(emptyVault);
            typeText(user(), profile);
            typeText(secret(), pass);
            """, verify: """
            check("requesting a different method never proposes a password", current()?.kind === 'login' && onlyRequests());
            """)
        try await submit("replacement identifier form", prepare: "enterLogin();", verify: """
            document.body.innerHTML = identifierOnly;
            await pause(1200);
            check("replacement sign-in is not a successful login", !!candidate && !messages("finished").length);
            """)
        try await submit("failed sign-in", prepare: "enterLogin();", verify: """
            check("credentials proposed once", candidateMatches("login", profile, pass));
            await pause(1250);
            check("remaining password field prevents completion", secret().isConnected && !messages("finished").length);
            """)
        try await submit("pending sign-in", prepare: """
            enterLogin();
            document.forms[0].addEventListener("submit", () => { secret().disabled = true; });
            """, verify: """
            await pause(1250);
            check("disabled password field prevents completion", secret().disabled && !messages("finished").length);
            """)
        try await submit("username step", prepare: """
            mount(identifierOnly);
            reply(emptyVault);
            typeText(user(), profile);
            await pause(600);
            """, verify: """
            const steps = messages("step");
            check("Next sends only an identifier step", steps.length === 1 && steps[0].username === profile &&
                steps[0].kind === "username" && !("password" in steps[0]) && !("sso" in steps[0]) &&
                sent.every(m => ["request", "step"].includes(m.name)));
            mount(passwordOnly);
            check("same-tab lookup carries the identifier", current()?.username === profile && current().wantsPassword);
            reply({ account: "different@example.invalid" });
            check("mismatched second-step account rejected", !secret().value);
            deliver("refresh");
            reply();
            check("matching second-step account filled", secret().value === pass && onlyRequests());
            await pause(1250);
            check("password step prevents premature username-only completion", onlyRequests());
            """)
        try await submit("standalone username", prepare: """
            mount(identifierOnly.replace("Next", "Sign In"));
            reply(emptyVault);
            typeText(user(), profile);
            """, verify: """
            const step = messages("step")[0];
            check("ordinary username-only login waits for completion",
                step?.username === profile && !messages("finished").length);
            document.body.innerHTML = "<main>Welcome</main>";
            await pause(1250);
            const done = messages("finished");
            check("one username-only completion without a password", done.length === 1 &&
                done[0].kind === "username" && done[0].id === step?.id &&
                sent.every(m => !("password" in m) && m.name !== "candidate"));
            """)
        try await submit("saved username then password", prepare: """
            mount('<form method="post"><h1>Enter your password</h1>' +
                '<input name="username" type="hidden" value="' + profile + '">' +
                '<input type="password" autocomplete="current-password" id="secret">' +
                '<button type="submit">Continue</button>' +
                '<button type="submit" formnovalidate>Continue with a one-time code</button></form>');
            reply({account:profile, password:"", exists:false});
            typeText(secret(), pass);
            secret().dispatchEvent(new Event("input", {bubbles:true}));
            """, verify: """
            check("a password-only submission can upgrade the saved username", candidateMatches("password", profile, pass));
            check("a redirecting submission carries its verified lookup", !!current()?.id && candidate?.requestID === current().id);
            document.body.innerHTML = "<main>Welcome</main>";
            await pause(1200);
            check("the later password has its own completion", messages("finished").length === 1 &&
                messages("finished")[0].id === candidate?.id);
            """)
        try await submit("silent replacement", prepare: """
            enterLogin();
            secret().value = "replaced-by-page";
            """, verify: """
            check("a silent replacement cannot be saved", onlyRequests());
            """)
        try await submit("scripted username", prepare: """
            mount(identifierOnly);
            reply(emptyVault);
            user().value = profile;
            user().dispatchEvent(new Event("input", {bubbles: true}));
            """, verify: """
            check("a page-supplied identifier alone is never proposed", onlyRequests());
            """)
        try await submit("change password", prepare: """
            mount(change);
            reply({password: ""});
            typeText(secret(), "previous-fake-password");
            typeText(newSecret(), "new-fake-password");
            await pause(600);
            """, verify: """
            check("only the new password is proposed", candidateMatches("change", profile, "new-fake-password"));
            """)
        try await submit("existing autofill", prepare: "mount(login); reply();", verify: """
            check("no candidate when using autofill unchanged", onlyRequests());
            """)
        for (kind, outcome) in [("login", "finished"), ("password", "rejected")] {
            try await submit("saved account usage " + kind, prepare: """
                mount(\(kind == "login" ? "login" : "passwordOnly"));
                reply({multiple: true, exists: true});
                secret().focus();
                """, verify: """
                const events = messages("used"), event = events[0];
                check("trusted submit identifies only the original lookup", events.length === 1 &&
                    event.kind === "\(kind)" && event.origin === location.origin &&
                    !!event.id && event.id !== current().id && event.requestID === current().id &&
                    Object.keys(event).sort().join(",") === "id,kind,name,origin,requestID");
                check("no save proposal or premature completion", !candidate && !messages("step").length &&
                    !messages("finished").length && !messages("rejected").length);
                document.body.innerHTML = "\(outcome)" === "finished"
                    ? "<main>Welcome</main>" : "<p role='alert'>Sign in failed</p>";
                await pause(1200);
                const completion = sent.filter(m => ["finished", "rejected"].includes(m.name));
                check("completion matches the same usage event", completion.length === 1 &&
                    completion[0].name === "\(outcome)" && completion[0].kind === "\(kind)" &&
                    completion[0].id === event?.id && !messages("candidate").length);
                """, keyboard: kind == "password")
        }
        for field in ["user", "secret"] {
            try await submit("replaced autofill " + field, prepare: """
                mount(login);
                reply({multiple: true});
                \(field)().value = "changed-by-page";
                """, verify: """
                check("a page rewrite cannot count as account usage", onlyRequests());
                """)
        }
        try await submit("scripted edits", prepare: """
            mount(login);
            reply(emptyVault);
            user().value = profile;
            secret().value = pass;
            for (const input of [user(),secret()]) input.dispatchEvent(new Event("input", { bubbles: true }));
            """, verify: """
            check("untrusted input cannot produce a candidate on a real click", onlyRequests());
            """)
        try await submit("scripted replacement", prepare: """
            enterLogin();
            secret().value = "changed-by-page";
            secret().dispatchEvent(new Event("input", {bubbles: true}));
            """, verify: """
            check("a script cannot replace a typed password in the proposal", onlyRequests());
            """)
        try await submit("permission denied", prepare: "enterLogin({allowSave: false});", verify: """
            check("saving must be enabled", onlyRequests());
            """)
        try await submit("new form awaiting a response", prepare: """
            mount(login);
            reply(emptyVault);
            mount(login);
            typeText(user(), profile);
            typeText(secret(), pass);
            """, verify: """
            check("permission from a previous form is not reused", onlyRequests());
            """)
        try await submit("slow vault response", prepare: """
            mount(login);
            typeText(user(), profile);
            typeText(secret(), pass);
            await pause(750);
            reply(emptyVault);
            """, verify: """
            check("retry does not disturb entered credentials", candidateMatches("login", profile, pass));
            """)
        try await submit("Control-Return", prepare: "enterLogin();", verify: """
            check("trusted keyboard submission proposes one login", candidateMatches("login", profile, pass));
            """, keyboard: true)
        try await shadowSignIn()
    }

    // The component retains its email and button when revealing the password.
    // Let the extension discover each transition without a forced refresh.
    private func shadowSignIn() async throws {
        func clickAction() async throws {
            let position = try await evaluate("""
                const rect = component.button.getBoundingClientRect();
                return [rect.left + rect.width / 2, rect.top + rect.height / 2];
                """) as! [Double]
            click(at: NSPoint(x: position[0], y: position[1]))
        }
        _ = try await evaluate("""
            globalThis.visitComponent = () => {
                window.dispatchEvent(new Event("pagehide"));
                sent.length = 0;
                trustedClicks = 0;
                document.body.innerHTML = "<account-login></account-login>";
                const root = document.body.firstElementChild.attachShadow({mode: "open"});
                root.innerHTML = '<form method="post"><h1>Sign in</h1>' +
                    '<input type="email" autocomplete="username" required>' +
                    '<input type="password" autocomplete="current-password" hidden>' +
                    '<button type="submit"><span>Continue</span></button></form>';
                const [email, password] = root.querySelectorAll("input");
                const button = root.querySelector("button");
                root.querySelector("form").addEventListener("submit", event => {
                    event.preventDefault();
                    if (password.hidden) {
                        password.hidden = false;
                        button.firstElementChild.textContent = "Sign in";
                    } else if (email.value === profile && password.value === pass) {
                        root.innerHTML = "<main>Dashboard</main>";
                    } else {
                        root.innerHTML = '<p role="alert">Sign in failed</p>';
                    }
                });
                globalThis.component = {root, email, password, button};
            };
            visitComponent();
            await pause(250);
            reply(emptyVault);
            typeText(component.email, profile);
            """)
        try await clickAction()
        try await verify("""
            await pause(250);
            const step = messages("step")[0];
            const lookup = current();
            reply(emptyVault);
            typeText(component.password, pass);
            await pause(850);
            return {
                "Continue sends only the typed email": trustedClicks === 1 && messages("step").length === 1 &&
                    step?.username === profile && !("password" in step) && !messages("candidate").length,
                "revealed password requests the same account": lookup?.kind === "login" &&
                    lookup.wantsPassword && lookup.username === profile && component.email.value === profile,
                "email step stays pending": !messages("finished").length && !messages("rejected").length
            };
            """, prefix: "Shadow sign-in — ")
        try await clickAction()
        try await verify("""
            await pause(1200);
            const candidate = messages("candidate")[0];
            const done = messages("finished")[0];
            const completed = !!candidate && messages("finished").length === 1 &&
                done.id === candidate.id && done.kind === "login" && !messages("rejected").length;
            const results = {
                "Sign in proposes one verified pair": trustedClicks === 2 && messages("candidate").length === 1 &&
                    candidate.kind === "login" && candidate.username === profile && candidate.password === pass &&
                    candidate.requestID === current()?.id,
                "only the password submission completes": component.root.textContent === "Dashboard" && completed
            };
            // Simulate the native bridge remembering only a completed pair.
            globalThis.savedPair = completed ? {account: candidate.username, password: candidate.password} : emptyVault;
            visitComponent();
            await pause(250);
            reply({...savedPair, password: ""});
            results["fresh visit fills just the visible email"] = current()?.kind === "username" &&
                !current().wantsPassword && component.email.value === profile && !component.password.value &&
                component.password.hidden && !trustedClicks && onlyRequests();
            return results;
            """, prefix: "Shadow sign-in — ")
        try await clickAction()
        try await verify("""
            await pause(250);
            reply(savedPair);
            return {"Continue fills the password without field clicks or submission":
                trustedClicks === 1 && current()?.kind === "login" && current().username === profile &&
                current().wantsPassword && component.email.value === profile && component.password.value === pass &&
                component.button.isConnected && !messages("candidate").length && !messages("finished").length};
            """, prefix: "Shadow sign-in — ")
        _ = try await evaluate("""
            component.password.select();
            typeText(component.password, "fictional-wrong-password");
            """)
        try await clickAction()
        try await verify("""
            await pause(1150);
            const candidate = messages("candidate")[0];
            return {"error replacing the form rejects the candidate":
                !!candidate && messages("rejected")[0]?.id === candidate.id &&
                !messages("finished").length && !!component.root.querySelector("[role=alert]")};
            """, prefix: "Shadow sign-in — ")
    }

    private func verify(_ script: String, prefix: String = "") async throws {
        let results = try await evaluate(script) as! [String: Bool]
        for name in results.keys.sorted() { record(results[name] == true, prefix + name) }
    }

    private func submit(_ name: String, prepare: String, verify assertions: String, keyboard: Bool = false) async throws {
        let position = try await evaluate("""
            window.dispatchEvent(new Event("pagehide"));
            globalThis.saves = 0;
            \(prepare)
            globalThis.quietBeforeSubmission = onlyRequests() && !submits && document.body.innerHTML === markup;
            const rect = document.querySelector("button").getBoundingClientRect();
            return [rect.left + rect.width / 2, rect.top + rect.height / 2];
            """) as! [Double]
        if keyboard {
            controlReturn()
        } else {
            click(at: NSPoint(x: position[0], y: position[1]))
        }
        try await verify("""
            await pause(140);
            const results = {};
            const check = (label, ok) => { results[label] = !!ok; };
            const candidate = messages("candidate")[0];
            const candidateMatches = (kind, name, secret) => messages("candidate").length === 1 &&
                candidate.kind === kind && candidate.username === name && candidate.password === secret &&
                candidate.origin === location.origin && !!candidate.id;
            check("native event received", \(keyboard ? "trustedEnters" : "trustedClicks") === 1);
            check("no prompt or credentials before submission", quietBeforeSubmission);
            \(assertions)
            check("no automatic save", saves === 0);
            return results;
            """, prefix: name + " — ")
    }

    // Send events only to the offscreen WebView. No event enters the desktop
    // queue, Safari, or another application.
    private func controlReturn() {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.control],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: testWindow.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
            if type == .keyDown { web.keyDown(with: event) } else { web.keyUp(with: event) }
        }
    }

    private func click(at point: NSPoint) {
        let location = NSPoint(x: point.x, y: web.bounds.height - point.y)
        let time = ProcessInfo.processInfo.systemUptime
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: time,
                                       windowNumber: testWindow.windowNumber, context: nil,
                                       eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { web.mouseDown(with: e) } else { web.mouseUp(with: e) }
        }
    }

    private static let safariStub = #"""
    Object.defineProperty(document, "visibilityState", {
      configurable: true, get: () => globalThis.tabState || "visible"
    });
    globalThis.sent = [];
    globalThis.saves = 0;
    globalThis.arrivals = [];
    globalThis.submits = 0;
    globalThis.controls = [];
    globalThis.safari = {
        extension: { dispatchMessage(name, message) {
            if (name === "save") saves++;
            sent.push({ name, ...message });
        } },
        self: { addEventListener(name, handler) { if (name === "message") arrivals.push(handler); } }
    };
    globalThis.deliver = (name, message) => arrivals.forEach(fn =>
        fn({ name, message: { origin: location.origin, ...message } }));
    globalThis.current = () => sent.filter(message => message.name === "request").at(-1);
    globalThis.messages = name => sent.filter(message => message.name === name);
    globalThis.onlyRequests = () => sent.every(m => m.name === "request" && !("password" in m));
    globalThis.emptyVault = {account: "", password: "", exists: false};
    globalThis.user = () => document.querySelector("#person");
    globalThis.secret = () => document.querySelector("#secret");
    globalThis.newSecret = () => document.querySelector("#updated");
    globalThis.profile = "example@accounts.invalid";
    globalThis.pass = "dummy-only";
    globalThis.login = '<form method="post"><input id="person" autocomplete="username">' +
      '<input id="secret" type="password" autocomplete="current-password"><button>Sign in</button></form>';
    // Separate WooCommerce forms share a POST destination and the name "password".
    globalThis.storeLogin = '<form method="post"><input id="person" name="username" autocomplete="username">' +
      '<input id="secret" type="password" name="password" autocomplete="current-password">' +
      '<button name="login" type="submit">Log in</button></form>';
    globalThis.storeRegister = '<form method="post"><input type="email" id="reg_email" name="email" autocomplete="email">' +
      '<input type="password" id="updated" name="password" autocomplete="new-password">' +
      '<button name="register" type="submit">Register</button></form>';
    const social = '<button type="button">Continue with Google</button>';
    globalThis.figma = '<form method="post"><h1>Log in or create account</h1>' + social +
      '<input type="email" id="person" autocomplete="username">' +
      '<input id="secret" type="password" autocomplete="current-password"><button type="submit">Log in</button></form>';
    globalThis.zoom = '<main><div><form method="post"><input id="person" name="email" type="text" autocomplete="off">' +
      '<input id="secret" name="password" type="password" autocomplete="off" style="display:none"></form>' +
      '<button type="button"><span>Next</span></button>' + social + '</div></main>';
    globalThis.identifierOnly = '<form><input id="person" autocomplete="username"><button>Next</button></form>';
    globalThis.passwordOnly = '<form method="post"><input type="password" id="secret" autocomplete="current-password"><button>Sign in</button></form>';
    globalThis.change = '<form method="post"><input id="secret" type="password" autocomplete="current-password">' +
      '<input id="updated" type="password" autocomplete="new-password"><button>Change password</button></form>';
    globalThis.mount = html => {
        sent.length = 0;
        controls.length = 0;
        submits = 0;
        globalThis.trustedClicks = 0;
        globalThis.trustedEnters = 0;
        document.body.innerHTML = html;
        globalThis.markup = document.body.innerHTML;
        deliver("refresh");
    };
    globalThis.reply = (message = {}) => deliver("result", {
        id: current()?.id, account: profile, password: pass, exists: true, allowSave: true, ...message
    });
    globalThis.typeText = (input, content) => {
       input.focus();
       document.execCommand("insertText", false, content);
    };
    globalThis.enterLogin = (options = {}) => {
        mount(login);
        reply({...emptyVault, ...options});
        typeText(user(), profile);
        typeText(secret(), pass);
    };
    globalThis.pause = duration => new Promise(resolve => setTimeout(resolve, duration));
    document.addEventListener("click", e => { if (e.isTrusted) trustedClicks++; }, true);
    document.addEventListener("keydown", e => {
        if (e.isTrusted && e.key === "Enter" && e.ctrlKey) trustedEnters++;
    }, true);
    document.addEventListener("submit", event => { submits++; event.preventDefault(); }, true);
    document.addEventListener("input", e => controls.push([e.target.id, e.isTrusted]), true);
    """#

    private static let scenarios = #"""
    const results = {};
    const check = (label, ok) => { results[label] = !!ok; };
    // Public sign-in layouts recreated with local markup and synthetic replies.
    const nextWithHelp = '<button type="button">Forgot email?</button><button type="button">Next</button>' +
        '<button type="button">Create account</button>';
    const providers = '<button type="button">Sign in with Google</button>';
    for (const [service, actions] of [
        ["Doxy", "<button>Continue</button>" + providers],
        ["Elementor", "<button>Continue</button>" + providers +
            '<button type="button">Sign in with passkey</button><a href="/register" role="button">Create an Account</a>'],
        ["Google Cloud", nextWithHelp], ["Google Business", nextWithHelp]
    ]) {
        mount('<form method="post"><h1>Sign in</h1><p>' + service + '</p>' +
            '<input type="email" id="person" autocomplete="username" aria-label="Email or phone">' + actions + '</form>');
        reply({password: ""});
        check(service + " first step fills only the identifier", current()?.kind === "username" &&
            !current().wantsPassword && user().value === profile && !submits && onlyRequests());
        mount(passwordOnly);
        check(service + " second step requests the corresponding password",
            current()?.kind === "password" && current().username === profile);
        reply();
        check(service + " password fills without submission", secret().value === pass && onlyRequests() && !submits);
    }
    for (const [name, markup] of [
        ["iStock", '<form method="post"><label>Email or Member name<input id="person"></label>' +
            '<label>Password<input type="password" id="secret"></label><a href="#">Show password</a>' +
            '<a href="/reset">Forgot your password?</a><button>Sign in</button><a href="/join">Create an account</a></form>'],
        ["Shutterstock", '<div role="dialog"><form method="post"><h1>Login or Signup</h1>' +
            '<input id="person" autocomplete="username" aria-label="Email or username">' +
            '<input type="password" id="secret" autocomplete="current-password"><button type="button">Show password</button>' +
            '<a href="/reset">Forgot password?</a><button>Log in</button><button type="button">Log in with SSO</button>' +
            providers + '<a role="button" href="/register">Create an account</a></form></div>']
    ]) {
        mount(markup);
        reply();
        check(name + " visible login receives both fields", current()?.kind === "login" &&
            user().value === profile && secret().value === pass && !submits && onlyRequests());
    }
    mount(figma);
    reply();
    check("Figma combined heading fills the explicit login", current()?.kind === "login" &&
        current().wantsPassword && user().value === profile && secret().value === pass && onlyRequests() && !submits);
    for (const [name, markup] of [
        ["registration", figma.replace(">Log in</button>", ">Create account</button>")],
        ["new password", figma.replace("current-password", "new-password")],
        ["competing submits", figma.replace("</form>", '<button type="submit">Register</button></form>')]
    ]) {
        mount(markup);
        reply();
        check("combined heading resists " + name, !current()?.wantsPassword && !user().value && !secret().value);
    }
    mount(zoom);
    reply();
    check("Zoom fills only the visible email field", current()?.kind === "username" &&
        !current().wantsPassword && user().value === profile && !secret().value &&
        controls.length === 1 && controls[0][0] === "person" && onlyRequests() && !submits);
    mount(zoom);
    document.forms[0].action = "https://other.invalid/";
    reply();
    check("Zoom sibling action revalidates destination before fill", !user().value && !secret().value);
    mount(zoom);
    document.querySelector("button").replaceWith(document.createElement("hr"));
    reply();
    check("removed Next cannot authorize a late fill", !user().value && !secret().value);

    mount(login);
    check("one request for visible account form", sent.length === 1 && current().kind === "login" &&
      current().wantsPassword && !current().manual && current().origin === location.origin);
    reply();
    check("unattended fill and form events", user().value === profile && secret().value === pass &&
      controls.map(c => c[0]).join(",") === "person,secret");
    check("nothing submitted or saved automatically", submits === 0 && sent.every(e => e.name === "request"));
    const secondUser = "another@example.invalid";
    user().select();
    typeText(user(), secondUser);
    check("changing the account removes the old autofilled password", user().value === secondUser && !secret().value);
    await pause(360);
    check("an edited account requests its own exact match", current()?.username === secondUser);
    reply({account:secondUser, password:"another-fake"});
    check("fills only the newly selected account", secret().value === "another-fake" && user().value === secondUser);
    secret().select();
    typeText(secret(), "typed-secret");
    user().select();
    typeText(user(), profile);
    check("an account edit does not erase a personally typed password", secret().value === "typed-secret");
    const choose = () => {
        const choiceID = crypto.randomUUID();
        deliver("choose", {choiceID});
        return current()?.manual && current().choiceID === choiceID;
    };
    mount(login);
    reply();
    check("chooser requests a replacement pair without clearing the current login",
        choose() && current().wantsPassword && user().value === profile && secret().value === pass);
    reply({manual: true, account: secondUser, password: "another-fake"});
    check("explicit choice fills the matching pair", user().value === secondUser && secret().value === "another-fake");

    // A sign-in page can re-render an autofilled identifier, retaining its value
    // but replacing the DOM node before the user opens the Safari account menu.
    const googleIdentifier = '<form method="post"><h1>Sign in</h1>' +
        '<input type="email" id="person" autocomplete="username" aria-label="Email or phone">' +
        nextWithHelp + '</form>';
    for (const [name, form] of [["Google identifier", googleIdentifier], ["combined login", login]]) {
        const combined = form === login;
        mount(form);
        reply({multiple: true, password: combined ? pass : ""});
        check(name + " starts with the last used login", user().value === profile &&
            (!combined || secret().value === pass));
        const replacement = user().cloneNode();
        replacement.value = user().value;
        user().replaceWith(replacement);
        deliver("refresh");
        reply({multiple: true, password: combined ? pass : ""});
        for (const [action, account, password] of [
            ["switch", secondUser, "another-fake"],
            ["switch back", profile, pass],
            ["switch again", secondUser, "another-fake"]
        ]) {
            const previous = current().id;
            check(name + " " + action + " requests the selected account", choose() &&
                current().id !== previous && current().wantsPassword === combined);
            reply({manual: true, multiple: true, account, password: combined ? password : ""});
            check(name + " " + action + " replaces the visible login", user().value === account &&
                (!combined || secret().value === password));
        }
        const fills = messages("choiceFilled");
        const choices = messages("request").filter(m => m.manual);
        check(name + " reports each switch immediately, without credentials", fills.length === 3 &&
            fills.every((m,i) => m.id === choices[i].id && m.documentID === choices[i].documentID &&
                Object.keys(m).sort().join() === "documentID,id,name,origin"));
        check(name + " choosing an account never submits or saves",
            sent.every(m => ["request","choiceFilled"].includes(m.name)) && !submits);
        if (!combined) {
            mount(passwordOnly);
            check("the password step follows the chosen identifier", current()?.username === secondUser &&
                current().wantsPassword);
            reply({account: secondUser, password: "another-fake", multiple: true});
            check("the chosen identifier gets its own password", secret().value === "another-fake");
        }
    }

    // Controlled inputs may synchronously restore their previous value if an
    // extension clears the identifier before writing its replacement.
    mount(googleIdentifier);
    reply({multiple: true, password: ""});
    const observedNames = [];
    for (const event of ["input", "change"]) {
        user().addEventListener(event, e => {
            observedNames.push(e.target.value);
            if (!e.target.value) e.target.value = profile;
        });
    }
    check("identifier stays intact pending the picker reply", choose() &&
        user().value === profile && !current().wantsPassword && !observedNames.length);
    reply({manual: true, multiple: true, account: secondUser, password: ""});
    check("controlled identifier switches without a blank event", user().value === secondUser &&
        observedNames.length > 0 && observedNames.every(name => name === secondUser));

    // Safari reproduction: re-enter the current email before choosing the other
    // row. Automatic lookups respect the edit, an explicit selection replaces it.
    mount(googleIdentifier);
    reply({multiple: true, password: ""});
    user().select();
    typeText(user(), profile);
    deliver("refresh");
    reply({multiple: true, account: secondUser, password: ""});
    check("an automatic lookup cannot overwrite the re-entered identifier", user().value === profile);
    check("a re-entered identifier can be switched explicitly", choose());
    reply({manual: true, multiple: true, account: secondUser, password: ""});
    check("the other account replaces the re-entered identifier", user().value === secondUser);

    mount(login);
    reply({multiple: true});
    choose();
    reply({manual: true, multiple: true, account: secondUser, password: "", exists: false});
    check("an identifier-only selection cannot retain the other account's password",
        user().value === secondUser && !secret().value && messages("choiceFilled").length === 1);
    typeText(secret(), "personally-typed");
    const beforeSwitch = current();
    choose();
    check("the picker cannot mix another account with a manually entered password",
        user().value === secondUser && secret().value === "personally-typed" && current() === beforeSwitch);

    mount('<form method="post"><input readonly type="email" id="person" value="' + profile +
        '"><input type="password" id="secret" autocomplete="current-password"><button>Sign in</button></form>');
    reply({multiple: true});
    choose();
    reply({manual: true, multiple: true, account: secondUser, password: "another-fake"});
    check("a picker reply cannot switch a fixed identity or its password",
        user().value === profile && secret().value === pass && onlyRequests());

    mount(login);
    reply({multiple: true});
    choose();
    secret().addEventListener("input", () => { secret().value = ""; });
    reply({manual: true, account: secondUser, password: "another-fake"});
    check("a rejected password fill never moves Last Used", !secret().value && onlyRequests());

    mount(googleIdentifier);
    reply({multiple: true, password: ""});
    check("the first manual lookup has its own choice ID", choose());
    const olderChoice = current();
    check("a second choice supersedes the first", choose() && current().id !== olderChoice.id);
    reply({manual: true, id: olderChoice.id, account: secondUser, password: ""});
    check("an out-of-order picker reply cannot replace the identifier", user().value === profile && onlyRequests());
    reply({manual: true, account: "latest@example.invalid", password: ""});
    check("the newest picker reply still applies", user().value === "latest@example.invalid" &&
        messages("choiceFilled").length === 1 && messages("choiceFilled")[0].id === current().id);

    mount(login);
    reply({multiple: true});
    check("a pending picker lookup is bound to the current form", choose());
    const interrupted = current().id;
    user().select();
    typeText(user(), "typed@example.invalid");
    reply({manual: true, id: interrupted, account: secondUser, password: "another-fake"});
    check("a trusted edit supersedes the picker reply", user().value === "typed@example.invalid" &&
        !secret().value && onlyRequests() && !submits);

    mount(identifierOnly);
    check("SSO identifier-only request", current().kind === "username" && !current().wantsPassword);
    reply({ password: "" });
    check("identifier filled", user().value === profile);
    mount(passwordOnly);
    reply();
    check("password-only step", current().kind === "password" && secret().value === pass);
    const secondStep = account => '<form method="post">' + account +
      '<input type="password" id="secret" autocomplete="current-password"><button>Sign in</button></form>';
    mount(secondStep('<input readonly type="email" id="person" value="different@example.invalid">'));
    reply();
    check("respect a read-only different account", user().value === "different@example.invalid" && !secret().value);
    mount(secondStep('<input autocomplete="username" type="hidden" id="person" value="different@example.invalid">'));
    reply();
    check("respect a hidden different account", user().value === "different@example.invalid" && !secret().value);
    mount(secondStep('<input autocomplete="username" type="hidden" id="person" value="' + profile + '">'));
    reply();
    check("fill for a matching fixed identity", user().value === profile && secret().value === pass);
    mount(secondStep('<input readonly autocomplete="username" id="person" value="' + profile + '">'));
    user().value = "changed@example.invalid";
    reply();
    check("recheck changed fixed account before filling", !secret().value);
    mount(secondStep('<input disabled type="email" value="first@example.invalid"><input type="hidden" name="username" value="second@example.invalid">'));
    check("multiple fixed account hints are ambiguous", sent.length === 0 && !secret().value);
    mount(secondStep('<input readonly type="email" value="' + profile + '"><input type="hidden" name="username" value="' + profile + '">'));
    reply();
    check("matching fixed hints allow filling", secret().value === pass);
    mount(secondStep('<input readonly type="email" value="' + profile + '"><input type="hidden" name="username" value="' + profile + '">'));
    document.querySelector("input[type=hidden]").value = secondUser;
    reply();
    check("a late conflicting hint blocks insertion", !secret().value);
    mount(secondStep('<input type="hidden" name="csrf" value="example">'));
    reply();
    check("unrelated metadata does not block password-only steps", secret().value === pass);
    mount(login);
    user().value = "chosen@example.invalid";
    reply();
    check("preserve previously typed username", user().value === "chosen@example.invalid" && !secret().value);
    mount(login);
    secret().value = "already-typed";
    reply();
    check("preserve previously typed password", secret().value === "already-typed");
    mount(login);
    const first = current().id;
    mount(login);
    reply({ id: first });
    check("ignore old response after replacement", !user().value && !secret().value);
    reply({ origin: "https://different.invalid" });
    check("ignore response from a different origin", !user().value && !secret().value);
    reply();
    check("current response still fills", user().value === profile && secret().value === pass);
    mount(login);
    reply({ account: "", password: "", multiple: true });
    check("no implicit choice for multiple accounts", !user().value && !secret().value);
    mount(login);
    reply({ paused: true });
    check("honor disabled site", !user().value && !secret().value);
    mount(login);
    document.forms[0].action = "https://different.invalid/";
    reply();
    check("revalidate changed submission target", !user().value && !secret().value);
    mount(login);
    user().addEventListener("input", () => document.forms[0].action = "https://other.invalid/", {once: true});
    reply();
    check("revalidate between username and password", user().value === profile && !secret().value);
    const endpoint = "https://payment-provider.invalid/ui/login.aspx";
    const remoteForm = '<form method="post" action="' + endpoint + '">' +
      '<input id="person" name="username"><input id="secret" type="password"><button>Log in</button></form>';
    const approved = {destination:endpoint,source:location.href};
    mount(remoteForm);
    check("request names the precise external form", current()?.destination === endpoint && current()?.source === location.href);
    reply();
    check("unapproved POST rejected even with an ordinary login response", !user().value && !secret().value);
    mount(remoteForm);
    reply({...approved,source:location.href+"/another"});
    check("other page cannot reuse a grant", !user().value && !secret().value);
    mount(remoteForm);
    reply(approved);
    check("approved external POST keeps the page in control of submission", user().value === profile && secret().value === pass && !submits);
    for (const [title, edit] of [
        ["changed action", f=>f.action=endpoint + "/other"],
        ["changed method", f=>f.method="get"],
        ["alternative destination", f=>f.querySelector("button").formAction=endpoint+"/other"]
    ]) {
        mount(remoteForm); edit(document.forms[0]); reply(approved);
        check("approval invalid after " + title, !user().value && !secret().value);
    }
    mount(login);
    tabState = "hidden";
    document.dispatchEvent(new Event("visibilitychange"));
    reply();
    check("no fill after leaving the tab", !user().value && !secret().value);
    tabState = "visible";
    document.dispatchEvent(new Event("visibilitychange"));
    check("new request on tab return", sent.length === 2 && current().id !== sent[0].id);
    mount(change);
    check("change request excludes stored password", current().kind === "change" && !current().wantsPassword);
    reply();
    check("new password stays empty", !newSecret().value && !secret().value);
    mount('<form method="post"><input type="password" id="updated" autocomplete="new-password"><button>Register</button></form>');
    reply();
    check("no stored password on account creation", current().kind === "signup" && !newSecret().value);
    mount('<form><input type="password" autocomplete="one-time-code"></form>');
    check("OTP excluded", sent.length === 0);
    mount(login + login);
    check("multiple forms require focus", !current());
    for (const [order, html] of [["first", storeLogin + storeRegister], ["last", storeRegister + storeLogin]]) {
        mount(html);
        check("one login lookup beside registration, login " + order,
            sent.length === 1 && current()?.kind === "login" && current().wantsPassword);
        reply();
        check("fill only the login beside registration, login " + order,
            user().value === profile && secret().value === pass && !newSecret().value &&
            !document.getElementById("reg_email").value && controls.map(c => c[0]).join(",") === "person,secret" &&
            onlyRequests() && !submits);
    }
    mount(storeLogin + storeRegister);
    document.getElementById("reg_email").focus();
    reply();
    check("registration focus invalidates an outstanding login", !user().value && !secret().value && !newSecret().value);
    await pause(180);
    check("registration keeps its own save flow", current()?.kind === "signup" && !current().wantsPassword);
    reply();
    check("focused registration never receives the login", !user().value && !secret().value &&
        !document.getElementById("reg_email").value && !newSecret().value);
    user().focus();
    await pause(180);
    reply();
    check("returning to the login fills only that form", user().value === profile && secret().value === pass &&
        !newSecret().value && !document.getElementById("reg_email").value);
    mount(storeLogin + storeRegister);
    document.body.insertAdjacentHTML("beforeend", login);
    reply();
    check("a second login appearing during lookup cancels the fill", !user().value && !secret().value && !controls.length);
    for (const [name, html] of [["two logins", storeLogin + login], ["change password", login + change],
        ["separate password step", login + passwordOnly], ["separate username step", login + identifierOnly],
        ["different destination", storeLogin.replace("<form", '<form action="https://other.invalid/auth"')]]) {
        mount(html + storeRegister);
        check("registration does not resolve " + name, !current());
    }
    mount('<iframe srcdoc="<form><input type=password autocomplete=current-password></form>"></iframe>');
    check("top document ignores nested form", !current());
    mount("<main></main>");
    document.querySelector("main").innerHTML = login;
    await pause(230);
    check("delayed login form", current()?.kind === "login" && sent.length === 1);
    reply();
    check("delayed login fills automatically", user().value === profile && secret().value === pass);
    mount(login);
    check("explicit account chooser issues a manual request", choose());
    reply({manual: true});
    await pause(450);
    check("injected input events do not save", messages("choiceFilled").length === 1 &&
        sent.every(m => ["request","choiceFilled"].includes(m.name)) && submits === 0);

    mount(login);
    const originalLookup = current().id;
    typeText(user(), secondUser);
    await pause(390);
    reply({id: originalLookup});
    check("ignore late reply for a previous username", current().id !== originalLookup &&
        user().value === secondUser && !secret().value);
    reply();
    check("ignore mismatched account for the current request", user().value === secondUser && !secret().value);
    deliver("refresh");
    reply({ account: secondUser, password: "second-fake-password" });
    check("exact match can still fill", secret().value === "second-fake-password");

    mount(login);
    reply();
    user().value = secondUser;
    user().dispatchEvent(new Event("input", {bubbles: true}));
    await pause(390);
    check("page-driven account switch removes the previous autofill", user().value === secondUser && !secret().value);

    mount(login);
    reply();
    secret().value = "";
    await pause(360);
    check("script-cleared password requests a refill", current()?.wantsPassword &&
        current().username === profile && sent.length === 2);
    reply();
    check("script-cleared password recovered", secret().value === pass && onlyRequests());
    secret().focus();
    secret().select();
    document.execCommand("delete", false);
    await pause(560);
    check("trusted deletion stays empty", controls.at(-1)?.[1] && !secret().value && sent.length === 2);

    mount(login);
    reply();
    secret().value = "";
    await pause(3650);
    const attempts = sent.length;
    await pause(980);
    check("password recovery retries stop", onlyRequests() && attempts > 1 && attempts <= 5 &&
        sent.length === attempts);

    for (const [name, markup] of [
        ["new sign-in form", login], ["identifier", identifierOnly], ["another step", passwordOnly],
        ["error alert", '<div role="alert">Incorrect password</div>'],
        ["busy page", '<main aria-busy="true">Loading</main>']
    ]) {
        mount(markup);
        deliver("checkCompletion", {id: "landing", kind: "login", submittedDocument:crypto.randomUUID()});
        await pause(560);
        check("landing page cannot confirm " + name, !messages("finished").length);
    }
    mount('<div role="alert">Sign in failed</div>');
    deliver("checkCompletion", {id:"short-error", kind:"login", submittedDocument:crypto.randomUUID()});
    document.body.innerHTML = "<main></main>";
    await pause(580);
    check("a transient error still discards the proposal", messages("rejected").length === 1 &&
        !messages("finished").length);
    mount('<form><input type=password autocomplete="one-time-code"></form>');
    deliver("checkCompletion", {id:"second-factor", kind:"login", submittedDocument:crypto.randomUUID()});
    await pause(580);
    check("masked code on a new page is separate from password entry", messages("finished").length === 1 &&
        !current() && !document.querySelector("input").value);
    mount("<main>Welcome</main>");
    deliver("checkCompletion", {id: "delayed", kind: "login", submittedDocument:crypto.randomUUID()});
    document.body.innerHTML = login;
    await pause(580);
    check("late login form prevents completion", !messages("finished").length && messages("rejected").length===1);
    check("a fresh login form is distinct from an authentication error",
        messages("rejected")[0]?.returnedForm === true);
    mount("<main>Welcome</main>");
    deliver("checkCompletion", {id: "other", kind: "login", origin: "https://other.invalid", submittedDocument:crypto.randomUUID()});
    deliver("checkCompletion", {id: "hidden", kind: "login", submittedDocument:crypto.randomUUID()});
    globalThis.tabState = "hidden";
    await pause(600);
    check("other origin and background tab do not finish", onlyRequests());
    globalThis.tabState = "visible";
    mount(login);
    const here = current()?.documentID;
    check("lookup identifies this document", typeof here === "string" && here.length > 0);
    mount("<main>Welcome</main>");
    deliver("checkCompletion", {id: "original", kind: "login", submittedDocument:here});
    await pause(600);
    check("navigation poll cannot complete the original document", !messages("finished").length);
    deliver("checkCompletion", {id: "landing", kind: "login", submittedDocument:crypto.randomUUID()});
    await pause(600);
    const completed = messages("finished");
    check("clear landing returns only its status", completed.length === 1 &&
        completed[0].id === "landing" && completed[0].kind === "login" &&
        Object.keys(completed[0]).sort().join() === "id,kind,name,origin");
    mount('<main><div role="alert">   </div><a href="/logout">Log out</a></main>');
    deliver("checkCompletion", {id:"new-page", kind:"login", submittedDocument:crypto.randomUUID()});
    await pause(600);
    check("empty alert placeholder on a successful return", messages("finished").length === 1);
    mount(storeLogin + storeRegister + '<p role="alert">Login failed</p>');
    deliver("checkCompletion", {id:"rejected", kind:"login", submittedDocument:crypto.randomUUID()});
    await pause(600);
    check("failed login discards the matching proposal", !messages("finished").length &&
        messages("rejected").length === 1 && messages("rejected")[0].id === "rejected" &&
        !messages("rejected")[0].returnedForm);

    for (const method of ["events", "click", "requestSubmit"]) {
        enterLogin();
        const form = document.forms[0];
        const button = form.querySelector("button");
        if (method === "events") {
            secret().dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", bubbles: true}));
            form.dispatchEvent(new SubmitEvent("submit", {submitter: button, bubbles: true, cancelable: true}));
        } else if (method === "click") button.click();
        else form.requestSubmit(button);
        check("scripted " + method + " does not submit credentials", !trustedClicks && onlyRequests());
    }
    mount(login);
    reply({multiple: true});
    secret().dispatchEvent(new KeyboardEvent("keydown", {key: "Enter", bubbles: true}));
    document.querySelector("button").click();
    check("scripted submissions cannot select a last-used account", !trustedClicks && onlyRequests());
    return results;
    """#
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let checks = ContentTests()
    checks.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 85) {
        print("WebKit integration tests timed out.")
        exit(1)
    }
    RunLoop.main.run()
}
