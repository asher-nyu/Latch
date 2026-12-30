// swift Tests/StandaloneTests.swift
// In-memory, nonpersistent sites. No iframe load, credentials or real Safari session.
import AppKit
import WebKit

@MainActor
final class StandaloneTests: NSObject, WKNavigationDelegate {
    private enum Scenario: String, CaseIterable {
        case visible, delayedDialog, scriptedClick, wrongHost, hidden, wrongParent
        case header, localizedHeader, scriptedHeader, otherHeaderHost, unrelatedHeader
    }

    private let web: WKWebView
    private let window: NSWindow
    private let world = WKContentWorld.world(name: "LatchStandalone")
    private var pending: URL?
    private var loaded = false

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let size = NSSize(width: 1000, height: 740)
        web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -15000, y: -15000), size: size),
                          styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isExcludedFromWindowsMenu = true
        window.contentView = web
        web.navigationDelegate = self
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // Only the initial loadHTMLString for each fixture may navigate.
        guard let pending, action.request.url == pending, action.targetFrame?.isMainFrame == true,
              action.navigationType == .other else { return .cancel }
        self.pending = nil
        return .allow
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }

    private func load(_ html: String, at entry: URL, scripts: String) async throws {
        loaded = false
        pending = entry
        web.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy"
                content="default-src 'none'; frame-src 'none'; form-action 'none'; style-src 'unsafe-inline'">
            \(html)
            """, baseURL: entry)
        for _ in 0..<60 where !loaded { try await Task.sleep(for: .milliseconds(20)) }
        guard loaded, web.url == entry else { print("Fixture did not load"); exit(1) }
        _ = try await web.callAsyncJavaScript("""
            Object.defineProperty(document, "visibilityState", {get: () => "visible"});
            globalThis.sent = [];
            globalThis.safari = {
                extension: { dispatchMessage(name, payload) { sent.push({name, payload}); } },
                self: { addEventListener(name, handler) { if (name === "message") globalThis.receive = handler; } }
            };
            """ + "\n" + scripts, arguments: [:], in: nil, contentWorld: world)
    }

    private func testAccountReturns(scripts: String) async throws -> Int {
        let account = "https://www.shutterstock.com/account"
        let heading = "<h1>My Account</h1>"
        let profile = "<a href='https://accounts.shutterstock.com/profile'>Profile</a>"
        let signedIn = heading + profile
        let rootPage = "https://www.shutterstock.com/"
        let userMenu = """
            <button type="button" data-automation="SiteHeader_ProfileButton" aria-label="User profile">
                <div><span data-automation="user_Avatar"><svg aria-hidden="true" width="20" height="20"
                    data-automation="icon-person"></svg></span></div>
            </button>
            """
        let localProfile = "<a href='/account/profile'>Profile</a>"
        let navigation = "<header data-automation='top-nav'>" + userMenu + "</header>"
        let announcement = "<p id='__next-route-announcer__' role='alert' style='position:absolute;clip:rect(0,0,0,0);width:1px;height:1px;overflow:hidden'>Profile</p>"
        let login = "<header data-automation='top-nav'><button type='button' role='link' data-automation='loginButton'>Connexion</button></header>"
        let fixtures = [
            ("navigation announcement", account + "/profile", signedIn + announcement, true),
            ("announcement alone", account + "/profile", announcement, false),
            ("announcement beside error", account, signedIn + announcement + "<p role='alert'>Incorrect password</p>", false),
            ("clipped error", account, signedIn + announcement.replacingOccurrences(of: ">Profile<", with: ">Login failed<"), false),
            ("signed in home", rootPage, navigation, true),
            ("signed in late header", rootPage, "<main>Loading</main>", true),
            ("signed in bare host", "https://shutterstock.com/", navigation, true),
            ("profile link without avatar", rootPage, "<header data-automation='top-nav'><button aria-label='User profile'></button>\(localProfile)</header>", false),
            ("missing avatar", rootPage, navigation.replacingOccurrences(of: "user_Avatar", with: "placeholder"), false),
            ("hidden avatar", rootPage, navigation.replacingOccurrences(of: "<span ", with: "<span hidden "), false),
            ("inactive button", rootPage, navigation.replacingOccurrences(of: "<button ", with: "<button disabled "), false),
            ("unrelated button", rootPage, navigation.replacingOccurrences(of: "SiteHeader_ProfileButton", with: "other"), false),
            ("hidden signed-in header", rootPage, "<div hidden>\(navigation)</div>", false),
            ("wrong home host", "https://shutterstock.com.example.invalid/", navigation, false),
            ("guest home link", rootPage, "<header data-automation='top-nav'>\(localProfile)</header>", false),
            ("unrelated profile", rootPage, userMenu + localProfile, false),
            ("login with header", rootPage, login + navigation, false),
            ("profile link", account, signedIn, true),
            ("account button", "https://shutterstock.com/account/profile", heading + "<button>My Account</button>", true),
            ("local profile", account + "/profile/", heading + "<h2>Profile</h2><a href='/account/profile'>Profile</a>", true),
            ("public home", "https://www.shutterstock.com/", "<h1>Welcome</h1>", false),
            ("empty account", account, "<main>Welcome</main>", false),
            ("hidden heading", account, "<div hidden>\(heading)</div>" + profile, false),
            ("hidden profile", account, heading + "<div style='visibility:hidden'>\(profile)</div>", false),
            ("wrong host", "https://www.shutterstock.com.example.invalid/account", signedIn, false),
            ("wrong path", "https://www.shutterstock.com/accounting", signedIn, false),
            ("other account page", account + "/settings", signedIn, false),
            ("login button", account, login + signedIn, false),
            ("login frame", account, signedIn + "<iframe src='https://accounts.shutterstock.com/login'></iframe>", false),
            ("relative login frame", account, signedIn + "<iframe src='//accounts.shutterstock.com/login'></iframe>", false),
            ("verification", account, signedIn + "<input autocomplete='one-time-code'>", false),
            ("profile headings only", account + "/profile", heading + "<h2>Profile</h2>", true),
            ("password field", account, signedIn + "<input type='password'>", false),
            ("error", account, signedIn + "<div role='alert'>Sign in failed</div>", false),
            ("transient account", account, "<main data-toggle>\(signedIn)</main>", false),
            ("late account", account, "<main data-toggle hidden>\(signedIn)</main>", false)
        ]
        var failed = 0
        for (name, url, html, expected) in fixtures {
            try await load(html, at: URL(string: url)!, scripts: scripts)
            let passed = try await web.callAsyncJavaScript("""
                if (lateHeader) {
                    // The public shell must not confirm a login. Mount the
                    // signed-in navigation only after the initial scan.
                    await new Promise(resolve => setTimeout(resolve, 620));
                    if (sent.length) return false;
                    document.body.insertAdjacentHTML("afterbegin", lateHeader);
                    for (let count = 0; count < 20 && !sent.length; count++) {
                        await new Promise(resolve => setTimeout(resolve, 50));
                    }
                }
                if (eligible) {
                    const ready = sent.shift();
                    if (ready?.name !== "accountReady" || !ready.payload.id ||
                        ready.payload.origin !== location.origin ||
                        Object.keys(ready.payload).sort().join(",") !== "id,origin") return false;
                } else if (sent.some(event => event.name === "accountReady")) return false;
                const id = crypto.randomUUID();
                receive({name: "checkCompletion", message: {
                    origin: location.origin, id, kind: "login", submittedDocument: crypto.randomUUID(), accountReturn: true
                }});
                // Account markers must be visible at both landing checks.
                setTimeout(() => document.querySelector("[data-toggle]")?.toggleAttribute("hidden"), 200);
                await new Promise(resolve => setTimeout(resolve, 650));
                if (!expected) return !sent.some(m => m.name === "finished");
                if (sent.length !== 1 || sent[0].name !== "finished") return false;
                const reply = sent[0].payload;
                return Object.keys(reply).sort().join(",") === "accountReturn,id,kind,origin" &&
                    reply.id === id && reply.kind === "login" && reply.origin === location.origin && reply.accountReturn === true;
                """, arguments: ["expected": expected, "lateHeader": name == "signed in late header" ? navigation : "",
                    "eligible": name.hasPrefix("signed in ") || [account, account + "/profile", account + "/profile/",
                     "https://shutterstock.com/account/profile"].contains(url)], in: nil, contentWorld: world)
            if passed as? Bool != true { print("FAIL: account return, " + name); failed += 1 }
        }
        print("\(fixtures.count - failed) of \(fixtures.count) account return checks passed.")
        return failed
    }

    func run() async throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Extension/Resources")
        let scripts = try ["forms.js", "content.js"].map {
            try String(contentsOf: resources.appending(path: $0), encoding: .utf8)
        }.joined(separator: "\n")
        var failed = 0
        for scenario in Scenario.allCases {
            let wrongParent = scenario == .wrongParent || scenario == .otherHeaderHost
            let header = [.header, .localizedHeader, .scriptedHeader, .otherHeaderHost, .unrelatedHeader].contains(scenario)
            let scripted = scenario == .scriptedClick || scenario == .scriptedHeader
            let parent = wrongParent ? "www.shutterstock.com.example.invalid" : "www.shutterstock.com"
            let automation = scenario == .unrelatedHeader ? "cartButton" : "loginButton"
            let attributes = header ? "data-automation=\"\(automation)\" role=\"link\"" : ""
            let caption = scenario == .localizedHeader ? "Connexion" : "Log in"
            let entry = URL(string: "https://" + parent + "/")!
            try await load("""
                <header data-automation="top-nav"><button type="button" \(attributes) style="width:160px;height:48px"><span>\(caption)</span></button></header>
                """, at: entry, scripts: scripts)

            let host = scenario == .wrongHost ? "accounts.shutterstock.com.example.invalid" : "accounts.shutterstock.com"
            _ = try await web.callAsyncJavaScript("""
                document.querySelector("button").addEventListener("click", event => {
                    const frame = document.createElement("iframe");
                    // A header click may mount a placeholder before the account page loads.
                    frame.src = header ? "about:blank" : "https://" + host + "/login?next=%2Foauth%2Fauthorize";
                    frame.style.cssText = "width:640px;height:520px";
                    frame.hidden = hidden;
                    frame.dataset.trusted = String(event.isTrusted);
                    if (delayed) setTimeout(() => document.body.append(frame), 900);
                    else document.body.append(frame);
                });
                if (scripted) document.querySelector("button").click();
                """, arguments: ["host": host, "header": header, "hidden": scenario == .hidden,
                                 "scripted": scripted, "delayed": scenario == .delayedDialog],
                in: nil, contentWorld: .page)
            if !scripted {
                // Direct delivery only to this offscreen view.
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 88, y: web.bounds.height - 32),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
                }
            }
            // Cover the former dialog polling window, including its last check at 1.8 s.
            try await Task.sleep(for: .milliseconds(scenario == .delayedDialog ? 2200 : 550))
            let passed = try await web.callAsyncJavaScript("""
                const frame = document.querySelector("iframe");
                if (!frame || frame.dataset.trusted !== String(trusted) || !!frame.getClientRects().length !== visible) return false;
                // The site's dialog should stay in place without Latch sending openSignIn.
                return location.href === entry && sent.length === 0;
                """, arguments: ["trusted": !scripted, "visible": scenario != .hidden,
                                 "entry": entry.absoluteString], in: nil, contentWorld: world)
            if passed as? Bool != true { print("FAIL: " + scenario.rawValue); failed += 1 }
        }
        let count = Scenario.allCases.count
        print("\(count - failed) of \(count) standalone sign-in checks passed.")
        failed += try await testAccountReturns(scripts: scripts)
        exit(failed == 0 ? 0 : 1)
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do { try await StandaloneTests().run() }
        catch { print(error); exit(1) }
    }
    RunLoop.main.run()
}
