(() => {
    "use strict";

    // Only classify visible controls. The extension decides what to offer for a
    // particular origin and account. Duplicate non-editable identifiers
    // are reconciled separately from the password control.
    const login = /\b(?:log ?in|log ?on|sign ?in|single sign on|sso|authenticate|enter (?:your )?password)\b/;
    const advance = /\b(?:next|continue|proceed)\b/;
    const registration = /\b(?:register|registration|sign ?up|create (?:your |an? )?account|join now)\b/;
    const change = /\b(?:change|update|reset|replace|choose|set|create) (?:your |a )?(?:new )?(?:password|passphrase)\b/;
    const recovery = /\bforgot(?:ten)? (?:your )?(?:password|user ?name|e ?mail)\b/;
    const unrelated = /\b(?:search|newsletter|subscribe|subscription|mailing list|promotions|marketing|contact us|checkout|billing|shipping|invite)\b/;
    const challenge = /\b(?:one ?time|otp|totp|2fa|mfa|captcha|pin|pass ?code|authenticator|(?:recovery|verification|security|authentication|access|backup|sms) code|enter (?:your )?code|cvv|cvc)\b/;
    const profile = /\b(?:first name|last name|given name|family name|address line[1-3]?|street address|city|postal code|zip code|card number)\b/;
    const identity = /\b(?:user ?(?:name|id)|email|e mail|identifier|login(?:fmt)?|account (?:name|id)|phone(?: number)?|mobile)\b/;
    const newSecret = /\b(?:new|confirm|confirmation|repeat|retype|verify) (?:your )?(?:password|passphrase)|\bpassword (?:again|confirmation|confirm|repeat|new)\b/;
    const oldSecret = /\b(?:old|current|previous) (?:password|passphrase)\b/;
    const provider = /\b(?:(?:continue|sign ?in|log ?in) (?:with|using|via) (?!password\b)|sso\b|single sign on\b)/;
    const reveal = /^(?:show|hide|reveal|toggle) (?:your )?password(?: visibility)?$/;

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
            ...labelledBy.map(id => labelText(input.getRootNode().getElementById(id))),
            ...Array.from(input.labels || [], labelText));
    }

    function hints(input, caption = fieldLabel(input)) {
        return words(input.id, input.name, input.autocomplete, caption);
    }

    function identifiesUser(input, label) {
        return input.type === "email" || identity.test(label) || /^user$/i.test(input.name) || /^user$/i.test(input.id);
    }

    // Standard DOM queries stop at component boundaries. Visit only open
    // trees. Grouping inputs, labels and form owners stays local to each tree.
    function openTrees(scope) {
        const trees = [scope];
        for (const tree of trees) {
            for (const node of tree.querySelectorAll("*")) {
                const root = node.shadowRoot;
                if (root?.host === node) trees.push(root);
            }
        }
        return trees;
    }

    function shadowHost(node) {
        const root = node.getRootNode();
        return root.nodeType === 11 ? root.host : null;
    }

    function acrossHosts(element, selector) {
        for (let node = element; node; node = shadowHost(node)) {
            const found = node.closest(selector);
            if (found) return found;
        }
        return null;
    }

    // WebKit retargets hit tests to the shadow host. Require a clear path at
    // every level so an overlay inside or outside the component still wins.
    function exposed(element, x, y) {
        let target = element;
        while (target) {
            const root = target.getRootNode();
            const hit = root.elementFromPoint?.(x, y);
            if (hit !== target && !(target === element && hit && element.contains(hit))) return false;
            if (root === element.ownerDocument) return true;
            if (!root.host || root.host.shadowRoot !== root) return false;
            target = root.host;
        }
        return false;
    }

    function visible(element, inactiveCaption = false) {
        if (acrossHosts(element, "[hidden], [inert], [aria-hidden=true]")) return false;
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
            if (!exposed(element, x, y)) {
                // A disabled submit button can use pointer-events:none. Only
                // its own wrapper may receive the hit, never an overlay. This
                // exception is for reading a caption, never for an input.
                if (!inactiveCaption || element.getRootNode().elementFromPoint?.(x, y) !== element.parentElement)
                    return false;
            }
            // An isolated account frame can hit-test its own inputs only.
            // Its parent separately tests the corresponding points before
            // the native extension may release a result.
            if (view === view.top || (view === window && accountFrame())) return true;
            // A control may be visible inside its document but covered by
            // something in the containing page at the same screen position.
            const frame = view.frameElement;
            if (!frame || frame.contentDocument !== doc) return false;
            const outer = frame.getBoundingClientRect();
            return exposed(frame,
                outer.left + frame.clientLeft + x, outer.top + frame.clientTop + y
            );
        });
    }

    function buttonCaption(button) {
        const label = button.matches("input[type=submit]") ? button.getAttribute("value") : button.textContent;
        return words(button.getAttribute("aria-label") || label?.trim() || button.getAttribute("title"));
    }

    // A reveal button can make the password wrapper look like an
    // independent form. A generic Continue belongs to both fields only
    // when a single, unowned sign-in pair shares that action.
    function continuesPair(node, input, buttons) {
        const actions = Array.from(buttons).filter(el =>
            /^(?:next|continue|proceed)$/.test(buttonCaption(el)) && visible(el));
        if (!actions.length) return null;
        const [action] = actions;
        if (actions.length !== 1 || action.form ||
            action.matches("[form],[formaction],[formmethod],[formtarget],:disabled,[aria-disabled=true]") ||
            action.closest("a, nav, [role=navigation], [href]")) return false;
        const fields = Array.from(node.querySelectorAll("input")).filter(el =>
            ["text", "email", "tel", "password"].includes(el.type) && visible(el));
        const [identifier, password] = fields;
        if (fields.length !== 2 || !fields.includes(input) || identifier.type === "password" ||
            password.type !== "password" || !identifiesUser(identifier, hints(identifier))) return false;
        for (const field of fields) {
            if (field.form || field.readOnly || field.matches("[form],:disabled,[aria-disabled=true],[aria-readonly=true]") ||
                field.closest('[role=form], [role=dialog], dialog, section, main, nav, [role=navigation]')) return false;
            // Don't join independent sections that each have their own controls.
            for (let parent = field.parentElement; parent && parent !== node; parent = parent.parentElement) {
                if (Array.from(parent.querySelectorAll('button, [role=button], input[type=submit]'))
                    .some(el => !reveal.test(buttonCaption(el)))) return false;
            }
        }
        return password.autocomplete.split(/\s+/).includes("current-password") ||
            (/\bpassword\b/.test(fieldLabel(password)) &&
             Array.from(node.querySelectorAll("a")).some(link => recovery.test(words(link.textContent)) && visible(link)));
    }

    function scope(input) {
        if (input.form) return input.form;
        // Some sign-in pages replace the entire step and never use a form tag.
        const region = input.closest('[role=form], [role=dialog], dialog, section, main');
        if (region) return region;
        let wrapper = null;
        for (let node = input.parentElement; node; node = node.parentElement) {
            const buttons = node.querySelectorAll('button, [role=button], input[type=submit]');
            if (!buttons.length) continue;
            // Look past a nested reveal button only for a local, unowned
            // sign-in action. Stay inside the nearest ordinary wrapper.
            if (!wrapper) {
                if (buttons.length !== 1 || buttons[0].form || !reveal.test(buttonCaption(buttons[0])) ||
                    (input.type !== "password" && !node.querySelector('input[type=password]'))) return node;
                wrapper = node;
            } else {
                if (node.matches("body, html") || node.querySelector("form")) break;
                if (input.type === "password" && Array.from(buttons).some(el => !el.form && !el.matches("[form], [formaction], [formmethod]") &&
                    !el.closest("a, nav, [role=navigation], [href]") &&
                    /^(?:sign ?in|log ?in|log ?on)$/.test(buttonCaption(el)) && visible(el))) return node;
                const pair = continuesPair(node, input, buttons);
                if (pair !== null) return pair ? node : wrapper;
            }
        }
        return wrapper || input.parentElement;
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
        for (const button of form.getRootNode().querySelectorAll("[formaction], [formmethod]")) {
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
        for (const el of form.getRootNode().querySelectorAll("[formaction],[formmethod],[formtarget]")) {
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
        // Some identifier screens have no form at all. The account field and
        // recovery button are inside a section, but Next is in the main footer.
        const section = form.tagName === "SECTION";
        if (!section && form.tagName !== "FORM") return null;
        const parent = section ? form.closest("main") : form.parentElement;
        if (!parent || parent.matches("html, body") ||
            parent.querySelectorAll("form").length !== (section ? 0 : 1)) return null;
        if (section) {
            const fields = Array.from(parent.querySelectorAll("input")).filter(el =>
                ["text", "tel", "email", "password"].includes(el.type) && visible(el));
            if (fields.length !== 1 || !form.contains(fields[0]) || fields[0].form ||
                !fields[0].matches('[autocomplete~="username"],[autocomplete~="current-password"]')) return null;
            if (Array.from(parent.querySelectorAll("h1,h2,h3,[role=heading]")).some(el =>
                visible(el) && [registration, change, recovery, unrelated, challenge].some(re => re.test(words(el.textContent))))) return null;
        }
        const hasPasswordStep = Boolean(form.querySelector('input[type=password]:not([autocomplete="new-password"])'));
        const hasLoginHeading = Array.from(parent.querySelectorAll("h1,h2,h3,[role=heading]"))
            .some(el => visible(el) && login.test(words(el.textContent)));
        if (!hasPasswordStep && !hasLoginHeading) return null;
        const selector = section ? 'button, [role=button]' : 'button[type=button], [role=button]';
        const buttons = Array.from(parent.querySelectorAll(selector)).filter(btn => {
            if (section && (form.contains(btn) || btn.closest("section, [role=dialog], dialog, [role=form]"))) return false;
            if (btn.form || btn.hasAttribute("form") || btn.closest('form, a, nav, [role=navigation], [href]') || btn.hasAttribute("formaction") ||
                btn.hasAttribute("formmethod") || !visible(btn)) return false;
            const label = words(btn.textContent || btn.getAttribute("aria-label"));
            return /^(?:next|continue|proceed|log ?in|sign ?in)$/.test(label);
        });
        return buttons.length === 1 ? buttons[0] : null;
    }

    function context(form, hasLocalPassword, identifier) {
        const selectors = 'legend, h1, h2, h3, [role=heading], button, [role=button], input[type=submit]';
        const metadata = words(form.id, form.getAttribute("name"), form.getAttribute("aria-label"));
        const headings = [];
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
            const aria = words(element.getAttribute("aria-label"));
            const caption = words(submitInput ? element.getAttribute("value") : element.textContent);
            const text = aria === caption ? caption : words(aria, caption);
            // Alternative methods can be implemented as submitters on the
            // password form. They aren't the primary password action.
            if (/^(?:continue with|use|try|send|sign in with|log in with)\b/.test(text) &&
                challenge.test(text) && form.querySelector('input[type=password][autocomplete~="current-password"]')) continue;
            if (element.type === "submit" && !(form.tagName === "SECTION" && !element.form)) submit.push(text);
            else if (element.matches("button, [role=button]")) secondary.push({ text, link: element.matches("a[href]") });
            else headings.push(text);
        }
        // A sign-in form can also offer recovery, registration or another
        // verification method. Never discard a heading or a submit action.
        const adjacent = !submit.length && !secondary.some(({ text }) => advance.test(text) || login.test(text))
            ? adjacentAction(form) : null;
        if (adjacent) secondary.push({ text: words(adjacent.textContent || adjacent.getAttribute("aria-label")) });
        const actions = submit.length ? submit : secondary.map(action => action.text);
        const advances = actions.some(text => advance.test(text));
        const signingIn = actions.some(text => login.test(text));
        // Provider submitters don't establish a password login. Keep their
        // captions in the safety checks and never discount registration.
        const primary = submit.filter(text => !provider.test(text) || registration.test(text));
        const passwordLogin = primary.length === 1 && login.test(primary[0]) && !registration.test(primary[0]);
        // A username step can include a Create account menu. Require one
        // direct action plus independent evidence of an existing account.
        const direct = /^(?:next|continue|proceed|sign ?in|log ?in)$/;
        const advancesUser = identifier && (submit.length
            ? primary.length === 1 && direct.test(primary[0])
            : secondary.filter(action => !action.link && direct.test(action.text)).length === 1) &&
            ([metadata, ...headings].some(text => login.test(text) && !provider.test(text)) ||
                (identifier.autocomplete.split(/\s+/).includes("username") &&
                 secondary.some(action => recovery.test(action.text))));
        const captions = secondary.filter(({ text, link }) => {
            if (link && hasLocalPassword && passwordLogin && /^(?:contact us|subscribe)$/.test(text)) return false;
            if ((advances || signingIn) && recovery.test(text)) return false;
            if (passwordLogin && registration.test(text)) return false;
            if (advancesUser && /^create (?:an? )?account$/.test(text)) return false;
            if (submit.length && signingIn && challenge.test(text) && /\b(?:use|try|instead)\b/.test(text)) return false;
            return true;
        }).map(action => action.text);
        const registrationHeadings = headings.filter(h => registration.test(h));
        const mixedHeading = registrationHeadings.length === 1 && login.test(registrationHeadings[0]);
        const explicitLogin = mixedHeading && passwordLogin && !registration.test(metadata);
        const verifies = submit.length === 1 && /^(?:verify|submit)$/.test(submit[0]);
        // Keep phrase matching within one caption. "Show password" followed
        // by "New here?" must not produce a new-password signal.
        const purpose = [metadata, ...headings, ...submit, ...captions].join("\n");
        // A neutral id/name (for example "step") isn't a competing caption.
        // Still check those attributes in purpose for recovery, OTP and other exclusions.
        const noCaption = !words(form.getAttribute("aria-label")) && !headings.length &&
            !submit.length && !secondary.length;
        return { purpose, advances, adjacent, explicitLogin, verifies, noCaption };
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

    function waitingForPassword(form, password, account) {
        if (form.tagName !== "FORM" || !account?.value.trim() || account.type !== "hidden" ||
            !account.autocomplete.split(/\s+/).includes("username") ||
            !/\bpassword\b/.test(words(password.id, password.name)) ||
            !/\bpassword\b/.test(fieldLabel(password))) return false;
        const actions = Array.from(form.elements).filter(control => control.type === "submit");
        const [button] = actions;
        return actions.length === 1 && button.tagName === "BUTTON" && button.disabled &&
            form.contains(button) && /^(?:log in|sign in)$/.test(buttonCaption(button)) &&
            getComputedStyle(button).pointerEvents === "none" && visible(button, true);
    }

    function classify(form, inputs, includeReviewable) {
        const secrets = inputs.filter(input => input.type === "password");
        let destination = null;
        if (secrets.length > 3) return null;
        if (!safeDestination(form, secrets.length > 0)) {
            if (!includeReviewable || secrets.length !== 1 || !(destination = reviewablePost(form))) return null;
        }
        const identifier = !secrets.length && inputs.length === 1 ? inputs[0] : null;
        const { purpose, advances, adjacent, explicitLogin, verifies, noCaption } = context(form, secrets.length === 1 && !destination, identifier);
        if (unrelated.test(purpose) || recovery.test(purpose) || acrossHosts(form, '[role=search], search')) return null;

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
                // Do not invent a "password new" phrase at the boundary
                // between new_session_password and new_session[password].
                const signals = [input.id, input.name, input.autocomplete, caption].map(value => words(value));
                if (tokens.includes("new-password") || signals.some(text => newSecret.test(text))) fresh.push(input);
                else if (tokens.includes("current-password") || signals.some(text => oldSecret.test(text))) current.push(input);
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
            if (noCaption && inputs.length === 1 && waitingForPassword(form, password, accountHint)) {
                return result("password", password);
            }
            if (advances) {
                if (!accountHint && !/\b(?:password|passwd|pwd|passphrase)\b/.test(hints(password))) return null;
            } else {
                // Verify and Submit also occur on challenges. Require a POST,
                // an explicit password caption and independent corroboration.
                if (!verifies || form.tagName !== "FORM" || form.method !== "post" || inputs.length !== 1 ||
                    password.autocomplete !== "off" || !/^(?:(?:your )?password )*(?:your )?password$/.test(fieldLabel(password)) ||
                    challenge.test(hints(password)) || /\bcode\b/.test(purpose) || ["decimal", "tel"].includes(password.inputMode) ||
                    (!accountHint?.value.trim() && !/\b(?:password|passwd|pwd)\b/.test(words(password.id, password.name)))) return null;
            }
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

    // Descope renders each field and the action in distinct open shadow
    // trees. Bind only classified controls of one local sign-in container.
    // Never use a common document, adjacent frames or a domain as evidence.
    function componentSignIns(matches) {
        const groups = new Map();
        const result = [];
        for (const match of matches) {
            const field = match.username || match.password || match.newPassword;
            const host = shadowHost(field);
            const group = host?.matches("descope-email-field, descope-password") &&
                host.closest("descope-container");
            if (!group || !shadowHost(group)?.matches("descope-wc") ||
                !group.querySelector("descope-email-field") || !group.querySelector("descope-password")) {
                result.push(match);
                continue;
            }
            if (!groups.has(group)) groups.set(group, []);
            groups.get(group).push(match);
        }
        for (const [group, fields] of groups) {
            const widget = shadowHost(group);
            const owner = widget.closest("form");
            if (owner) {
                try {
                    if (!safeDestination(owner, true) || (owner.target && owner.target !== "_self")) continue;
                } catch { continue; }
            }
            const email = fields.find(m => m.kind === "username")?.username;
            const password = fields.find(m => m.kind === "password")?.password || null;
            if (!email || fields.length !== (password ? 2 : 1) ||
                !shadowHost(email).matches("descope-email-field") ||
                !email.matches('[autocomplete~="username" i]') ||
                (password && (!shadowHost(password).matches("descope-password") ||
                              !password.matches('[autocomplete~="current-password" i]'))) ||
                fields.some(m => m.destination || m.accountHint || m.newPassword) ||
                [email, password].some(el => el && (el.form || el.hasAttribute("form")))) continue;
            const local = el => el.closest("descope-container") === group;
            const actions = Array.from(group.querySelectorAll('descope-button[mode=primary]')).filter(btn =>
                local(btn) && /^(?:continue|next|sign ?in|log ?in)$/.test(buttonCaption(btn)) &&
                !btn.closest("a, nav, [href], [role=navigation], [form], [formaction], [formmethod], [formtarget]") &&
                (visible(btn) || Array.from(btn.shadowRoot?.querySelectorAll('[role=button]') || []).some(el => visible(el))));
            if (actions.length !== 1) continue;
            // A step may already contain a hidden password field. Do not
            // include it in the model until it independently passes classify.
            result.push({ form: group, username: email, password, kind: password ? "login" : "username",
                componentAction: actions[0] });
        }
        return result;
    }

    // This is only a preliminary filter. Swift checks the public suffix
    // (including private suffixes) before it asks the parent to verify exposure.
    function accountFrame() {
        if (window === top || parent !== top || location.protocol !== "https:" ||
            window.origin !== location.origin || location.username || location.password) return null;
        const host = location.ancestorOrigins?.[0];
        if (!host || !host.startsWith("https://") || host === location.origin ||
            location.ancestorOrigins.length !== 1) return null;
        const parentHost = new URL(host).hostname;
        if (parentHost.split(".").slice(-2).join(".") !==
            location.hostname.split(".").slice(-2).join(".")) return null;
        try {
            for (let i = 0; i < parent.length; i++) {
                if (parent[i] === window) return { parentOrigin: host, frameIndex: i };
            }
        } catch { /* A detached document has no eligible parent. */ }
        return null;
    }

    // Same-origin popups still use one observer in the top-level document.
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
            for (let el = frame; el; el = el.parentElement || shadowHost(el)) {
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

    function analyze(doc, includeReviewable = false, observePopup = null, treesFor = openTrees) {
        if (!doc.defaultView || doc.location.protocol !== "https:") return [];
        if (doc.defaultView !== doc.defaultView.top) {
            return doc === document && accountFrame() ? embeddedLogin(doc, treesFor) : [];
        }
        const dialog = 'dialog[open], [role="dialog"], [aria-modal="true"]';
        const trees = treesFor(doc);
        const frames = trees.flatMap(tree => Array.from(tree.querySelectorAll("iframe")))
            .filter(frame => acrossHosts(frame, dialog) && visible(frame));
        const top = componentSignIns(trees.flatMap(tree => matchesIn(tree, includeReviewable)));
        // Keep a normal sign-in dialog working when it embeds an unrelated
        // widget. Never use the login underneath a popup as a fallback.
        const local = frames.length ? top.filter(model => {
            const field = model.username || model.password || model.newPassword;
            const parent = acrossHosts(field, dialog);
            return parent && frames.every(frame => acrossHosts(frame, dialog) === parent);
        }) : top;
        if (!frames.length || local.length) {
            observePopup?.(null);
            return local;
        }
        const child = frames.length === 1 ? popupDocument(frames[0]) : null;
        observePopup?.(child);
        if (!child) return [];
        return embeddedLogin(child, treesFor, frames[0]);
    }

    function embeddedLogin(child, treesFor, frame = null) {
        // A popup must have one unambiguous, same-origin login. Never offer
        // a cross-site form exception, signup or password-only step in a frame.
        const matches = treesFor(child).flatMap(tree => matchesIn(tree, false));
        if (matches.length !== 1) return [];
        const [model] = matches;
        const { form, username, password } = model;
        if (model.kind !== "login" || form.tagName !== "FORM" ||
            !username.autocomplete.split(/\s+/).includes("username") ||
            (form.target && form.target !== "_self") || child.querySelector("base[target]") ||
            Array.from(form.getRootNode().querySelectorAll("[formtarget]")).some(el => el.form === form)) return [];
        if (!password.autocomplete.split(/\s+/).includes("current-password")) {
            // Some account dialogs mark the username but omit the token on
            // the password. Require both a password label and a single
            // explicit login action. Never override a different token.
            if (password.hasAttribute("autocomplete") || password.type !== "password" ||
                !/\bpassword\b/.test(fieldLabel(password))) return [];
            const primary = Array.from(form.querySelectorAll("button,input[type=submit],[role=button]"))
                .filter(el => visible(el) && /^(?:log ?in|sign ?in|log on)$/.test(buttonCaption(el)));
            if (primary.length !== 1) return [];
        }
        return [{ ...model, frame, frameDocument: child, action: form.action }];
    }

    globalThis.LatchForms = Object.freeze({ analyze, openTrees, accountFrame });
})();
