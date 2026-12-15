// Run with Tests/run-popup-tests.sh. No Safari session, Keychain or live site.
import AppKit
import WebKit

@MainActor
final class PopupTests: NSObject, WKNavigationDelegate {
    private let cert = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    private let ports = CommandLine.arguments[2...3].map { Int($0)! }
    private let world = WKContentWorld.world(name: "PopupTests")
    private let web: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 980, height: 620), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func run() {
        web.load(URLRequest(url: URL(string: "https://127.0.0.1:\(ports[0])/")!))
    }

    // Only accept this run's ephemeral leaf certificate on the two test ports.
    func webView(_ web: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.host == "127.0.0.1", ports.contains(space.port),
              space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, SecCertificateCopyData(leaf) as Data == cert else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        print("Popup fixture failed:", error)
        exit(1)
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                let scripts = try ["forms.js", "content.js"].map {
                    try String(contentsOfFile: "Extension/Resources/" + $0, encoding: .utf8)
                }
                let script = ([Self.stub] + scripts + [Self.scenarios]).joined(separator: "\n")
                let checks = try await web.callAsyncJavaScript(script, arguments: ["otherPort": ports[1]],
                    in: nil, contentWorld: world) as! [String: Bool]
                let failed = checks.filter { !$0.value }
                for name in failed.keys.sorted() { print("FAIL:", name) }
                print("\(checks.count - failed.count) of \(checks.count) popup checks passed.")
                exit(failed.isEmpty ? 0 : 1)
            } catch {
                print(error, (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? "")
                exit(1)
            }
        }
    }

    private static let stub = #"""
    Object.defineProperty(document, "visibilityState", { get: () => "visible" });
    const requests = [], handlers = [], unexpected = [];
    let submits = 0;
    globalThis.safari = {
        extension: { dispatchMessage(name, message) {
            if (name === "request") requests.push(message);
            else unexpected.push(name);
        }},
        self: { addEventListener(name, callback) { if (name === "message") handlers.push(callback); } }
    };
    """#

    private static let scenarios = #"""
    const results = {};
    const check = (name, value) => { results[name] = !!value; };
    const delay = ms => new Promise(done => setTimeout(done, ms));
    const name = "demo@example.invalid", secret = "test-data-only";
    const latest = () => requests.at(-1);
    const reply = (request = latest()) => {
        if (!request) return;
        for (const handler of handlers) handler({name: "result", message: {
            origin: location.origin, id: request.id, account: name,
            password: request.wantsPassword ? secret : "", exists: true, allowSave: false
        }});
    };
    const waitForRequest = async () => {
        for (let i = 0; i < 25 && !latest(); i++) await delay(30);
        return latest();
    };
    const open = async ({src = "/login_iframe", inline, hidden, sandbox, srcdoc, covered} = {}) => {
        requests.length = 0;
        const dialog = document.createElement("div");
        if (!inline) {
            dialog.setAttribute("role", "dialog");
            dialog.style.cssText = "position:fixed;left:160px;top:100px";
        }
        dialog.hidden = !!hidden;
        const frame = document.createElement("iframe");
        frame.title = "Log in";
        if (sandbox) frame.setAttribute("sandbox", "allow-same-origin");
        if (srcdoc) frame.srcdoc = srcdoc;
        else frame.src = src;
        dialog.append(frame);
        if (covered) {
            const cover = document.createElement("div");
            cover.style.cssText = "position:absolute;inset:0;background:white";
            dialog.append(cover);
        }
        const loaded = new Promise(resolve => frame.onload = resolve);
        document.body.replaceChildren(dialog);
        await loaded;
        const doc = frame.contentDocument;
        doc?.addEventListener("submit", event => { event.preventDefault(); submits++; }, true);
        const user = doc?.querySelector('input[type=email]');
        const pass = doc?.querySelector('input[type=password]');
        return {dialog, frame, doc, user, pass};
    };
    // No toolbar refresh, script reinjection or synthetic focus event. Open the
    // dialog only after the initial page startup checks have finished.
    await delay(2500);
    const first = await open();
    const markup = first.doc.body.innerHTML;
    const request = await waitForRequest();
    check("same-origin login requested", request?.kind === "login" && request.wantsPassword &&
        request.origin === location.origin);
    reply(request);
    await delay(290);
    check("popup retained both fields", first.user.value === name && first.pass.value === secret);
    first.user.value = "another@example.invalid";
    first.user.dispatchEvent(new Event("input", {bubbles:true}));
    check("switching accounts clears the previous password", first.pass.value === "");

    const late = await open({src:"/"});
    await delay(240);
    check("no lookup before the form mounts", !requests.length);
    late.doc.body.innerHTML = markup;
    reply(await waitForRequest());
    check("form mounted after iframe load", late.doc.querySelector("input[type=password]").value === secret);

    const changed = await open();
    const previous = await waitForRequest();
    changed.doc.forms[0].action = "/other";
    reply(previous);
    check("changed same-origin action invalidates pending reply", previous && !changed.user.value && !changed.pass.value);

    const obscured = await open();
    const pendingCover = await waitForRequest();
    const bounds = obscured.pass.getBoundingClientRect();
    const cover = document.createElement("div");
    cover.style.cssText = "position:absolute;left:0;right:0;background:white;top:" + bounds.top +
        "px;height:" + bounds.height + "px";
    obscured.dialog.append(cover);
    reply(pendingCover);
    check("password field covered by parent after lookup", pendingCover && !obscured.pass.value);

    const delayed = await open();
    const pending = await waitForRequest();
    delayed.dialog.hidden = true;
    reply(pending);
    check("dismissal before reply cancels fill", pending && !delayed.user.value && !delayed.pass.value);

    const replaced = await open();
    const old = await waitForRequest();
    const fresh = await open();
    reply(old);
    check("old reply cannot fill either document", old && !fresh.user.value && !fresh.pass.value &&
        !replaced.user.value && !replaced.pass.value);
    const current = await waitForRequest();
    reply(current);
    check("reopened popup uses a fresh request", current && old?.id !== current.id &&
        fresh.user.value === name && fresh.pass.value === secret);

    const edited = await open();
    await waitForRequest();
    edited.user.addEventListener("input", () => {
        edited.doc.forms[0].action = "https://127.0.0.1:" + otherPort + "/changed";
    });
    reply();
    check("recheck destination before inserting password", edited.user.value === name && !edited.pass.value);

    for (const [label, options] of [
        ["inline", {inline:true}], ["hidden", {hidden:true}], ["covered", {covered:true}],
        ["sandboxed", {sandbox:true}], ["srcdoc", {srcdoc:markup}],
        ["nested", {src:"/nested"}], ["signup", {src:"/signup"}],
        ["cross-origin", {src:"https://127.0.0.1:" + otherPort + "/login_iframe"}]
    ]) {
        const {doc, user, pass} = await open(options);
        await delay(220);
        if (label === "cross-origin") check("port isolation is active", !doc);
        else if (label === "nested") check("nested login loaded", doc.querySelector("iframe").contentDocument.querySelector("input"));
        else check(label + " fixture loaded", user && pass);
        reply();
        check(label + " blocked", !requests.some(r => r.wantsPassword) && !user?.value && !pass?.value);
    }
    const widget = await open({src:"https://127.0.0.1:" + otherPort + "/login_iframe"});
    widget.dialog.insertAdjacentHTML("afterbegin", markup);
    reply(await waitForRequest());
    check("unrelated embedded widget preserves a top-level login in the same dialog",
          !widget.doc && widget.dialog.querySelector('input[type=password]').value === secret);

    const layered = await open();
    const background = document.createElement("div");
    background.style.cssText = "position:absolute;top:460px";
    background.innerHTML = markup;
    document.body.append(background);
    reply(await waitForRequest());
    check("foreground popup wins over another visible login", layered.pass.value === secret &&
          !background.querySelector("input[type=password]").value);
    check("no submissions or save proposals", !unexpected.length && !submits);
    return results;
    """#
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let checks = PopupTests()
    checks.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
        print("WebKit popup tests timed out.")
        exit(1)
    }
    RunLoop.main.run()
}
