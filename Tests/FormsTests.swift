// Run with: swift Tests/FormsTests.swift
// A nonpersistent WebKit page renders synthetic forms without loading any site.
import AppKit
import WebKit

@MainActor
final class FormChecks: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let classifier: String
    let testCases = #"""
    (() => {
      const failures = [];
      let total = 0;
      const email = '<input type="email" id="user">';
      const password = '<input type="password" id="secret" autocomplete="current-password">';
      const plain = '<input type="password" id="secret">';
      const labeled = '<label>Password' + plain + '</label>';
      const sso = '<input type="password" id="pw" name="credentials.passcode" aria-label="Password">';
      const fixed = '<input id="user" readonly value="example@accounts.invalid">';
      const forgot = '<button type="button">Forgot password?</button>';
      const next = '<button>Continue</button>';
      const login = '<button>Sign in</button>';
      const fresh = '<input type="password" id="new" autocomplete="new-password">';
      const form = (contents, attrs = "") => '<form method="post" ' + attrs + '>' + contents + '</form>';
      const check = (name, markup, expected, prepare = null) => {
        document.body.innerHTML = markup;
        if (prepare) prepare();
        total += 1;
        const matches = LatchForms.analyze(document);
        const actual = matches.map(m => [m.kind, m.username?.id, m.password?.id, m.newPassword?.id]
          .map(x => x || "-").join(" ") + (m.accountHint ? " fixed=" + m.accountHint.id : "")).join(",");
        if (actual !== expected) failures.push(name + ": expected [" + expected + "], observed [" + actual + "]");
      };

      check("email and password", form(email + password + login), "login user secret -");
      // A combined heading alone cannot distinguish a login from registration.
      const social = '<button type="button">Continue with Google</button>';
      const figmaHeading = '<h1>Log in or create account</h1>';
      const explicitEmail = '<input id="user" type="email" autocomplete="username">';
      const logIn = '<button type="submit">Log in</button>';
      const register = '<button type="submit">Create account</button>';
      const figma = (fields, actions) => form(figmaHeading + social + fields + actions);
      check("Figma login with a combined heading", figma(explicitEmail + password, logIn), "login user secret -");
      check("combined heading without explicit current password", figma(explicitEmail + plain, logIn), "");
      check("combined heading without username", figma(password, logIn), "");
      check("combined heading without explicit username", figma(email + password, logIn), "");
      check("combined heading with only social login", figma(explicitEmail + password, ""), "");
      check("combined heading with registration submit", figma(explicitEmail + password, register), "");
      check("combined heading with new password", figma(explicitEmail + fresh, register), "signup user - new");
      check("combined heading with competing submits", figma(explicitEmail + password, logIn + register), "");
      check("combined heading with competing external submit", form(figmaHeading + explicitEmail + password +
        logIn, 'id="prompt"') + '<button type="submit" form="prompt">Create account</button>', "");
      check("combined heading with ambiguous submit", figma(explicitEmail + password,
        '<button type="submit">Log in or create account</button>'), "");

      // The Next button shares a wrapper with the Zoom form but has no form owner.
      const zoomFields = '<input id="email" name="email" type="text" autocomplete="off">' +
        '<input id="secret" name="password" type="password" autocomplete="off" style="display:none">';
      const outsideNext = '<button type="button"><span>Next</span></button>';
      const wrap = html => '<main><div>' + html + '</div></main>';
      const zoom = form(zoomFields);
      check("Zoom sibling Next", wrap(zoom + outsideNext), "username email - -");
      check("Zoom sibling Next with social alternatives", wrap(zoom + outsideNext + social), "username email - -");
      check("social action alone is not Next", wrap(zoom + social), "");
      check("unrelated Next without a password step", wrap(form(email) + outsideNext), "");
      check("unrelated pagination after the form", wrap(zoom + '<nav>' + outsideNext + '</nav>'), "");
      check("remote link is not a local Next action", wrap(zoom + '<a role="button" href="https://other.invalid/">Next</a>'), "");
      check("Next with alternate destination", wrap(zoom + '<button type="button" formaction="https://other.invalid/">Next</button>'), "");
      check("two sibling Next buttons are ambiguous", wrap(zoom + outsideNext + outsideNext), "");
      check("hidden new password gives no evidence of sign-in", wrap(form(zoomFields.replace(
        'name="password" type="password" autocomplete="off"', 'type="password" autocomplete="new-password"')) + outsideNext), "");
      check("Next outside the direct wrapper", wrap('<div>' + zoom + '</div>' + outsideNext), "");
      check("Next in an unrelated form", wrap(zoom + form(outsideNext)), "");
      check("Next belongs to another form", wrap(zoom + '<button form="other" type="button">Next</button>') +
        form("", 'id="other"'), "");
      check("sibling Next cannot choose between forms", wrap(zoom + zoom + outsideNext), "");
      check("hidden sibling Next", wrap(zoom + '<button type="button" hidden>Next</button>'), "");
      check("sibling Next alongside remote destination", wrap(form(zoomFields, 'action="https://other.invalid/"') + outsideNext), "");
      check("sibling Next alongside newsletter", wrap(form('<h2>Newsletter</h2>' + zoomFields) + outsideNext), "");
      check("username step", form('<input id="user" autocomplete="username">' + next), "username user - -");
      check("SSO identifier", form('<input id="identifier" aria-label="Email or username"><button>Next</button>'), "username identifier - -");
      check("SSO password with a generic field name", form('<label>Password<input id="pw" name="credentials.passcode" type="password" autocomplete="current-password"></label>' + login), "password - pw -");
      check("SSO verification with generic field name", form('<label>Verify with passcode<input id="pw" name="credentials.passcode" type="password" autocomplete="current-password"></label>' + login), "");
      check("SSO password named PIN must never fill", form('<label>Password<input id="pw" name="loginPin" type="password" autocomplete="current-password"></label>' + login), "");
      check("standard user text field", form('<input type="text" name="user" id="usr"><input type="password" name="pwd" id="pw">' + login), "login usr pw -");
      check("second step", form(password + login), "password - secret -");
      check("password label and Continue", form(labeled + next), "password - secret -");
      check("password name and Next", form('<input name="password" id="pw" type="password" autocomplete="off"><button>Next</button>'), "password - pw -");
      check("heading and Continue", form('<h2>Enter password</h2>' + plain + next), "password - secret -");
      check("accessible submit action", form(labeled + '<button aria-label="Continue">→</button>'), "password - secret -");
      check("read-only account and Next", form(fixed + plain + '<button>Next</button>'), "password - secret - fixed=user");
      check("hidden account", form('<input type="hidden" name="username" id="account" value="example@accounts.invalid">' + labeled + next), "password - secret - fixed=account");
      check("ambiguous fixed accounts", form(fixed + '<input type="hidden" name="username" value="different@accounts.invalid">' + labeled + next), "");
      check("equivalent readonly and hidden hints", form(fixed + '<input type="hidden" name="username" value="example@accounts.invalid">' + labeled + login), "password - secret - fixed=user");
      check("ignore empty login field", form('<input type="hidden" name="email" value="">' + fixed + labeled + login), "password - secret - fixed=user");
      check("ignore remembered state", form('<input type="hidden" name="RememberLogin" value="false">' + fixed + labeled + login), "password - secret - fixed=user");
      check("SSO without autocomplete", form(sso + next), "password - pw -");
      check("SSO on one page", form(email + sso + login), "login user pw -");
      const remember = '<label><input type="checkbox" name="remember">Remember me</label>';
      const identifier = '<label>Username or Email<input id="identifier" autocomplete="off"></label>';
      const ssoPassword = '<label for="pw">Password</label><input type="password" id="pw" name="credentials.passcode" autocomplete="off">';
      check("one-page SSO with autocomplete off", form(identifier + ssoPassword + remember +
        '<input type="submit" value="Sign In"><a href="#" role="button">Need help signing in?</a>'), "login identifier pw -");
      check("two competing SSO identifiers", form(identifier + email + ssoPassword + login), "");
      check("two competing SSO passwords", form(identifier + plain + ssoPassword + login), "");
      check("two-step email", form('<input id="email" autocomplete="off" type="email"><button>Next</button>'), "username email - -");
      check("two-step password with back and recovery actions", form('<h2>ENTER PASSWORD</h2>' +
        '<p>example@accounts.invalid</p><input id="pw" type="password" autocomplete="off">' + remember +
        '<button type="button">Back</button><button type="button">Login</button><a role="button" href="#">Forgot your password?</a>'),
        "password - pw -");
      check("sign-in help", form(email + plain + forgot + login), "login user secret -");
      check("identifier help", form(email + forgot + next), "username user - -");
      check("password help", form(labeled + next + '<a href="#" role="button">Forgot password?</a>'), "password - secret -");
      check("link inside a label", form('<label>Password <a href="#">Forgot password?</a>' + plain + '</label>' + next), "password - secret -");
      check("secondary actions", form(email + labeled + login + '<button type="button">Create account</button><button type="button">Use a one-time code instead</button>'), "login user secret -");
      check("anonymous masked field", form(plain + next), "");
      check("no sign-in action", form(labeled + '<button>Save</button>'), "");
      check("next in the form name is not an action", form(labeled + '<button>Save</button>', 'id="next-step"'), "");
      check("only action is recovery", form(labeled + forgot, 'id="signin"'), "");
      check("only action is registration", form(labeled + '<button type="button">Create account</button>', 'id="signin"'), "");
      check("only action is code verification", form(labeled + '<button type="button">Use verification code</button>', 'id="signin"'), "");
      check("forgot is the primary action", form(labeled + '<button>Forgot your password?</button>' + next), "");
      check("recovery heading", form('<h2>Forgot password?</h2>' + labeled + next), "");
      check("create password heading", form('<h2>Create a password</h2>' + labeled + next), "");
      check("new password heading", form('<h2>New password</h2>' + labeled + next), "");
      check("stale autocomplete on reset", form('<h2>Reset password</h2>' + password + next), "");
      check("stale autocomplete on registration", form(password + '<button>Create account</button>'), "");
      check("new password field", form('<label>New password' + plain + '</label>' + next), "signup - - secret");
      check("registration step", form('<h2>Create account</h2>' + labeled + next), "signup - - secret");
      check("SSO password field on code step", form('<h2>Enter verification code</h2>' + sso + next), "");
      check("SSO code with password name", form('<label>One-time password<input name="credentials.passcode" type="password"></label>' + next), "");
      check("SSO numeric code", form('<input name="credentials.passcode" aria-label="Password" type="password" inputmode="numeric">' + next), "");
      check("SSO explicit OTP", form('<input name="credentials.passcode" aria-label="Password" type="password" autocomplete="one-time-code">' + next), "");
      check("SSO explicit code field", form('<input id="code" name="credentials.passcode" aria-label="Password" type="password">' + next), "");
      check("unlabeled SSO passcode", form(fixed + '<input name="credentials.passcode" type="password">' + next), "");
      check("generic passcode", form('<input name="passcode" type="password" aria-label="Password">' + next), "");
      check("cross-origin password step", form(labeled + next, 'action="https://another.invalid/"'), "");
      check("cross-origin image submitter", form(labeled + next + '<input type="image" formaction="https://another.invalid/">'), "");
      check("alternate GET on password step", form(labeled + next + '<button formmethod="get">Help</button>'), "");
      check("hidden password step", form('<div hidden>' + labeled + '</div>' + next), "");
      check("below the fold", form('<div style="position:absolute;top:120vh">' + labeled + '</div>' + next), "");
      check("presented without a form", '<div>' + email + password + login + '</div>', "login user secret -");
      check("password change", form(password + fresh + '<button>Update password</button>'), "change - secret new");
      check("password reset", form(fresh + '<button>Reset password</button>'), "change - - new");
      check("registration", form(email + fresh + '<button>Create account</button>'), "signup user - new");
      check("dynamic replacement", form(email + next), "password - secret -", () => {
        document.forms[0].innerHTML = password + login;
      });
      check("read-only username stays fixed", form('<input type="email" id="stale" readonly>' + password + login), "password - secret - fixed=stale");
      check("no field value access", form(email + password + login), "login user secret -", () => {
        for (const i of document.querySelectorAll("input")) {
          Object.defineProperty(i, "value", { get() { throw Error("Tried to read a credential"); } });
        }
      });
      check("newsletter", form(email + '<button>Subscribe</button>'), "");
      check("search", form('<input id="username"><button>Search</button>'), "");
      check("address", form(email + '<button>Save details</button>'), "");
      check("ambiguous users", form(email + '<input type="email">' + password + login), "");
      check("ambiguous passwords", form(email + password + password + login), "");
      check("recovery", form(email + '<button>Forgot password</button>'), "");
      check("one-time code", form('<input type="password" autocomplete="one-time-code">' + login), "");
      check("masked PIN", form('<input type="password" aria-label="PIN">' + login), "");
      check("hidden trap", form('<input type="password" aria-hidden="true" autocomplete="current-password">' + login), "");
      check("offscreen trap", form('<div style="position:absolute; left:-9999px">' + password + '</div>'), "");
      check("transparent trap", form('<div style="opacity:0">' + password + '</div>'), "");
      check("covered trap", form(password + login) + '<div style="position:fixed;inset:0;z-index:2"></div>', "");
      check("fieldset disabled", form('<fieldset disabled>' + email + password + '</fieldset>' + login), "");
      check("same origin", form(email + password + login, 'action="/session"'), "login user secret -");
      check("insecure destination", form(email + password + login, 'action="http://accounts.example.invalid/session"'), "");
      check("lookalike domain", form(email + password + login, 'action="https://accounts.example.invalid.evil.invalid"'), "");
      check("different port", form(email + password + login, 'action="https://accounts.example.invalid:8443"'), "");
      check("alternate destination", form(email + password + '<button formaction="https://other.invalid/">Sign in</button>'), "");
      check("external submit button", form(email + password, 'id="signin"') + '<button form="signin" formaction="https://other.invalid/">Submit</button>', "");
      check("explicit GET", '<form method="get">' + email + password + login + '</form>', "");
      check("foreign current step", '<form id="sign-in">' + email + password + '</form><form>' + email + '<button>Subscribe</button></form>', "login user secret -");
      check("registration with confirmation", form(email + '<input id="p1" type="password"><input type="password" id="confirmPassword"><button>Register</button>'), "signup user - p1");
      check("same page sign-in and sign-up ambiguous", form(email + '<input type="password">' + login + '<button>Create account</button>'), "");
      check("shipping address", form(email + '<input autocomplete="street-address" id="addressLine1">' + next), "");
      check("accessible name only", form('<span id="fieldLabel">Email</span><input id="e1" aria-labelledby="fieldLabel">' + next), "username e1 - -");
      check("accessible OTP label", form('<span id="otpl">Security code</span><input type="password" aria-labelledby="otpl">' + login), "");
      check("blob destination", form(email + password + login, 'action="blob:https://accounts.example.invalid/abc"'), "");
      check("malformed target", form(email + password + login, 'action="https://[bad-url"'), "");
      check("hidden duplicate", form('<div style="display:none">' + email + password + '</div>' + email + password + login), "login user secret -");
      check("disabled duplicate", form('<input disabled type=password><input disabled autocomplete=username>' + email + password + login), "login user secret -");
      check("password used for search", form(email + '<input type=password name="search">' + login), "");
      total++;
      if (LatchForms.analyze({ defaultView: window, location: {protocol: "http:"} }).length) failures.push("insecure document");
      total++;
      if (LatchForms.analyze({ defaultView: {top: window}, location: {protocol: "https:"} }).length) failures.push("child frame");
      return { failures, total, protocol: location.protocol };
    })()
    """#

    override init() {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Extension/Resources/forms.js")
        classifier = try! String(contentsOf: script, encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 560), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func run() {
        let html = #"<html><head><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'"></head><body></body></html>"#
        web.loadHTMLString(html, baseURL: URL(string: "https://accounts.example.invalid/login"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(classifier + "\n" + testCases) { result, error in
            guard let info = result as? [String: Any], let count = info["total"] as? Int,
                  let failures = info["failures"] as? [String] else {
                print(error?.localizedDescription ?? "No results from WebKit.")
                exit(1)
            }
            for failure in failures { print(failure) }
            print("\(count - failures.count) of \(count) login-form checks passed.")
            exit(failures.isEmpty ? 0 : 1)
        }
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let checks = FormChecks()
    checks.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
        print("WebKit login-form tests timed out.")
        exit(1)
    }
    RunLoop.main.run()
}
