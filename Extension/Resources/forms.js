(() => {
    "use strict";

    // Only classify visible controls. The extension decides what to offer for a
    // particular origin and account. Duplicate non-editable identifiers
    // are reconciled separately from the password control.
    const login = /\b(?:log ?in|log ?on|sign ?in|single sign on|sso|authenticate|enter (?:your )?password)\b/;
    const advance = /\b(?:next|continue|proceed)\b/;
    const registration = /\b(?:register|registration|sign ?up|create (?:your |an? )?account|join now)\b/;
    const change = /\b(?:change|update|reset|replace|choose|set|create) (?:your |a )?(?:new )?(?:password|passphrase)\b/;
    const recovery = /\bforgot(?:ten)? (?:your )?(?:password|user ?name)\b/;
    const unrelated = /\b(?:search|newsletter|subscribe|subscription|mailing list|promotions|marketing|contact us|checkout|billing|shipping|invite)\b/;
    const challenge = /\b(?:one ?time|otp|totp|2fa|mfa|captcha|pin|pass ?code|authenticator|(?:recovery|verification|security|authentication|access|backup|sms) code|enter (?:your )?code|cvv|cvc)\b/;
    const profile = /\b(?:first name|last name|given name|family name|address line[1-3]?|street address|city|postal code|zip code|card number)\b/;
    const identity = /\b(?:user ?(?:name|id)|email|e mail|identifier|login(?:fmt)?|account (?:name|id)|phone(?: number)?|mobile)\b/;
    const newSecret = /\b(?:new|confirm|confirmation|repeat|retype|verify) (?:your )?(?:password|passphrase)|\bpassword (?:again|confirmation|confirm|repeat|new)\b/;
    const oldSecret = /\b(?:old|current|previous) (?:password|passphrase)\b/;

    function words(...parts) {
        return parts.filter(Boolean).join(" ").replace(/([a-z])([A-Z])/g, "$1 $2")
            .toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
    }

    function labelText(element) {
        if (!element) return "";
        // A recovery link next to "Password" can live inside the same label.
        let text = element.textContent;
        for (const link of element.querySelectorAll("a, button[type=button], [role=button]")) {
            if (recovery.test(words(link.textContent))) text = text.replace(link.textContent, "");
        }
        return text;
    }

    function fieldLabel(input) {
        const labelledBy = (input.getAttribute("aria-labelledby") || "").split(/\s+/).filter(Boolean);
        return words(input.placeholder, input.getAttribute("aria-label"),
            ...labelledBy.map(id => labelText(input.ownerDocument.getElementById(id))),
            ...Array.from(input.labels || [], labelText));
    }

    function hints(input, caption = fieldLabel(input)) {
        return words(input.id, input.name, input.autocomplete, caption);
    }

    function identifiesUser(input, label) {
        return input.type === "email" || identity.test(label) || /^user$/i.test(input.name) || /^user$/i.test(input.id);
    }

    function visible(element) {
        if (element.closest("[hidden], [inert], [aria-hidden=true]")) return false;
        if (!element.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return false;
        const box = element.getBoundingClientRect();
        const doc = element.ownerDocument;
        const view = doc.defaultView;
        if (box.width < 12 || box.height < 8 || box.bottom <= 0 || box.top >= view.innerHeight ||
            box.right <= 0 || box.left >= view.innerWidth) return false;
        // Reject offscreen and completely covered controls, including decoys
        // behind overlays. A floating label can cover part of a real field.
        return [0.5, 0.25, 0.75].some(fraction => {
            const x = box.left + box.width * fraction, y = box.top + box.height / 2;
            const hit = doc.elementFromPoint(x, y);
            if (hit !== element && !element.contains(hit)) return false;
            if (view === view.top) return true;
            // A control may be visible inside its document but covered by
            // something in the containing page at the same screen position.
            const frame = view.frameElement;
            if (!frame || frame.contentDocument !== doc) return false;
            const outer = frame.getBoundingClientRect();
            return frame.ownerDocument.elementFromPoint(
                outer.left + frame.clientLeft + x, outer.top + frame.clientTop + y
            ) === frame;
        });
    }

    function scope(input) {
        if (input.form) return input.form;
        // Some sign-in pages replace the entire step and never use a form tag.
        const region = input.closest('[role=form], [role=dialog], dialog, section, main');
        if (region) return region;
        for (let node = input.parentElement; node; node = node.parentElement) {
            if (node.querySelector('button, [role=button], input[type=submit]')) return node;
        }
        return input.parentElement;
    }

    function safeDestination(form, hasPassword) {
        if (form.tagName !== "FORM") return true;
        const origin = form.ownerDocument.location.origin;
        const matches = address => {
            const url = new URL(address);
            return url.protocol === "https:" && url.origin === origin;
        };
        if (!matches(form.action)) return false;
        // Include external submitters and image inputs omitted by form.elements.
        for (const button of form.ownerDocument.querySelectorAll("[formaction], [formmethod]")) {
            if (button.form !== form || !["submit", "image"].includes(button.type)) continue;
            if (button.hasAttribute("formaction") && !matches(button.formAction)) return false;
            if (hasPassword && button.getAttribute("formmethod")?.toLowerCase() === "get") return false;
        }
        return !hasPassword || form.getAttribute("method")?.toLowerCase() !== "get";
    }

    // Describe a possible exception to the native extension. A page script
    // cannot grant it. Only an exact page/action pair approved in Latch works.
    function reviewablePost(form) {
        if (form.tagName !== "FORM" || form.method !== "post" || !form.hasAttribute("action") ||
            (form.target && form.target !== "_self")) return null;
        const doc = form.ownerDocument;
        const action = new URL(form.action);
        if (action.origin === doc.location.origin || action.protocol !== "https:" ||
            action.username || action.password || action.port || action.search || action.hash ||
            doc.location.port || doc.location.search || doc.location.hash) return null;
        if (doc.querySelector("base[target]")) return null;
        for (const el of doc.querySelectorAll("[formaction],[formmethod],[formtarget]")) {
            if (el.form === form) return null;
        }
        const submit = Array.from(form.elements).filter(el => el.type === "submit");
        if (submit.length !== 1 || !form.contains(submit[0]) || form.querySelector('input[type=image]')) return null;
        return action.href;
    }

    // A split sign-in page can render Next as a sibling of the form.
    // Require one local form, one nearby unowned action, and independent
    // sign-in evidence. Never borrow a button from elsewhere on the page.
    function adjacentAction(form) {
        if (form.tagName !== "FORM") return null;
        const parent = form.parentElement;
        if (!parent || parent.matches("html, body") || parent.querySelectorAll("form").length !== 1) return null;
        const hasPasswordStep = Boolean(form.querySelector('input[type=password]:not([autocomplete="new-password"])'));
        const hasLoginHeading = Array.from(parent.querySelectorAll("h1,h2,h3,[role=heading]"))
            .some(el => visible(el) && login.test(words(el.textContent)));
        if (!hasPasswordStep && !hasLoginHeading) return null;
        const buttons = Array.from(parent.querySelectorAll('button[type=button], [role=button]')).filter(btn => {
            if (btn.form || btn.hasAttribute("form") || btn.closest('form, a, nav, [role=navigation], [href]') || btn.hasAttribute("formaction") ||
                btn.hasAttribute("formmethod") || !visible(btn)) return false;
            const label = words(btn.textContent || btn.getAttribute("aria-label"));
            return /^(?:next|continue|proceed|log ?in|sign ?in)$/.test(label);
        });
        return buttons.length === 1 ? buttons[0] : null;
    }

    function context(form) {
        const selectors = 'legend, h1, h2, h3, [role=heading], button, [role=button], input[type=submit]';
        const headings = [form.id, form.getAttribute("name"), form.getAttribute("aria-label")];
        const submit = [];
        const secondary = [];
        const elements = new Set(form.querySelectorAll(selectors));
        if (form.tagName === "FORM") {
            for (const control of form.elements) {
                if (control.type === "submit") elements.add(control);
            }
        }
        for (const element of elements) {
            if (!visible(element)) continue;
            if (element.form && element.form !== form && form.tagName === "FORM") continue;
            const submitInput = element.tagName === "INPUT" && element.type === "submit";
            const text = words(element.getAttribute("aria-label"),
                submitInput ? element.getAttribute("value") : element.textContent);
            // Alternative methods can be implemented as submitters on the
            // password form. They aren't the primary password action.
            if (/^(?:continue with|use|try|send|sign in with|log in with)\b/.test(text) &&
                challenge.test(text) && form.querySelector('input[type=password][autocomplete~="current-password"]')) continue;
            if (element.type === "submit") submit.push(text);
            else if (element.matches("button, [role=button]")) secondary.push(text);
            else headings.push(text);
        }
        // A sign-in form can also offer recovery, registration or another
        // verification method. Never discard a heading or a submit action.
        const adjacent = !submit.length && !secondary.some(t => advance.test(t) || login.test(t))
            ? adjacentAction(form) : null;
        if (adjacent) secondary.push(words(adjacent.textContent || adjacent.getAttribute("aria-label")));
        const actions = submit.length ? submit : secondary;
        const advances = actions.some(text => advance.test(text));
        const signingIn = actions.some(text => login.test(text));
        const captions = secondary.filter(text => {
            if ((advances || signingIn) && recovery.test(text)) return false;
            if (submit.length && signingIn && registration.test(text)) return false;
            if (submit.length && signingIn && challenge.test(text) && /\b(?:use|try|instead)\b/.test(text)) return false;
            return true;
        });
        const mixedHeading = headings.slice(3).some(h => login.test(h) && registration.test(h));
        const explicitLogin = mixedHeading && submit.length === 1 && signingIn &&
            !registration.test(submit[0]) && !registration.test(words(...headings.slice(0,3)));
        return { purpose: words(...headings, ...submit, ...captions), advances, adjacent, explicitLogin };
    }

    function fixedIdentities(form, editable) {
        // A second step may name a specific account in a disabled, read-only
        // or hidden username field. It can constrain a match but is never filled.
        const fields = form.tagName === "FORM" ? form.elements : form.querySelectorAll("input");
        return Array.from(fields).filter(input => {
            if (input.tagName !== "INPUT" || editable.includes(input) || scope(input) !== form) return false;
            if (!["email", "text", "tel", "hidden"].includes(input.type)) return false;
            const label = hints(input);
            if (challenge.test(label) || /\b(?:password|passphrase|token|csrf|remember|redirect|return|callback|provider|method|session|flow|state|url|nonce|tenant)\b/.test(label)) return false;
            return identifiesUser(input, label);
        });
    }

    function classify(form, inputs, includeReviewable) {
        const secrets = inputs.filter(input => input.type === "password");
        let destination = null;
        if (secrets.length > 3) return null;
        if (!safeDestination(form, secrets.length > 0)) {
            if (!includeReviewable || secrets.length !== 1 || !(destination = reviewablePost(form))) return null;
        }
        const { purpose, advances, adjacent, explicitLogin } = context(form);
        if (unrelated.test(purpose) || recovery.test(purpose) || form.closest('[role=search], search')) return null;

        const users = [];
        const current = [];
        const fresh = [];
        const unspecified = [];
        for (const input of inputs) {
            const tokens = input.autocomplete.toLowerCase().split(/\s+/);
            const caption = fieldLabel(input);
            const label = hints(input, caption);
            // Some SSO forms use a generic machine name such as "passcode"
            // for both password and MFA screens. Require independent evidence
            // before treating one of those controls as a password.
            const labeledPassword = input.type === "password" && /\bpassword\b/.test(caption) &&
                !challenge.test(caption) && (tokens.includes("current-password") || input.name === "credentials.passcode");
            const challengeHints = labeledPassword ? label.replace(/\bpasscode\b/g, "") : label;
            if (tokens.includes("one-time-code") || challenge.test(challengeHints) ||
                (input.type === "password" && (input.inputMode === "numeric" || /\bcode\b/.test(challengeHints)))) {
                if (input.type === "password") return null;
                continue;
            }
            if (unrelated.test(label) || recovery.test(label) || profile.test(label)) return null;
            if (input.type === "password") {
                if (tokens.includes("new-password") || newSecret.test(label)) fresh.push(input);
                else if (tokens.includes("current-password") || oldSecret.test(label)) current.push(input);
                else unspecified.push(input);
            } else if (identifiesUser(input, label)) {
                users.push(input);
            }
        }
        if (users.length > 1 || current.length > 1) return null;
        const username = users[0] || null;
        if (destination && (!username || fresh.length || registration.test(purpose) || change.test(purpose))) return null;
        const fixed = !username && secrets.length ? fixedIdentities(form, inputs) : [];
        // A form can repeat an identifier in readonly and hidden controls.
        // Only distinct, nonempty identities conflict. Re-evaluate this on
        // each scan, including the final scan immediately before insertion.
        let accountHint = fixed[0] || null;
        if (fixed.length > 1) {
            const populated = fixed.filter(input => input.value.trim());
            if (new Set(populated.map(input => input.value.trim())).size > 1) return null;
            accountHint = populated[0] || null;
        }
        const result = (kind, password = null, newPassword = null) =>
            ({ form, username, accountHint, password, newPassword, kind, adjacent, destination,
               source: destination ? form.ownerDocument.location.href : null });
        if (!secrets.length) {
            if (!username || registration.test(purpose) || change.test(purpose) || challenge.test(purpose)) return null;
            const namedUser = username.autocomplete.split(/\s+/).includes("username");
            return login.test(purpose) || advance.test(purpose) || namedUser ? result("username") : null;
        }
        if (current.length && fresh.length && !unspecified.length) return result("change", current[0], fresh[0]);
        if (current.length && secrets.length !== 1) return null;
        if (fresh.length) {
            if (unspecified.length === 1 && fresh.length === 1 && registration.test(purpose) &&
                !login.test(purpose) && unspecified[0] === secrets[0]) {
                return result("signup", null, unspecified[0]);
            }
            if (unspecified.length || fresh.length > 2) return null;
            return result(change.test(purpose) ? "change" : "signup", null, fresh[0]);
        }
        if (secrets.length !== 1 || challenge.test(purpose)) return null;
        const password = secrets[0];
        if (change.test(purpose) || newSecret.test(purpose)) return null;
        if (registration.test(purpose)) {
            // A shared sign-in/sign-up heading can accompany a login-only form.
            // Require both autocomplete signals and exactly one login submit.
            if (explicitLogin && username?.autocomplete.split(/\s+/).includes("username") &&
                password.autocomplete.split(/\s+/).includes("current-password")) {
                return result("login", password);
            }
            return current.length || login.test(purpose) ? null : result("signup", null, password);
        }
        if (!current.length && !username && !login.test(purpose)) {
            // A generic Continue button is insufficient on its own. Require
            // either the account from the previous step or a named password.
            if (!advances || (!accountHint && !/\b(?:password|passwd|pwd|passphrase)\b/.test(hints(password)))) return null;
        }
        return result(username ? "login" : "password", password);
    }

    function matchesIn(doc, includeReviewable) {
        const groups = new Map();
        for (const input of doc.querySelectorAll("input")) {
            if (!["text", "email", "tel", "password"].includes(input.type)) continue;
            if (input.matches(":disabled, [aria-disabled=true], [aria-readonly=true]") || input.readOnly || !visible(input)) continue;
            const form = scope(input);
            if (!form) continue;
            if (!groups.has(form)) groups.set(form, []);
            groups.get(form).push(input);
        }
        const matches = [];
        for (const [form, inputs] of groups) {
            try {
                const match = classify(form, inputs, includeReviewable);
                if (match) matches.push(match);
            } catch {
                // Malformed URLs and form controls shadowing native properties
                // must never cause the remaining page to inherit this form.
            }
        }
        return matches;
    }

    // The top-level content script remains the only caller of the native
    // extension. A saved www alias never grants access to a child origin.
    function popupDocument(frame) {
        try {
            if (!frame.isConnected || !frame.hasAttribute("src") ||
                frame.matches("[sandbox], [srcdoc], [credentialless]")) return null;
            const doc = frame.contentDocument;
            if (!doc || doc.defaultView?.frameElement !== frame) return null;
            const parent = frame.ownerDocument;
            for (const url of [new URL(frame.src), new URL(doc.URL)]) {
                if (url.protocol !== "https:" || url.origin !== parent.location.origin ||
                    url.username || url.password) return null;
            }
            // Wait for scrolling, scaling and entrance animations to settle
            // before mapping child coordinates into the main viewport.
            const box = frame.getBoundingClientRect();
            if (Math.abs(box.width - frame.offsetWidth) > 1 || Math.abs(box.height - frame.offsetHeight) > 1) return null;
            for (let el = frame; el; el = el.parentElement) {
                const style = parent.defaultView.getComputedStyle(el);
                if (Number(style.opacity) < 0.95 || style.rotate !== "none" || style.scale !== "none") return null;
                if (style.transform !== "none") {
                    const t = new DOMMatrixReadOnly(style.transform);
                    if (!t.is2D || t.a !== 1 || t.d !== 1 || t.b || t.c) return null;
                }
            }
            return doc;
        } catch { return null; } // Navigation can detach a frame during inspection.
    }

    function analyze(doc, includeReviewable = false, observePopup = null) {
        if (!doc.defaultView || doc.defaultView !== doc.defaultView.top || doc.location.protocol !== "https:") return [];
        const dialog = 'dialog[open], [role="dialog"], [aria-modal="true"]';
        const frames = Array.from(doc.querySelectorAll(`:is(${dialog}) iframe`)).filter(visible);
        const top = matchesIn(doc, includeReviewable);
        // Keep a normal sign-in dialog working when it embeds an unrelated
        // widget. Never use the login underneath a popup as a fallback.
        const local = frames.length ? top.filter(model => {
            const field = model.username || model.password || model.newPassword;
            const parent = field?.closest(dialog);
            return parent && frames.every(frame => frame.closest(dialog) === parent);
        }) : top;
        if (!frames.length || local.length) {
            observePopup?.(null);
            return local;
        }
        const child = frames.length === 1 ? popupDocument(frames[0]) : null;
        observePopup?.(child);
        if (!child) return [];
        // A popup must have one unambiguous, same-origin login. Never offer
        // a cross-site form exception, signup or password-only step in a frame.
        const matches = matchesIn(child, false);
        if (matches.length !== 1) return [];
        const [model] = matches;
        const { form, username, password } = model;
        if (model.kind !== "login" || form.tagName !== "FORM" ||
            !username.autocomplete.split(/\s+/).includes("username") ||
            !password.autocomplete.split(/\s+/).includes("current-password") ||
            (form.target && form.target !== "_self") || child.querySelector("base[target]") ||
            Array.from(child.querySelectorAll("[formtarget]")).some(el => el.form === form)) return [];
        return [{ ...model, frame: frames[0], frameDocument: child, action: form.action }];
    }

    globalThis.LatchForms = Object.freeze({ analyze });
})();
