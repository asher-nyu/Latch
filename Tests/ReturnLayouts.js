// Synthetic sign-in pages. Each visit owns its DOM, event handlers and account state.
globalThis.makeFixture = (key, user, secret) => {
    "use strict";
    if (!user || !secret) throw new Error("A synthetic login is required");
    const host = document.createElement("div");
    let root = key === "doxy" ? host.attachShadow({mode: "open"}) : host;
    let state, submittedEmail, nativeSubmit = false;
    const view = {
        get email() { return (root.querySelector("descope-email-field")?.shadowRoot ?? root).querySelector("[data-email]"); },
        get password() { return (root.querySelector("descope-password")?.shadowRoot ?? root).querySelector("[data-password]"); },
        get action() {
            return root.querySelector("descope-button[mode=primary]")?.shadowRoot.querySelector("vaadin-button")
                ?? root.querySelector("[data-action]");
        },
        get state() { return state; }
    };
    function show(step, markup) {
        state = step;
        root.innerHTML = markup;
    }

    const email = '<input data-email type="email" autocomplete="username" placeholder="Email address">';
    const password = '<input data-password type="password" autocomplete="current-password" placeholder="Password">';
    const next = '<button data-action type="button"><span>Next</span></button>';
    const provider = '<button type="button">Sign in with Google</button>';
    switch (key) {
    case "surveymonkey":
        nativeSubmit = true;
        show("email", `<h1>Log in</h1><form>
            <label for="username">Email</label>
            <input data-email id="username" name="username" autocomplete="username" type="email">
            <button data-action type="submit">Next</button>
        </form>`);
        break;
    case "doxy":
        show("email", `<form method="post">
            <h1>Sign in</h1>
            ${email}
            <input data-password hidden type="password" autocomplete="current-password">
            <button data-action type="submit">Continue</button>
            ${provider}
        </form>`);
        break;
    case "elementor": {
        // Both controls and the slotted Continue label belong to different open trees.
        function shadow(element, html) {
            const tree = element.attachShadow({mode: "open"});
            tree.innerHTML = html;
            return tree;
        }
        host.innerHTML = '<form><descope-wc></descope-wc></form>';
        root = shadow(host.querySelector("descope-wc"), "");
        show("email", `<div id="root"><div id="content-root">
            <descope-container data-editor-type="container" id="ROOT">
                <descope-email-field name="email"></descope-email-field>
                <descope-password name="password" autocomplete="current-password" type="password" hidden></descope-password>
                <descope-tooltip><descope-button mode="primary" data-type="button" formnovalidate="false" auto-submit="false">Continue</descope-button></descope-tooltip>
                <descope-tooltip><descope-button mode="secondary" data-type="button">Continue with SSO</descope-button></descope-tooltip>
            </descope-container>
        </div></div>`);
        shadow(root.querySelector("descope-container"), "<slot></slot>");
        const emailRoot = shadow(root.querySelector("descope-email-field"), `<vaadin-email-field>
            <input data-email slot="input" type="text" name="email" autocomplete="username" placeholder="Email">
        </vaadin-email-field>`);
        shadow(emailRoot.querySelector("vaadin-email-field"), '<slot name="input"></slot>');
        const passwordRoot = shadow(root.querySelector("descope-password"), `<vaadin-password-field>
            <input data-password type="password" slot="input" autocomplete="current-password" name="password">
            <vaadin-password-field-button role="button" aria-label="Show password" slot="reveal">◉</vaadin-password-field-button>
        </vaadin-password-field>`);
        shadow(passwordRoot.querySelector("vaadin-password-field"), '<slot name="input"></slot><slot name="reveal"></slot>');
        for (const tooltip of root.querySelectorAll("descope-tooltip")) {
            shadow(tooltip, "<slot></slot>");
            const button = tooltip.querySelector("descope-button");
            const tree = shadow(button, `<vaadin-button role="button" data-type="button" mode="${button.getAttribute("mode")}"><slot></slot></vaadin-button>`);
            shadow(tree.querySelector("vaadin-button"), "<slot></slot>");
        }
        break;
    }
    case "cloud":
    case "business":
        show("email", `<main>
            <h1>Sign in</h1>
            <p>${key === "cloud" ? "Google Cloud" : "Google Business"}</p>
            <div><section>
                <input data-email id="identifierId" name="identifier" type="text"
                    autocomplete="username webauthn" aria-label="Email or phone">
                <input data-password hidden type="password" name="hiddenPassword" aria-hidden="true">
                <button type="button">Forgot email?</button>
            </section></div>
            <div><button type="button">Create account</button> ${next}</div>
        </main>`);
        break;
    case "istock":
        show("login", `<form method="post" id="new_new_session" name="new_new_session">
            <input data-email type="text" id="new_session_username" name="new_session[username]"
                placeholder="Email or Member name">
            <input data-password type="password" id="new_session_password" name="new_session[password]"
                placeholder="Password">
            <button type="button">Show password</button>
            <button type="button">Forgot your password?</button>
            <input data-action type="submit" value="Sign in">
        </form>`);
        break;
    case "shutterstock":
        // Standalone accounts page, without an embedded dialog or frame.
        show("login", `<form method="post">
            <h1>Log in</h1>
            <input data-email autocomplete="username" aria-label="Email or username">
            ${password}
            <button type="button">Show password</button>
            <button type="button">Forgot password?</button>
            <button data-action type="submit">Log in</button>
            <p><button type="button">Log in with SSO</button> ${provider}</p>
        </form>`);
        break;
    case "shutterstock-username":
    case "shutterstock-home":
    case "shutterstock-email":
        // The page accepts a member name in its email input. Let WebKit
        // dispatch the real submit event, including when typeMismatch is true.
        nativeSubmit = true;
        show("login", `<main>
            <h1>Log in</h1>
            <form novalidate data-test-id="login-form">
                <input data-email type="email" autocomplete="username" name="username" placeholder="Email or username">
                <input data-password type="password" name="password" placeholder="Password">
                <span><button data-action type="submit" data-test-id="login-form-submit-button"><span>Log in</span></button></span>
            </form>
            <button type="button">Log in with SSO</button> ${provider}
        </main>`);
        break;
    default:
        throw new Error("Unknown sign-in layout");
    }

    function reject() {
        show("error", '<p role="alert">Sign in failed</p>');
    }
    root.addEventListener("submit", event => event.preventDefault());
    root.addEventListener(nativeSubmit ? "submit" : "click", event => {
        if (nativeSubmit ? event.submitter !== view.action : !event.composedPath().includes(view.action)) return;
        event.preventDefault();
        if (!event.isTrusted) return;
        if (state === "email") {
            submittedEmail = view.email.value;
            if (submittedEmail !== user) return reject();
            if (key === "surveymonkey") {
                // Only the hidden account survives. The form itself has no heading
                // and its sole submit button cannot receive hits until an input event.
                show("password", `<h1>Enter password</h1><form>
                    <input data-email type="hidden" id="username" name="username" autocomplete="username">
                    <label for="password">Enter a password</label>
                    <input data-password type="password" id="password" role="textbox">
                    <div><button data-action type="submit" disabled style="pointer-events:none;opacity:.4">Log in</button></div>
                </form>`);
                view.email.value = submittedEmail;
                view.password.addEventListener("input", () => {
                    view.action.disabled = !view.password.value;
                    view.action.style.pointerEvents = view.action.disabled ? "none" : "auto";
                    view.action.style.opacity = view.action.disabled ? ".4" : "1";
                });
            } else if (key === "doxy") {
                state = "login";
                view.password.hidden = false;
                view.action.textContent = "Sign in";
            } else if (key === "elementor") {
                state = "login";
                root.querySelector("descope-password").hidden = false;
            } else {
                show("password", `<main>
                    <h1>Enter your password</h1>
                    <section>${password}<button type="button">Forgot password?</button></section>
                    <div>${next}</div>
                </main>`);
            }
            return;
        }
        if ((view.email?.value ?? submittedEmail) !== user || view.password.value !== secret) return reject();
        if (key === "elementor") {
            // This fixture stops at the challenge. Only the password was accepted.
            const boxes = Array.from({length: 6}, (_, i) =>
                `<input data-challenge type="text" inputmode="numeric" maxlength="1" size="1"
                    placeholder=" " autocomplete="one-time-code" aria-label="Verification code digit ${i + 1}">`).join("");
            show("mfa", `<main><h4>Let's verify your account</h4>${boxes}</main>`);
        } else if (key === "business") {
            show("mfa", `<main>
                <h1>Two-step verification</h1>
                <input data-challenge type="text" placeholder=" " autocomplete="one-time-code" aria-label="Verification code">
            </main>`);
        } else {
            show("accepted", "<main>Signed in</main>");
        }
    });
    globalThis.fixture = view;
    document.body.replaceChildren(host);
};
void 0;
