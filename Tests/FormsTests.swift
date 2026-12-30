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
      // The SurveyMonkey password step disables hit-testing on Log in
      // until the user (or password manager) has populated the password.
      const waitingStep = '<h1>Enter password</h1><form>' +
        '<input type="hidden" id="username" name="username" autocomplete="username" value="a@example.invalid">' +
        '<label for="password">Enter a password</label><input id="password" role="textbox" type="password">' +
        '<div><button disabled type="submit" style="pointer-events:none;opacity:0.4">Log in</button></div></form>';
      check("SurveyMonkey empty password step", waitingStep, "password - password - fixed=username");
      check("neutral form identifier does not hide disabled login",
        waitingStep.replace("<form>", '<form id="step" method="post">'), "password - password - fixed=username");
      check("neutral form name does not hide disabled login",
        waitingStep.replace("<form>", '<form name="panel-2">'), "password - password - fixed=username");
      check("same form after typing", waitingStep.replace("disabled", "").replace("none","auto"),
        "password - password - fixed=username");
      for (const [description, markup] of [
        ["recovery form identifier", waitingStep.replace("<form>", '<form id="reset-password">')],
        ["account verification form", waitingStep.replace("<form>", '<form id="verification-code">')],
        ["conflicting title", waitingStep.replace("<form>", "<form><h2>Enter account details</h2>")],
        ["alternate action", waitingStep.replace("</form>", '<button type="button">Delete</button></form>')],
        ["explicit unrelated caption", waitingStep.replace("<form>", '<form aria-label="Check your details">')],
        ["no account", waitingStep.replace("a@example.invalid", "")],
        ["unrelated action", waitingStep.replace("Log in", "Buy")],
        ["hidden action", waitingStep.replace("<div>", "<div hidden>")],
        ["multiple submit actions", waitingStep.replace("</form>", "<button>Cancel</button></form>")],
        ["invalid password destination", waitingStep.replace("<form>", '<form method="get">')],
        ["another site", waitingStep.replace("<form>", '<form action="https://other.invalid">')],
        ["recovery field", waitingStep.replace("Enter a password", "Verification code")],
        ["OTP", waitingStep.replace('role="textbox"', 'autocomplete="one-time-code"')],
        ["disabled input", waitingStep.replace('role="textbox"', 'disabled')],
        ["read-only field", waitingStep.replace('role="textbox"', 'readonly')]
      ]) check("inactive password action rejects " + description, markup, "");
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
      const provider = '<button type="submit">Continue with SSO</button>';
      check("mixed heading with a separate provider submit", figma(explicitEmail + password,
        provider + logIn), "login user secret -");
      check("provider submit alone is not a password login", figma(explicitEmail + password, provider), "");
      check("provider sign in alone is not a password login", figma(explicitEmail + password,
        '<button>Sign in with Example</button>'), "");
      check("provider has a generic accessible name", figma(explicitEmail + password,
        '<button aria-label="Sign in">Continue with Example</button>'), "");
      check("distinct registration heading competes with mixed heading", figma(explicitEmail + password,
        '<h2>Register</h2>' + provider + logIn), "");
      check("provider cannot mask competing registration", figma(explicitEmail + password,
        provider + register + logIn), "");
      check("registration via provider still conflicts", figma(explicitEmail + password,
        '<button>Continue with Example or create account</button>' + logIn), "");
      check("provider cannot bypass destination check", figma(explicitEmail + password,
        '<button formaction="https://other.invalid/">Continue with SSO</button>' + logIn), "");
      check("provider cannot bypass autocomplete check", figma(explicitEmail + plain, logIn + provider), "");

      // Synthetic first steps. A secondary account-creation control must
      // never override a registration heading, submitter or destination.
      const signInHeading = '<h1>Sign in</h1>';
      const googleEmail = '<input id="user" type="email" aria-label="Email or phone" autocomplete="username webauthn">';
      const forgotEmail = '<button type="button">Forgot email?</button>';
      const createAccount = '<button type="button">Create account</button>';
      const googleNext = '<button type="button"><span>Next</span></button>';
      const googleStep = googleEmail + forgotEmail + googleNext + createAccount;
      check("Google email step with help and account creation", form(signInHeading + googleStep), "username user - -");
      check("Google email step with heading outside form", signInHeading + form(googleStep), "username user - -");
      check("Google registration heading still wins", form('<h1>Create account</h1>' + googleStep), "");
      check("Google account creation submit still wins", form(signInHeading + googleStep + register), "");
      check("Google step cannot target another origin", form(signInHeading + googleStep, 'action="https://other.invalid/"'), "");
      // An unowned identifier and its action can occupy separate branches of
      // one main region. The hidden password is never the active step.
      const googleIdentifier = '<input type="text" name="identifier" id="identifierId" autocomplete="username webauthn" aria-label="Email or phone">';
      const googleFields = googleIdentifier + forgotEmail + '<input type="password" name="hiddenPassword" aria-hidden="true">';
      const splitStep = (actions, fields = googleFields, heading = signInHeading) =>
        '<main>' + heading + '<div><section>' + fields + '</section></div><div>' + actions + '</div></main>';
      check("Google unowned identifier with sibling Next", splitStep(googleNext + createAccount), "username identifierId - -");
      check("one unowned sibling action", splitStep(googleNext), "username identifierId - -");
      check("unowned default-type buttons", splitStep('<button>Next</button>',
        googleFields.replace('type="button"', '')), "username identifierId - -");
      check("missing sibling Next", splitStep(createAccount), "");
      check("competing sibling Next actions", splitStep(googleNext + googleNext), "");
      check("sibling pagination", splitStep('<nav>' + googleNext + '</nav>'), "");
      check("sibling navigation role", splitStep('<div role="navigation">' + googleNext + '</div>'), "");
      check("sibling link", splitStep('<a role="button" href="https://other.invalid/">Next</a>'), "");
      check("hidden sibling action", splitStep('<div hidden>' + googleNext + '</div>'), "");
      check("sibling action with remote destination", splitStep('<button type="button" formaction="https://other.invalid/">Next</button>'), "");
      check("sibling action belonging to a form", splitStep(form(googleNext)), "");
      check("sibling action beside a different account", splitStep('<section>' + email + '</section>' + googleNext), "");
      check("sibling action on a registration page", splitStep(googleNext, googleFields, '<h1>Create account</h1>'), "");
      check("sibling action on a newsletter page", splitStep(googleNext, googleFields, '<h1>Newsletter</h1>'), "");
      check("sibling action cannot override a real form", splitStep(googleNext,
        form(googleFields, 'action="https://other.invalid/"')), "");
      check("Forgot email heading is recovery", form('<h1>Forgot email?</h1>' + googleEmail + googleNext), "");
      check("email recovery submit is not secondary", form(signInHeading + googleEmail + '<button>Forgot email?</button>'), "");
      const emailAddress = '<label>Email address<input type="email" id="user"></label>';
      check("Doxy email step with provider alternative", form(signInHeading + emailAddress + next + social), "username user - -");
      const alternatives = '<button type="button">Sign in with Google</button>' +
        '<button type="button">Sign in with a passkey</button><a role="button" href="/create">Create an Account</a>';
      check("Elementor email step with secondary account link", form(signInHeading + emailAddress + next + alternatives), "username user - -");
      check("provider actions alone do not excuse registration", form(emailAddress + alternatives), "");
      check("provider submit alone does not excuse registration", form(emailAddress +
        '<button>Sign in with Google</button>' + createAccount), "");
      check("generic Next and registration stay ambiguous", form(emailAddress + googleNext + createAccount), "");
      check("competing email actions stay ambiguous", form(signInHeading + emailAddress + next + '<button>Save</button>' + createAccount), "");
      check("newsletter heading is unrelated", form('<h2>Newsletter</h2>' + signInHeading + googleStep), "");
      check("registration form identifier blocks login", form(signInHeading + googleStep, 'id="signup"'), "");

      const stockHelp = '<a href="#" role="button">Show password</a><a href="/recover" role="button">Forgot your password?</a>';
      const stockCreate = '<a role="button" href="/join">Create an account</a>';
      check("iStock member or email sign in", form('<label>Email or Member name<input id="user"></label>' +
        labeled + stockHelp + login + stockCreate), "login user secret -");
      // A password ID ending in "password" and a name beginning with "new"
      // belong to separate attributes. Real reset cues within either still apply.
      const sessionUser = '<input type="text" id="new_session_username" name="new_session[username]" placeholder="Email or Member name">';
      const sessionPassword = '<input type="password" name="new_session[password]" id="new_session_password" placeholder="Password">';
      const session = (field, action = '<input type="submit" value="Sign in">') =>
        form(sessionUser + field + action, 'id="new_new_session" name="new_new_session"');
      check("iStock new session password", session(sessionPassword), "login new_session_username new_session_password -");
      check("new password in session name", session(sessionPassword.replace('[password]', '[new_password]')),
        "signup new_session_username - new_session_password");
      check("password confirmation in session ID", session(sessionPassword.replace('id="new_session_password"', 'id="password_confirmation"')),
        "signup new_session_username - password_confirmation");
      check("session password reset", session(sessionPassword.replace('placeholder="Password"', 'autocomplete="new-password"'),
        '<button>Reset password</button>'), "change new_session_username - new_session_password");
      const stockModal = fields => '<div role="dialog">' + form('<h1>Login or Signup</h1>' + fields +
        '<button type="button">Show password</button><a href="/recover">Forgot password?</a>' + logIn +
        '<button type="button">Log in with SSO</button>' + social + '<button type="button">Continue with Facebook</button>' +
        '<button type="button">Continue with Apple</button>' + stockCreate) + '</div>';
      const stockUser = '<input id="user" autocomplete="username" aria-label="Email or username">';
      check("Shutterstock mixed modal with explicit login", stockModal(stockUser + password), "login user secret -");
      check("Shutterstock mixed modal needs explicit password", stockModal(stockUser + plain), "");
      check("Shutterstock mixed modal leaves new password alone", stockModal(stockUser + fresh), "signup user - new");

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
      const show = '<button type="button">Show password</button>';
      const newHere = '<a href="/join" role="button">New here?</a>';
      const contact = '<a href="/support" role="button">Contact us</a>';
      const subscribe = '<a href="/news" role="button">Subscribe</a>';
      check("independent captions cannot form password new", form(email + plain + show + newHere + login), "login user secret -");
      check("secondary contact and newsletter links", form(email + plain + contact + login + subscribe), "login user secret -");
      check("newsletter link on username-only page", form(email + login + subscribe), "");
      check("contact link without primary login", form(email + plain + contact), "");
      check("marketing heading still blocks sign in", form('<h2>Subscribe</h2>' + email + password + login + contact), "");
      check("marketing submit still blocks sign in", form(email + password + login + '<button>Subscribe</button>'), "");
      check("new password heading still blocks sign in", form('<h2>New password</h2>' + email + password + show + login), "");
      const verify = '<input type="submit" value="Verify">';
      const named = '<label>Password<input type="password" autocomplete="off" name="password" id="pw"></label>';
      const anonymous = '<input type="password" autocomplete="off" aria-label="Password" id="pw">';
      check("label and password name on Verify step", form(named + verify), "password - pw -");
      check("repeated accessible name on Verify step", form(named.replace('name=', 'aria-label="Password" name=') +
        '<button aria-label="Verify">Verify</button>'), "password - pw -");
      check("label and fixed account on Submit step", form(fixed + anonymous + '<button>Submit</button>'), "password - pw - fixed=user");
      check("Verify needs more than a label", form(anonymous + verify), "");
      check("Verify needs a password caption", form('<input type="password" autocomplete="off" name="password">' + verify), "");
      check("Verify rejects competing submitters", form(named + verify + '<button>Save</button>'), "");
      check("Verify cannot imply a POST", '<form>' + named + verify + '</form>', "");
      check("Verify rejects code heading", form('<h2>Verification code</h2>' + named + verify), "");
      check("Verify rejects an additional code field", form(named + '<input autocomplete="one-time-code">' + verify), "");
      check("Verify rejects numeric entry", form(named.replace('name=', 'inputmode="numeric" name=') + verify), "");
      check("Verify rejects decimal entry", form(named.replace('name=', 'inputmode="decimal" name=') + verify), "");
      check("Verify rejects passcode identifiers", form(fixed + named.replace('name="password"', 'name="credentials.passcode"') + verify), "");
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
      const noForm = toggle => '<div>' + email + '<div>' + password + toggle + '</div>' +
        '<button type="button">Sign in</button></div>';
      check("password reveal in nested wrapper", noForm(show), "login user secret -");
      // The email stays in place when a password and a reveal control appear.
      // Continue remains outside the small wrapper around the password.
      const progressive = (actions, pair = email, secret = password) =>
        '<div><div>' + pair + '</div><div>' + secret +
        '<button type="button" aria-label="Show password" aria-pressed="false">◉</button></div>' +
        '<a href="/forgot">Forgot your password?</a>' + actions + '</div>';
      const proceed = '<button type="button"><span>Continue</span></button>';
      const ssoChoice = '<button type="button">Continue with SSO</button>';
      check("progressive email with nested reveal and Continue", progressive(proceed + ssoChoice), "login user secret -");
      const groupedPair = progressive(proceed + ssoChoice, explicitEmail)
        .replace('<div><div>', '<div><div><div>').replace(proceed, '</div>' + proceed);
      check("field group above the Continue row", groupedPair, "login user secret -");
      check("password reveal without a primary action", groupedPair.replace(proceed, ""),
        "username user - -,password - secret -");
      check("progressive email with named password", progressive(proceed, email,
        '<input type="password" id="secret" placeholder="Password">'), "login user secret -");
      for (const [label, actions] of [
        ["two Continue controls", proceed + proceed],
        ["provider only", ssoChoice],
        ["navigation action", '<nav>' + proceed + '</nav>'],
        ["external submit action", '<button formaction="https://other.invalid/">Continue</button>'],
        ["hidden primary", '<button hidden>Continue</button>' + ssoChoice]
      ]) {
        document.body.innerHTML = progressive(actions);
        total++;
        if (LatchForms.analyze(document).some(m => m.kind === "login")) failures.push("joined " + label);
      }
      for (const [label, markup] of [
        ["separate profile", progressive(proceed, '<section>' + explicitEmail + '</section>')],
        ["unrelated email form", progressive(proceed, form(email))],
        ["two emails", progressive(proceed, email + explicitEmail)],
        ["two passwords", progressive(proceed, email, password + password)],
        ["verification step", progressive(proceed, email,
            '<input type="password" autocomplete="one-time-code" aria-label="Verification code">')],
        ["reset step", progressive(proceed, email, fresh)],
        ["password outside view", progressive(proceed, email, '<div hidden>' + password + '</div>')],
        ["separate save action", progressive(proceed, '<div>' + email + '<button>Save</button></div>')]
      ]) {
        document.body.innerHTML = markup;
        total++;
        if (LatchForms.analyze(document).some(m => m.kind === "login")) failures.push("joined " + label);
      }
      check("password toggle with icon", noForm('<button type="button" aria-label="Hide password">◉</button>'), "login user secret -");
      check("hidden action cannot join fields around a toggle", noForm(show).replace('>Sign in', ' hidden>Sign in'),
        "password - secret -");
      check("navigation cannot join fields around a toggle", noForm(show).replace('<button type="button">Sign in</button>',
        '<nav><button type="button">Sign in</button></nav>'), "username user - -,password - secret -");
      check("unrelated nested control stays separate", noForm('<button type="button">Cancel</button>'),
        "username user - -,password - secret -");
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

      // Use real WebKit shadow trees so hit testing, form owners and ID references
      // are resolved at the same boundaries as on a component-based sign-in page.
      const attach = (host, html, mode = "open") => {
        const root = host.attachShadow({ mode });
        root.innerHTML = html;
        return root;
      };
      const nested = (name, html, expected, prepare = null) => check(name, '<div></div>', expected, () => {
        const outer = attach(document.body.firstElementChild, '<div></div>');
        const inner = attach(outer.firstElementChild, html);
        if (prepare) prepare(outer, inner);
      });
      const splitWidget = (title, want, change = () => {}) => check(title, '<form><descope-wc></descope-wc></form>', want, () => {
        const root = attach(document.querySelector('descope-wc'), '<descope-container>' +
          '<descope-email-field></descope-email-field><descope-password></descope-password>' +
          '<descope-tooltip><descope-button mode="primary">Continue</descope-button></descope-tooltip>' +
          '<descope-button mode="secondary">Continue with SSO</descope-button></descope-container>');
        const account = root.querySelector('descope-email-field');
        const secret = root.querySelector('descope-password');
        const action = root.querySelector('descope-button');
        attach(account, '<div><input type="text" autocomplete="username" name="email" id="user"></div>');
        attach(secret, '<div>' + password + '<span role="button" aria-label="Show password">◉</span></div>');
        attach(action, '<vaadin-button role="button"><slot></slot></vaadin-button>');
        change(root, account, secret, action);
      });
      splitWidget("component email step", "username user - -", (_,u,p) => p.hidden = true);
      splitWidget("component login with distinct open field roots", "login user secret -");
      splitWidget("component fields cannot use an external outer form", "", () => document.forms[0].action = "https://other.invalid");
      splitWidget("component fields cannot use a GET outer form", "", () => document.forms[0].method = "get");
      splitWidget("component requires one direct action", "", (_,u,p,a) => a.remove());
      splitWidget("component refuses other providers", "", (_,u,p,a) => a.textContent = "Continue with Google");
      splitWidget("two primary actions are ambiguous", "", (_,u,p,a) => a.after(a.cloneNode(true)));
      splitWidget("component fields cannot use link navigation", "", (_,u,p,a) => a.setAttribute("href", "/next"));
      splitWidget("component action must be visible", "", (_,u,p,a) => a.hidden = true);
      splitWidget("component new password is separate", "", (_,u,p) => p.shadowRoot.querySelector("input").autocomplete = "new-password");
      splitWidget("component password without visible identity", "", (_,u) => u.hidden = true);
      splitWidget("component button from another group stays separate", "", (root,u,p,a) => {
        const other = document.createElement("descope-container");
        root.append(other);
        other.append(a);
      });
      const component = form(email + password + login, 'id="signin" action="/session"');
      const overlay = '<div style="position:fixed;inset:0;z-index:10"></div>';
      nested("login in nested open roots", component, "login user secret -");
      nested("email step in nested open roots", form(email + next), "username user - -");
      nested("password step in nested open roots", form(password + login), "password - secret -");
      check("separate roots never pair a username with a different form's password",
        '<div></div><div></div>', "username user - -,password - secret -", () => {
          attach(document.body.firstElementChild, form(email + next, 'id="signin"'));
          attach(document.body.lastElementChild, form(password + login, 'id="signin"'));
        });
      check("a closed root hides even its open descendants", '<div></div>', "", () => {
        const closed = attach(document.body.firstElementChild, '<div></div>', "closed");
        attach(closed.firstElementChild, component);
      });
      nested("outer host is hidden", component, "", outer => outer.host.hidden = true);
      nested("ancestor outside the root is aria-hidden", component, "", outer => outer.host.setAttribute("aria-hidden", "true"));
      nested("nested host is inert", component, "", (_, inner) => inner.host.inert = true);
      nested("offscreen shadow form", component, "", outer => outer.host.style.cssText = "position:absolute;left:-9999px");
      nested("shadow form covered by the page", component, "", () => document.body.insertAdjacentHTML("beforeend", overlay));
      nested("shadow form covered within its parent root", component, "", outer => outer.firstElementChild.insertAdjacentHTML("afterend", overlay));
      nested("shadow form covered inside its own root", component + overlay, "");
      nested("unsafe shadow form destination", form(email + password + login, 'action="https://other.invalid/"'), "");
      nested("shadow form with an external submitter", component + '<button form="signin" formaction="https://other.invalid/">Submit</button>', "");
      nested("shadow form with an external GET override", component + '<input type="submit" form="signin" formmethod="get">', "");
      nested("shadow form with an external image submitter", component + '<input type="image" form="signin" formaction="https://other.invalid/">', "");
      nested("a submitter in a different root has no form owner", component, "login user secret -", outer => {
        outer.firstElementChild.insertAdjacentHTML("afterend", '<button form="signin" formaction="https://other.invalid/">Submit</button>');
      });
      nested("accessible OTP label is local to its root", form('<span id="caption">Security code</span>' +
        '<input type="password" aria-labelledby="caption">' + login), "", () => {
          document.body.insertAdjacentHTML("afterbegin", '<span id="caption">Password</span>');
        });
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
