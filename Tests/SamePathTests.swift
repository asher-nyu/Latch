// Run via Tests/run-same-path-tests.sh. The bridge and its one-entry store
// live only in this process. WebKit performs each navigation and form POST.
import AppKit
import WebKit

@MainActor
final class SamePathTests: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let cert = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    private let origin = "https://127.0.0.1:\(CommandLine.arguments[2])"
    private var url: URL { URL(string: origin + "/my-account/")! }
    private let world = WKContentWorld.world(name: "SamePathTests")
    private let web: WKWebView
    private let window: NSWindow
    private var request: (id: String, document: String)?
    private var offer: (id: String, document: String, username: String, password: String)?
    private var saved: (username: String, password: String)?
    private var expectedPages = ["login", "denied", "account", "login"]
    private var statuses = [String]()

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        let scripts = ["forms.js", "content.js"].map {
            try! String(contentsOfFile: "Extension/Resources/" + $0, encoding: .utf8)
        }
        config.userContentController.addUserScript(WKUserScript(
            source: ([Self.bridge] + scripts).joined(separator: "\n"), injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: world))
        let size = NSSize(width: 980, height: 620)
        web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -15000, y: -15000), size: size),
                          styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isExcludedFromWindowsMenu = true
        window.contentView = web
        web.navigationDelegate = self
        web.configuration.userContentController.add(self, contentWorld: world, name: "latch")
    }

    func run() { web.load(URLRequest(url: url)) }

    private func fail(_ reason: String) -> Never {
        print("FAIL: same-path login — " + reason)
        exit(1)
    }

    // Restrict trust to this test's ephemeral certificate and loopback port.
    func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.host == "127.0.0.1", space.port == url.port,
              space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == cert else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let info = message.body as? [String: Any],
              info["origin"] as? String == origin, info["kind"] as? String == "login",
              let id = info["id"] as? String, UUID(uuidString: id) != nil else { fail("unexpected message") }
        switch info["name"] as? String {
        case "request":
            guard let document = info["documentID"] as? String, UUID(uuidString: document) != nil,
                  info["wantsPassword"] as? Bool == true, info["manual"] as? Bool == false,
                  info["password"] == nil else { fail("expected an automatic lookup with a document ID") }
            request = (id, document)
        case "candidate":
            guard let request, info["requestID"] as? String == request.id, offer == nil,
                  let username = info["username"] as? String, username == "buyer@example.invalid",
                  let password = info["password"] as? String,
                  password == (statuses.isEmpty ? "fixture-rejected" : "fixture-accepted")
            else { fail("candidate did not match the verified login") }
            offer = (id, request.document, username, password)
            self.request = nil
        case "finished", "rejected":
            guard let offer, id == offer.id, info.count == 4, let name = info["name"] as? String
            else { fail("completion must carry only the status for the pending submission") }
            statuses.append(name)
            if name == "finished" { saved = (offer.username, offer.password) }
            self.offer = nil
        default:
            fail("unexpected bridge message")
        }
    }

    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) { fail(error.localizedDescription) }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                guard let state = try await evaluate("return document.body.dataset.state") as? String,
                      web.url == url, !expectedPages.isEmpty, state == expectedPages.removeFirst()
                else { fail("unexpected POST response or URL") }
                switch state {
                case "login" where statuses.isEmpty:
                    let document = try await replyToLookup()
                    // A probe sent to the submitting document must be ignored.
                    try await probe(id: UUID().uuidString, submittedDocument: document)
                    try await submit(password: "fixture-rejected", focus: "button")
                case "denied":
                    let document = try await replyToLookup()
                    guard let offer, offer.document != document else { fail("missing first submission or new document") }
                    try await probe(id: offer.id, submittedDocument: offer.document)
                    guard statuses == ["rejected"], saved == nil else { fail("rejected login was not discarded") }
                    try await submit(password: "fixture-accepted", focus: "#remember")
                case "account":
                    guard let offer, request == nil else { fail("missing second submission or unexpected login on success") }
                    try await probe(id: offer.id, submittedDocument: offer.document)
                    guard statuses == ["rejected", "finished"], saved?.password == "fixture-accepted"
                    else { fail("successful POST did not complete") }
                    web.load(URLRequest(url: url))
                case "login":
                    _ = try await replyToLookup()
                    let filled = try await evaluate("""
                        const [login, signup] = document.forms;
                        return document.activeElement === document.body &&
                            login.elements.username.value === "buyer@example.invalid" &&
                            login.elements.password.value === "fixture-accepted" &&
                            !signup.elements.email.value && !signup.elements.password.value;
                        """)
                    guard filled as? Bool == true, offer == nil else { fail("fresh visit did not fill only the login") }
                    print("Same-path HTTPS login passed: rejection, successful POST and no-click autofill.")
                    exit(0)
                default:
                    fail("unknown fixture page")
                }
            } catch { fail(String(describing: error)) }
        }
    }

    private func evaluate(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: world)
    }

    private func replyToLookup() async throws -> String {
        guard let request else { fail("login lookup missing") }
        _ = try await evaluate("""
            receive("result", {id, allowSave: true, account, password});
            """, ["id": request.id, "account": saved?.username ?? "", "password": saved?.password ?? ""])
        return request.document
    }

    private func probe(id: String, submittedDocument: String) async throws {
        _ = try await evaluate("""
            receive("checkCompletion", {id, kind: "login", submittedDocument});
            await new Promise(resolve => setTimeout(resolve, 650));
            """, ["id": id, "submittedDocument": submittedDocument])
    }

    private func submit(password: String, focus: String) async throws {
        let point = try await evaluate("""
            const form = document.forms[0];
            for (const [field, text] of [[form.elements.username, "buyer@example.invalid"],
                                          [form.elements.password, password]]) {
                if (field.value) throw Error("Unexpected fill before successful login");
                field.focus();
                document.execCommand("insertText", false, text);
            }
            const control = form.querySelector(selector);
            control.focus();
            await new Promise(resolve => setTimeout(resolve, 160));
            if (document.activeElement !== control) throw Error("Control did not retain focus");
            const box = form.querySelector("button span").getBoundingClientRect();
            return [box.left + box.width / 2, box.top + box.height / 2];
            """, ["password": password, "selector": focus]) as! [Double]
        // Deliver native events directly to this offscreen WebView only.
        let position = NSPoint(x: point[0], y: web.bounds.height - point[1])
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
        }
    }

    private static let bridge = #"""
    // Treat this offscreen view as the selected tab until navigation detaches it.
    let hidden = false;
    window.addEventListener("pagehide", () => { hidden = true; });
    Object.defineProperty(document, "visibilityState", {get: () => hidden ? "hidden" : "visible"});
    const handlers = [];
    globalThis.receive = (name, info) => handlers.forEach(callback =>
        callback({name, message: {origin: location.origin, ...info}}));
    globalThis.safari = {
        self: { addEventListener(name, handler) { if (name === "message") handlers.push(handler); } },
        extension: { dispatchMessage(name, info) { webkit.messageHandlers.latch.postMessage({name, ...info}); } }
    };
    """#
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let tests = SamePathTests()
    tests.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
        print("Same-path HTTPS tests timed out.")
        exit(1)
    }
    RunLoop.main.run()
}
