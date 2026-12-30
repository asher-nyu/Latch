// Run with Tests/run-shutterstock-frame-tests.sh. Only the two local test origins
// and the simulated bridge below participate. No vault, Safari session or live site.
import AppKit
import WebKit

@MainActor
final class ShutterstockFrameTests: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    enum Scenario: String, CaseIterable {
        case firstSubmission, redirected, delayed, covered, sandboxed, hidden, faded, signup, wrongOrigin, ambiguous, challenge
    }

    private let cert = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    private let parent = "https://127.0.0.1:\(CommandLine.arguments[2])"
    private let account = "https://127.0.0.1:\(CommandLine.arguments[3])"
    private let world = WKContentWorld.world(name: "ShutterstockFrameTests")
    private let web: WKWebView
    private let scenario: Scenario
    private let window: NSWindow
    private var loaded = false
    private let fakeUser = "fixture-" + UUID().uuidString
    private let fakeSecret = UUID().uuidString
    private var approvedID: String?
    private var proposed = false
    private var pending = [String: WKFrameInfo]()
    private var frames = [String: WKFrameInfo]()
    private var approved = false
    private var entry: String { (scenario == .wrongOrigin ? account : parent) + "/" }
    private var child: String { scenario == .wrongOrigin ? parent : account }
    private var path: String {
        switch scenario {
        case .firstSubmission, .redirected: return "/account-login"
        case .signup, .ambiguous, .challenge: return "/" + scenario.rawValue
        default: return "/login"
        }
    }
    private var shouldFill: Bool { scenario == .delayed || scenario == .redirected }

    init(_ scenario: Scenario) throws {
        self.scenario = scenario
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let scripts = try ["forms.js", "content.js"].map {
            try String(contentsOfFile: "Extension/Resources/" + $0, encoding: .utf8)
        }.joined(separator: "\n")
            .replacingOccurrences(of: "https://www.shutterstock.com", with: parent)
            .replacingOccurrences(of: "https://accounts.shutterstock.com", with: account)
        config.userContentController.addUserScript(WKUserScript(source: Self.bridge + "\n" + scripts,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 620), configuration: config)
        window = NSWindow(contentRect: NSRect(x: -15000, y: -15000, width: 1000, height: 620),
                          styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isExcludedFromWindowsMenu = true
        window.contentView = web
        web.navigationDelegate = self
        web.configuration.userContentController.add(self, contentWorld: world, name: "latch")
    }

    private func fail(_ reason: String) -> Never {
        print("FAIL: Shutterstock frame, \(scenario.rawValue) — \(reason)")
        exit(1)
    }

    // Never navigate away from the fixture or contact a remote URL.
    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url?.absoluteString,
              action.targetFrame?.isMainFrame == true ? (!loaded && url == entry) :
                [child + "/observe", child + path, parent + "/_auth/login"].contains(url)
        else { fail("unexpected navigation") }
        return .allow
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { loaded = true }

    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { fail(error.localizedDescription) }

    func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.host == "127.0.0.1", [parent, account].contains("https://127.0.0.1:\(space.port)"),
              space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == cert else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    private func send(_ name: String, _ info: [String: Any], to frame: WKFrameInfo? = nil) {
        web.callAsyncJavaScript("receive(name, info)", arguments: ["name": name, "info": info],
            in: frame, in: world) { result in
            if case .failure(let error) = result { self.fail(error.localizedDescription) }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let frame = message.frameInfo
        guard let info = message.body as? [String: Any], let name = info["name"] as? String,
              let path = frame.request.url?.path else { fail("malformed bridge message") }
        if name == "fixtureLoaded" {
            guard frames[path] == nil else { fail("unexpected reload") }
            frames[path] = frame
            return
        }
        if scenario == .firstSubmission && name == "fixtureSubmit" && path == self.path { return }
        if scenario == .firstSubmission && name == "candidate" {
            guard !proposed, !frame.isMainFrame, path == self.path,
                  let verified = approvedID, info["requestID"] as? String == verified,
                  info["origin"] as? String == account, info["kind"] as? String == "login",
                  info["username"] as? String == fakeUser, info["password"] as? String == fakeSecret
            else { fail("submission was not tied to an approved account frame") }
            proposed = true
            return
        }
        guard let id = info["id"] as? String, UUID(uuidString: id) != nil,
              info["password"] == nil else { fail("unexpected payload for " + name) }
        switch name {
        case "request":
            guard !frame.isMainFrame, path == self.path else { fail("lookup outside login frame") }
            // Simulate the native origin policy before asking the parent to
            // validate the frame. Reversing the ports is an unapproved pair.
            guard web.url?.absoluteString == parent + "/", frame.request.url?.absoluteString == account + path,
                  info["origin"] as? String == account, info["parentOrigin"] as? String == parent else { return }
            guard info["kind"] as? String == "login", info["wantsPassword"] as? Bool == true,
                  info["manual"] as? Bool == false, info["accountPath"] as? String == path,
                  let document = info["documentID"] as? String, UUID(uuidString: document) != nil,
                  let index = info["frameIndex"] as? Int, index == 1,
                  let points = info["points"] as? [Int], points.count == 4 else {
                fail("expected a full login request for the second frame")
            }
            pending[id] = frame
            send("checkDialog", ["id": id, "origin": parent, "accountOrigin": account,
                                 "frameIndex": index, "points": points])
        case "dialogReady":
            guard frame.isMainFrame, info.count == 3, info["origin"] as? String == parent,
                  let target = pending.removeValue(forKey: id) else { fail("uncorrelated approval") }
            if scenario == .firstSubmission {
                approvedID = id
                send("result", ["id": id, "origin": account, "allowSave": true], to: target)
                return
            }
            guard shouldFill else { fail("ineligible frame approved") }
            approved = true
            send("result", ["id": id, "origin": account, "account": "photo@example.invalid",
                            "password": "made-up", "exists": true, "allowSave": true], to: target)
        default:
            fail("unexpected message " + name)
        }
    }

    func run() async throws {
        defer { web.configuration.userContentController.removeScriptMessageHandler(forName: "latch", contentWorld: world) }
        web.load(URLRequest(url: URL(string: entry)!))
        for _ in 0..<100 where !loaded { try await Task.sleep(for: .milliseconds(30)) }
        guard loaded else { fail("fixture did not load") }
        // The observer precedes the dialog in window.frames. Mount the real
        // login well after startup, without a focus event, click or refresh.
        _ = try await web.callAsyncJavaScript("""
            const mount = (container, path) => new Promise(resolve => {
                const frame = document.createElement("iframe");
                frame.onload = () => resolve();
                if (mode === "sandboxed" && path === "/login")
                    frame.setAttribute("sandbox", "allow-scripts allow-same-origin");
                frame.src = ["redirected", "firstSubmission"].includes(mode) && path !== "/observe" ? "/_auth/login" : child + path;
                container.append(frame);
            });
            await mount(document.body, "/observe");
            if (mode === "delayed") await new Promise(resolve => setTimeout(resolve, 2500));
            const dialog = document.createElement("div");
            dialog.setAttribute("role", "dialog");
            dialog.hidden = mode === "hidden";
            if (mode === "faded") dialog.style.opacity = "0.3";
            document.body.append(dialog);
            if (mode === "covered") {
                // Cover only the password. The iframe center is still visible.
                const cover = document.createElement("div");
                cover.style.cssText = "position:absolute;top:68px;left:0;width:320px;height:36px;background:white;z-index:1";
                dialog.append(cover);
            }
            await mount(dialog, path);
            if (dialog.querySelector("iframe").contentDocument) throw Error("Expected origin isolation");
            """, arguments: ["child": child, "path": path, "mode": scenario.rawValue],
            in: nil, contentWorld: .page)
        try await Task.sleep(for: .milliseconds(850))
        guard web.url?.absoluteString == entry, approved == shouldFill else {
            fail("incorrect approval or parent navigation")
        }
        if [.covered, .faded, .sandboxed].contains(scenario) && pending.isEmpty {
            fail("expected a parent visibility check")
        }
        for route in ["/", "/observe", path] {
            guard let frame = frames[route] else { fail("missing fixture " + route) }
            let valid = try await web.callAsyncJavaScript("""
                const [user, password] = document.querySelectorAll("input");
                return location.href === url && typeof globalThis.receive === "undefined" &&
                    document.activeElement === document.body &&
                    user.value === (filled ? "photo@example.invalid" : "") &&
                    password.value === (filled ? "made-up" : "");
                """, arguments: ["url": route == "/" ? entry : child + route,
                                 "filled": route == path && shouldFill],
                in: frame, contentWorld: .page)
            guard valid as? Bool == true else { fail("unexpected document or values at " + route) }
        }
        if scenario == .firstSubmission {
            guard let frame = frames[path], approvedID != nil else { fail("missing empty login lookup") }
            let point = try await web.callAsyncJavaScript("""
                const [user, password] = document.querySelectorAll("input");
                user.focus();
                document.execCommand("insertText", false, name);
                password.focus();
                document.execCommand("insertText", false, secret);
                const box = document.querySelector("button[type=submit]").getBoundingClientRect();
                return [box.left + box.width/2, box.top + box.height/2];
                """, arguments: ["name": fakeUser, "secret": fakeSecret], in: frame,
                contentWorld: .page) as! [Double]
            guard !proposed else { fail("offered before user submission") }
            // Dispatch directly to this offscreen view only. Never submit over the network.
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 490 + point[0], y: 620 - 80 - point[1]),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
            }
            try await Task.sleep(for: .milliseconds(180))
            guard proposed else { fail("missed trusted login in the embedded form") }
        }
    }

    private static let bridge = #"""
    Object.defineProperty(document, "visibilityState", { get: () => "visible" });
    const handlers = [];
    const post = (name, info) => webkit.messageHandlers.latch.postMessage({name, ...info});
    globalThis.safari = {
        extension: { dispatchMessage: post },
        self: { addEventListener(name, fn) { if (name === "message") handlers.push(fn); } }
    };
    globalThis.receive = (name, message) => handlers.forEach(fn => fn({name, message}));
    window.addEventListener("load", () => post("fixtureLoaded"));
    document.addEventListener("input", () => {
        if (!["/login", "/account-login"].includes(location.pathname)) post("unexpectedInput");
    }, true);
    document.addEventListener("submit", event => { event.preventDefault(); post("fixtureSubmit"); }, true);
    """#
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do {
            for scenario in ShutterstockFrameTests.Scenario.allCases {
                try await ShutterstockFrameTests(scenario).run()
            }
            print("All \(ShutterstockFrameTests.Scenario.allCases.count) account frame scenarios passed.")
            exit(0)
        } catch { print(error); exit(1) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
        print("Shutterstock frame tests timed out.")
        exit(1)
    }
    RunLoop.main.run()
}
