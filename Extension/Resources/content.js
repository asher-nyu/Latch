(() => {
    "use strict";

    if (location.protocol !== "https:" || !globalThis.LatchForms) return;
    const embedded = window !== window.top;
    if (embedded && !LatchForms.accountFrame()) return;
    const origin = location.origin;
    // A full login POST can replace the document without changing its URL.
    // This nonce lives only in Safari's isolated script world for this document.
    const documentID = crypto.randomUUID();
    const inserted = new WeakMap();
    const edited = new WeakSet();
    const lastTyped = new WeakMap();
    let active = null;
    let pending = null;
    let latestRequest = null;
    let continuation = null;
    let timer, matchTimer;
    let checks = [];
    let attempted = null;
    let verified = false;
    let notice = null;

    const ready = () => document.visibilityState === "visible" && location.origin === origin &&
        (!embedded || !!LatchForms.accountFrame());
    const post = (name, details) => safari.extension.dispatchMessage(name, { origin, ...details });
    const field = model => model.newPassword || model.password || model.username;
    const nameOf = model => (model.username || model.accountHint)?.value.trim() || "";
    const same = (a, b) => a && b && a.form === b.form && a.username === b.username &&
        a.password === b.password && a.newPassword === b.newPassword &&
        a.accountHint === b.accountHint && a.kind === b.kind &&
        a.frame === b.frame && a.frameDocument === b.frameDocument && a.action === b.action &&
        a.source === b.source && a.destination === b.destination;
    const previousName = model => model.kind === "password" && continuation?.until > Date.now()
        ? continuation.name : "";
    const identity = model => nameOf(model) || previousName(model);
    // A scripted change to the repeated username cannot override a sign-in
    // started by the user on the preceding page.
    const editInfo = model => model.kind === "login" && model.username &&
        edited.has(model.username) && lastTyped.get(model.username) === model.username.value
        ? { usernameEdited: true } : {};
    const accountMatches = (model, name) => !identity(model) || identity(model) === name;
    const watched = new WeakMap();
    const treesFor = doc => watched.get(doc)?.trees() ?? LatchForms.openTrees(doc);
    // Safari retargets composed events at the component host. Only an open
    // component exposes the original control in the path of a trusted event.
    const sourceControl = event => event.composedPath()[0] || event.target;

    function belongsTo(button, model) {
        if (model.componentAction) return button === model.componentAction;
        if (button.form) return button.form === model.form;
        return button === model.adjacent || model.form.contains(button);
    }

    function loginForm(submitter = null) {
        if (!ready()) return null;
        const forms = LatchForms.analyze(document, true, observePopup, treesFor);
        if (forms.length <= 1) return forms[0] || null;
        // A button can move focus before click, especially when a login and
        // a signup share a page. Retain only the already active, rechecked form.
        let focus = document.activeElement;
        while (focus?.shadowRoot?.activeElement) focus = focus.shadowRoot.activeElement;
        const control = submitter || focus;
        if (active && control?.matches("button, [role=button], input[type=submit], input[type=image], input[type=checkbox]")) {
            return forms.find(m => same(m, active) && belongsTo(control, m)) || null;
        }
        if (focus !== document.body) {
            return forms.find(m => [m.username, m.password, m.newPassword].includes(focus)) || null;
        }
        // A separate registration form is never a destination for a saved
        // login. Only choose automatically when every other form is signup.
        const candidates = forms.filter(m => m.kind !== "signup");
        if (candidates.length !== 1) return null;
        const [candidate] = candidates;
        return candidate.kind === "login" && !candidate.destination ? candidate : null;
    }

    function forget() {
        verified = false;
        checks.forEach(clearTimeout);
        checks = [];
        clearTimeout(matchTimer);
        active = pending = latestRequest = null;
    }

    // A picker click can replace our own password, never a password entered
    // separately by the user or another application.
    const canReplacePassword = input => !input?.value ||
        (!edited.has(input) && inserted.get(input)?.value === input.value);

    function request(model, choiceID = null) {
        const manual = !!choiceID;
        const id = crypto.randomUUID();
        const username = identity(model);
        const frame = embedded ? LatchForms.accountFrame() : null;
        if (embedded && (!frame || model.kind !== "login" || model.destination)) return;
        const points = frame ? centers(model) : null;
        latestRequest = { id, model, username, manual, frame, points };
        post("request", {
            id, documentID, kind: model.kind, username, manual, ...editInfo(model),
            ...(manual ? { choiceID } : {}),
            ...(frame ? { ...frame, points, accountPath: location.pathname } : {}),
            ...(verified && !manual && !model.destination && pending?.requestID &&
                same(model, active) ? { acknowledgedID: pending.requestID } : {}),
            ...(model.destination ? { destination: model.destination, source: model.source } : {}),
            wantsPassword: Boolean(model.password && !model.newPassword &&
                (manual ? canReplacePassword(model.password) : !model.password.value && !edited.has(model.password)))
        });
    }

    function centers(model) {
        return [model.username, model.password].flatMap(input => {
            const box = input.getBoundingClientRect();
            return [Math.round(box.left + box.width / 2), Math.round(box.top + box.height / 2)];
        });
    }

    // This runs in the top document's isolated script. Safari's extension
    // channel carries field geometry only for this check. No DOM messages,
    // form values or cross-origin contentDocument access are involved.
    function checkDialog(info) {
        if (embedded || !Number.isInteger(info.frameIndex) || info.frameIndex < 0 ||
            info.frameIndex >= window.length || !Array.isArray(info.points) ||
            info.points.length !== 4 || !info.points.every(Number.isFinite)) return;
        const target = window[info.frameIndex];
        const frame = Array.from(document.querySelectorAll("iframe[src]"))
            .find(el => el.contentWindow === target);
        if (!frame || frame.matches("[sandbox],[srcdoc],[credentialless]") ||
            frame.closest('[hidden],[inert],[aria-hidden="true"]') ||
            !frame.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return;
        let url;
        try { url = new URL(frame.src); } catch { return; }
        // The initial frame URL can be a local redirect. The account origin
        // comes from the loaded, isolated child and is verified by Swift.
        if ((url.origin !== info.accountOrigin && url.origin !== origin) || url.protocol !== "https:" ||
            url.username || url.password) return;
        const box = frame.getBoundingClientRect();
        if (box.width < 120 || box.height < 80 ||
            Math.abs(box.width - frame.offsetWidth) > 1 || Math.abs(box.height - frame.offsetHeight) > 1) return;
        for (let node = frame; node; node = node.parentElement) {
            const style = getComputedStyle(node);
            if (+style.opacity < .95 || style.rotate !== "none" || style.scale !== "none") return;
            if (style.transform !== "none") {
                const m = new DOMMatrixReadOnly(style.transform);
                if (!m.is2D || m.a !== 1 || m.b || m.c || m.d !== 1) return;
            }
        }
        for (const i of [0, 2]) {
            const x = info.points[i], y = info.points[i + 1];
            if (x <= 0 || y <= 0 || x >= frame.clientWidth || y >= frame.clientHeight ||
                document.elementFromPoint(box.left + frame.clientLeft + x, box.top + frame.clientTop + y) !== frame) return;
        }
        if (hasSignOut()) return;
        post("dialogReady", { id: info.id });
    }

    function hasSignOut() {
        return Array.from(document.querySelectorAll("a[href],button,[role=button]")).some(el =>
            /^(?:log|sign)\s*out$/i.test((el.getAttribute("aria-label") || el.textContent).trim()) &&
            !el.closest('[hidden],[inert],[aria-hidden=true]') &&
            el.checkVisibility({ opacityProperty: true, visibilityProperty: true }) &&
            el.getBoundingClientRect().width > 0);
    }

    // A dismissed dialog is not proof of success. For an ordinary site
    // require a new sign-out action and the absence of the login frame.
    function dialogCompleted(account) {
        if (embedded || !hasSignOut()) return false;
        return !Array.from(document.querySelectorAll("iframe[src]")).some(frame => {
            try {
                return [account, origin].includes(new URL(frame.src).origin) &&
                    frame.checkVisibility({ opacityProperty: true, visibilityProperty: true });
            } catch { return false; }
        });
    }

    function scan(force = false, choiceID = null) {
        notifyAccountReady();
        const model = loginForm();
        if (!model) {
            if (active) forget();
            return;
        }
        if (choiceID && (model.kind === "signup" || model.kind === "change")) return;
        if (choiceID && !canReplacePassword(model.password)) {
            inform("Clear the password to switch accounts.");
            return;
        }
        if (!force && same(model, active)) return;
        forget();
        if (model.username) continuation = null;
        active = model;
        request(model, choiceID);
        // Some pages hydrate after the first fill or enable fields at the end
        // of an animation. Only recover our own cleared values, for a short time.
        for (const delay of [200, 600, 1400, 3200]) {
            checks.push(setTimeout(() => {
                if (active !== model || !ready()) return;
                const current = loginForm();
                if (!same(model, current)) return scan();
                if (pending?.paused || latestRequest?.manual) return;
                const lost = [model.username, model.password].some(input =>
                    input && inserted.has(input) && !input.value && !edited.has(input));
                const changed = identity(model) && pending && pending.lookup !== identity(model) &&
                    !edited.has(model.username) && !model.password?.value;
                if (lost || changed || (delay >= 600 && latestRequest && !pending)) request(current);
            }, delay));
        }
    }

    function schedule() {
        if (timer) return;
        timer = setTimeout(() => { timer = null; scan(); }, 70);
    }

    function write(input, value) {
        const view = input.ownerDocument.defaultView;
        if (!view) return;
        const setter = Object.getOwnPropertyDescriptor(view.HTMLInputElement.prototype, "value").set;
        setter.call(input, value);
        input.dispatchEvent(new view.Event("input", { bubbles: true, composed: true }));
        if (input.isConnected && input.ownerDocument.defaultView === view)
            input.dispatchEvent(new view.Event("change", { bubbles: true }));
    }

    function fill(input, value, account, replace = false) {
        if (!input?.isConnected || !value || input.disabled || input.readOnly) return;
        if (!replace && (input.value || edited.has(input))) return;
        if (replace) {
            edited.delete(input);
            lastTyped.delete(input);
        }
        inserted.set(input, { value, account });
        if (input.value !== value) write(input, value);
    }

    function undo(input) {
        const previous = inserted.get(input);
        if (!previous) return;
        inserted.delete(input);
        if (input.isConnected && input.value === previous.value) write(input, "");
    }

    function inform(text) {
        if (!ready() || !document.body) return;
        notice?.remove();
        const badge = document.createElement("div");
        badge.setAttribute("role", "status");
        badge.style.cssText = "position:fixed;right:20px;top:18px;z-index:2147483647;background:Canvas;color:CanvasText;color-scheme:light dark;border-radius:15px;box-shadow:0 4px 20px #0002;padding:14px;font:13px -apple-system;pointer-events:none";
        badge.textContent = text;
        document.body.append(badge);
        notice = badge;
        setTimeout(() => badge.remove(), 3000);
    }

    function receiveLogin(info) {
        const lookup = latestRequest;
        if (!lookup || info.id !== lookup.id || !ready()) return;
        const model = loginForm();
        if (!same(model, lookup.model)) return;
        if (embedded) {
            const frame = LatchForms.accountFrame();
            if (!frame || frame.frameIndex !== lookup.frame.frameIndex ||
                frame.parentOrigin !== lookup.frame.parentOrigin ||
                centers(model).some((value, i) => Math.abs(value - lookup.points[i]) > 1)) return;
        }
        latestRequest = null;
        if (info.error) { inform(info.error); return; }
        if (info.paused) { verified = false; pending = { paused: true }; return; }
        if (model.destination && (info.destination !== model.destination || info.source !== model.source)) {
            verified = false;
            pending = { paused: true };
            return;
        }
        const manual = lookup.manual && info.manual === true;
        if (lookup.manual !== manual || (manual && (identity(model) !== lookup.username ||
            !canReplacePassword(model.password)))) return;
        verified = info.allowSave === true;
        pending = { account: info.account || "", lookup: lookup.username, requestID: lookup.id,
            multipleSaved: info.multiple === true && info.exists === true };
        if (info.manual && !info.account) { inform("Choose a login for this site in Latch."); return; }
        if (!info.account || model.kind === "signup" || model.kind === "change") return;
        // Only a verified picker response can replace a visible editable name.
        // Don't clear it first. Controlled fields can restore the old value
        // synchronously, and a re-rendered field may no longer be in inserted.
        const replaceName = manual && model.username && !model.accountHint;
        if (!replaceName && !accountMatches(model, info.account)) {
            pending.account = "";
            return;
        }
        if (!manual && model.username && !nameOf(model) && edited.has(model.username)) return;
        if (manual && model.password?.value && inserted.get(model.password)?.account !== info.account) {
            undo(model.password);
            if (!same(loginForm(), model) || identity(model) !== lookup.username || model.password.value) return;
        }
        fill(model.username, info.account, info.account, replaceName);
        pending.lookup = identity(model) || lookup.username;
        if (model.kind === "username" && nameOf(model)) {
            continuation = { name: nameOf(model), until: Date.now() + 120000 };
        }
        if (!ready() || (!info.password && !manual)) return;
        // The username input handler may have replaced either control, moved
        // to a new account, or changed where this form submits.
        const current = loginForm();
        if (!same(current, model)) { schedule(); return; }
        if (current.username && nameOf(current) !== info.account) return;
        if (info.password && current.password && !current.newPassword && accountMatches(current, info.account)) {
            if (manual && !canReplacePassword(current.password)) return;
            fill(current.password, info.password, info.account, manual);
        }
        // A deliberate choice counts as use once the visible fields accept it.
        // Echo only the request identity. The native picker knows the account.
        if (!manual || !ready() || !same(current, loginForm())) return;
        const accepted = (input, value) => input && value && input.value === value &&
            inserted.get(input)?.account === info.account && !edited.has(input);
        if (current.username && !accepted(current.username, info.account)) return;
        if (current.password && (info.exists || !current.username) &&
            !accepted(current.password, info.password)) return;
        if (current.username || current.password) post("choiceFilled", { id: info.id, documentID });
    }

    function typed(event) {
        const input = sourceControl(event);
        if (!event.isTrusted || !ready() || input?.localName !== "input") return;
        const model = loginForm();
        if (!model || ![model.username, field(model)].includes(input)) return;
        const interruptedChoice = latestRequest?.manual;
        inserted.delete(input);
        edited.add(input);
        lastTyped.set(input, input.value);
        if (!same(model, active)) scan();
        else if (interruptedChoice) request(model);
        clearTimeout(matchTimer);
        if (input !== model.username) return;
        if (model.kind === "username") {
            continuation = nameOf(model) ? { name: nameOf(model), until: Date.now() + 120000 } : null;
            return;
        }
        const previous = inserted.get(model.password);
        if (previous && nameOf(model) !== previous.account) undo(model.password);
        if (model.kind === "login" && nameOf(model) && !model.password.value) {
            matchTimer = setTimeout(() => {
                const current = loginForm();
                if (same(current, model) && !current.password.value && nameOf(current)) request(current);
            }, 260);
        }
    }

    // A visually clipped accessibility announcement can repeat the new
    // page's title using role=alert. Never exempt a form error or other text.
    function announcesProfile(el) {
        if (el.id !== "__next-route-announcer__" || el.closest("form,[role=form]")) return false;
        const box = el.getBoundingClientRect();
        const style = getComputedStyle(el);
        return box.width <= 1 && box.height <= 1 && style.overflow === "hidden" &&
            (style.clip !== "auto" || style.clipPath !== "none") &&
            /^(?:my account|profile)(?:\s*[|–-]\s*shutterstock)?$/i.test(el.textContent.trim());
    }

    function submissionState(doc, accountReturn = false) {
        const trees = treesFor(doc);
        const shown = (selector, test = () => true) => trees.some(tree =>
            Array.from(tree.querySelectorAll(selector)).some(el =>
                el.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && test(el)));
        if (shown('[aria-invalid=true]') || shown('[role=alert]', alert =>
            !(accountReturn && announcesProfile(alert)) &&
            (alert.textContent.trim() || alert.querySelector('img,svg,[aria-label]')))) return "failed";
        // A masked one-time code is a separate step. Don't read its value
        // or let a still-visible password field count as a completed step.
        if (shown('[aria-busy=true], [role=progressbar], input[type=password]:not([autocomplete~="one-time-code" i])')) return "pending";
        return "clear";
    }

    const stockParent = !embedded && ["https://www.shutterstock.com", "https://shutterstock.com"].includes(origin);
    const surveyParent = !embedded && origin === "https://www.surveymonkey.com";
    const surveyRoute = () => surveyParent && /^\/(?:(?:home|dashboard|my-surveys)\/?)?$/.test(location.pathname);
    const accountRoute = () => stockParent && (location.pathname === "/" ||
        /^\/account(?:\/profile)?\/?$/.test(location.pathname));
    let notifiedRoute;

    // A redirect may paint the signed-in header after the rest of the page.
    // Reuse the existing mutation scan. This signal carries no page content
    // and only asks Safari to check for a pending offer.
    function notifyAccountReady() {
        if ((!accountRoute() && !surveyRoute()) || notifiedRoute === location.pathname || !ready()) return;
        if (surveyParent && !accountPageReady()) return;
        if (stockParent && location.pathname === "/" && (!document.querySelector('[data-automation="user_Avatar"]') ||
            !accountPageReady())) return;
        notifiedRoute = location.pathname;
        post("accountReady", { id: documentID });
    }

    // A public page without a login form is not proof of authentication.
    // Check only the account UI on the return from the standalone sign-in.
    function accountPageReady() {
        if (!accountRoute() && !surveyRoute()) return false;
        const shown = (selector, test = () => true) => Array.from(document.querySelectorAll(selector))
            .some(el => !el.closest('[hidden],[inert],[aria-hidden="true"]') &&
                el.checkVisibility({ opacityProperty: true, visibilityProperty: true }) && test(el));
        if (surveyParent) {
            // The public home page also offers survey creation. Require a
            // signed-in account control as well as the workspace action.
            const caption = el => (el.getAttribute("aria-label") || el.innerText || "").trim();
            if (shown("a,button,[role=button]", el => /^(?:log|sign)\s*in$/i.test(caption(el)))) return false;
            if (hasSignOut()) return true;
            const profile = shown('header button,nav button,[role=banner] [role=button],a[href]', el =>
                /^(?:(?:my |user )?(?:profile|account)(?: menu)?|open (?:profile|account) menu)$/i.test(caption(el)) ||
                (el.origin === origin && /^\/user\/account\/?$/.test(el.pathname)));
            const workspace = shown('a,button,[role=button],h1,h2', el =>
                /^(?:create (?:a )?survey|my surveys|all surveys|your surveys|recent surveys)$/i.test(caption(el)));
            return profile && workspace;
        }
        if (shown('[data-automation="loginButton"]') || shown("iframe[src]", frame => {
            const box = frame.getBoundingClientRect();
            if (!box.width || !box.height) return false;
            try { return new URL(frame.src).origin === "https://accounts.shutterstock.com"; }
            catch { return false; }
        }) ||
            shown('input[autocomplete~="one-time-code" i]')) return false;
        const profileLink = link => link.origin === origin && /^\/account\/profile\/?$/.test(link.pathname);
        if (location.pathname === "/") {
            // With its menu closed, the authenticated homepage shows a
            // profile button containing an avatar, without a profile link.
            const profile = 'header[data-automation="top-nav"] button[type="button"]' +
                '[data-automation="SiteHeader_ProfileButton"]:not(:disabled,[aria-disabled=true])';
            return shown(profile + ' [data-automation="user_Avatar"]', avatar => {
                const button = avatar.closest('button');
                const rect = button.getBoundingClientRect();
                return button.matches(profile) && rect.width > 0 && rect.height > 0 &&
                    button.checkVisibility({ opacityProperty: true, visibilityProperty: true });
            });
        }
        const accountLabel = el => [el.getAttribute("aria-label"), el.innerText]
            .some(label => /^my\s+account$/i.test(label?.trim() || ""));
        const headings = 'h1,h2,h3,h4,h5,h6,[role="heading"]';
        if (!shown(headings, accountLabel)) return false;
        return shown('button,[role="button"]', accountLabel) ||
            shown('a[href]', link =>
                profileLink(link) ||
                (link.origin === "https://accounts.shutterstock.com" && /^\/profile\/?$/.test(link.pathname))) ||
            (location.pathname.startsWith("/account/profile") &&
                shown(headings, el => /^profile\b/i.test(el.textContent.trim())));
    }

    // A redirect can render another sign-in form or an error. The extension
    // only needs a status signal, never any text from the destination page.
    function checkLandingPage(info) {
        // Only a new document may answer a navigation probe. In-place sign-ins
        // must instead pass completionCheck for the actual submitted field.
        if (!info.id || !info.submittedDocument || info.submittedDocument === documentID) return;
        const accountReturn = info.accountReturn === true;
        if (accountReturn && (embedded || info.kind !== "login" || (!stockParent && !surveyParent && !info.dialogOrigin))) return;
        const reply = { id: info.id, kind: info.kind };
        if (accountReturn) reply.accountReturn = true;
        const status = () => {
            if (!ready() || document.readyState === "loading" ||
                (!accountReturn && document.readyState !== "complete")) return "pending";
            const state = submissionState(document, accountReturn);
            if (state === "failed") return state;
            const forms = LatchForms.analyze(document, true, null, treesFor);
            // A new blank form can also follow logout. Stop the attempt
            // without reporting that the site rejected a password.
            if (forms.some(m => m.kind === "login")) return "returned";
            if (accountReturn && !(info.dialogOrigin ? dialogCompleted(info.dialogOrigin) : accountPageReady()))
                return "pending";
            return forms.length ? "pending" : state;
        };
        function confirmedClear() {
            const result = status();
            if (result === "failed") post("rejected", reply);
            if (result === "returned") post("rejected", { ...reply, returnedForm: true });
            return result === "clear";
        }
        if (!confirmedClear()) return;
        setTimeout(() => {
            if (confirmedClear()) post("finished", reply);
        }, 500);
    }

    function completionCheck(id) {
        // A client-side login can replace the form without loading a new document.
        let absent = 0;
        for (const delay of [450, 900, 1600, 3000, 5500, 9500]) {
            setTimeout(() => {
                if (attempted?.id !== id || !ready()) return;
                const doc = attempted.field.ownerDocument;
                const current = doc.defaultView ? doc : document;
                const state = submissionState(current);
                if (state === "failed") {
                    post("rejected", { id, kind: attempted.kind });
                    attempted = null;
                    return;
                }
                const stillHere = attempted.field.isConnected && doc.defaultView &&
                    attempted.field.checkVisibility({opacityProperty:true, visibilityProperty:true});
                const replacement = !stillHere && state === "clear" && LatchForms.analyze(current, true, null, treesFor)
                    .some(model => model.kind === "login" || model.kind === "username" || model.kind === "password");
                absent = state !== "clear" || stillHere || replacement ? 0 : absent + 1;
                if (absent >= 2) {
                    post("finished", { id, kind: attempted.kind });
                    attempted = null;
                }
            }, delay);
        }
    }

    // Some apps deliberately disable HTML validation to accept a username
    // in an email keyboard field. Only that specific type mismatch is OK.
    // A trusted submit and confirmation from the site are still required.
    function validForSubmission(model) {
        if (field(model).matches(":invalid, [aria-invalid=true]") ||
            model.username?.matches("[aria-invalid=true]")) return false;
        if (!model.form.matches(":invalid")) return true;
        const user = model.username;
        return model.kind === "login" && model.form.noValidate && user?.type === "email" &&
            user.autocomplete.toLowerCase().split(/\s+/).includes("username") &&
            user.validity.typeMismatch && !user.validity.customError && !user.validity.patternMismatch &&
            !user.validity.tooShort && !user.validity.tooLong && !user.multiple &&
            Array.from(model.form.elements).every(el => el === user || !el.willValidate || el.validity.valid);
    }

    function submitIntent(event) {
        if (!event.isTrusted || !ready() || !verified || pending?.paused) return;
        const target = sourceControl(event);
        // The native control and the slotted caption can be in different
        // trees. A click must pass through the exact, revalidated action.
        const actionHost = active?.componentAction;
        let button = null;
        if (event.type === "click") {
            button = actionHost && event.composedPath().includes(actionHost) ? actionHost :
                target.closest?.("button, [role=button], input[type=submit], input[type=image]");
        }
        const model = loginForm(button);
        if (!model || !same(model, active) || model.destination) return;
        if (event.type === "click") {
            if (!button || !belongsTo(button, model)) return;
        } else {
            if (event.key !== "Enter" || event.isComposing || event.repeat ||
                ![model.username, field(model)].includes(target)) return;
        }
        const action = button ? [button.textContent, button.getAttribute("aria-label"),
            button.tagName === "INPUT" ? button.value : ""].filter(Boolean).join(" ") : "";
        if (/\b(back|cancel|forgot|show|hide|resend|reveal|help|recover|toggle|one.time|passkey|sso|verification code|sms code|email code|use a code)\b/i.test(action) ||
            /\b(?:continue|sign ?in|log ?in)\s+(?:with|using|via)\b/i.test(action)) return;
        if (model.kind !== "signup" && /\b(?:create (?:an? )?account|sign ?up|register)\b/i.test(action)) return;
        if (button && !["image","submit"].includes(button.type) &&
            !/\b(sign ?in|log ?in|next|continue|verify|submit|sign ?up|register|save|update|change|sso|single sign.on)\b/i.test(action)) return;
        if (!validForSubmission(model)) return;
        if (attempted?.field === field(model) && Date.now() - attempted.at < 600) return;
        const id = crypto.randomUUID();
        const kind = model.kind;
        const username = identity(model) || (!model.username && pending?.account) || "";
        if (model.username && !username) return;
        if (kind === "username") {
            if (!username || (!edited.has(model.username) && inserted.get(model.username)?.value !== username)) return;
            continuation = { name: username, until: Date.now() + 120000 };
            post("step", { id, kind, username, requestID: pending.requestID });
            completionCheck(id);
        } else {
            const secret = model.newPassword || model.password;
            if (!secret?.value) return;
            const stored = inserted.get(secret);
            if (stored) {
                // Reference the original fill, without sending its credentials back.
                if (!pending.multipleSaved || (kind !== "login" && kind !== "password") ||
                    edited.has(secret) || stored.value !== secret.value ||
                    stored.account !== username || pending.account !== username) return;
                post("used", { id, kind, requestID: pending.requestID });
            } else {
                if (!edited.has(secret) || lastTyped.get(secret) !== secret.value) return;
                post("candidate", { id, kind, username, password: secret.value, ...editInfo(model), requestID: pending.requestID });
            }
            completionCheck(id);
        }
        attempted = { field: field(model), id, kind, at: Date.now() };
    }

    safari.self.addEventListener("message", event => {
        const info = event.message;
        if (!info || info.origin !== origin || !ready()) return;
        if (event.name === "checkDialog") { checkDialog(info); return; }
        if (event.name === "result") receiveLogin(info);
        if (event.name === "checkCompletion") checkLandingPage(info);
        if (event.name === "refresh") scan(true);
        if (event.name === "choose" && typeof info.choiceID === "string" && info.choiceID)
            scan(true, info.choiceID);
    });

    function onInput(event) {
        if (event.isTrusted) { typed(event); return; }
        const input = sourceControl(event);
        if (input?.localName !== "input") return;
        // A framework can echo the same trusted edit back to the field.
        // A replaced value, even without a second event, is never offered.
        if (!lastTyped.has(input) || lastTyped.get(input) !== input.value) {
            lastTyped.delete(input);
            edited.delete(input);
        }
        if (active?.username === input) {
            const previous = inserted.get(active.password);
            if (previous && nameOf(active) !== previous.account) undo(active.password);
        }
    }

    function watch(doc) {
        const controller = new AbortController();
        const events = { capture: true, signal: controller.signal };
        const options = {
            subtree: true, childList: true, attributes: true, characterData: true,
            attributeFilter: ["type","autocomplete","hidden","disabled","readonly","action","formaction",
                "formmethod","method","formtarget","target","aria-hidden","aria-disabled","aria-readonly","inert","class","style",
                "id","name","value","placeholder","aria-label","aria-labelledby","inputmode","form",
                "open","role","aria-modal","src","srcdoc","sandbox","credentialless",
                ...(stockParent ? ["data-automation"] : [])]
        };
        // Observing a document does not cover component internals. Keep a
        // per-document index and inspect only added branches on routine edits.
        const roots = new Set();
        const layoutEvents = ["toggle", "animationend", "transitionend", "scroll"];
        const observer = new MutationObserver(changes => {
            update(changes);
            if (changes.some(change => change.type !== "characterData" ||
                change.target.parentElement?.closest("button,[role=button],label,h1,h2,h3,[role=heading]"))) schedule();
        });
        function add(root) {
            if (!roots.has(root)) {
                roots.add(root);
                observer.observe(root, options);
                // Some layout events never leave the component, including
                // the end of a transition that reveals a password control.
                for (const name of layoutEvents) root.addEventListener(name, schedule, events);
            }
        }
        function update(changes) {
            let removed = false;
            for (const change of changes) {
                if (change.type !== "childList") continue;
                if (change.removedNodes.length) removed = true;
                for (const node of change.addedNodes) {
                    if (node.nodeType !== 1 || !node.isConnected || node.ownerDocument !== doc) continue;
                    if (node.shadowRoot?.host === node) LatchForms.openTrees(node.shadowRoot).forEach(add);
                    LatchForms.openTrees(node).slice(1).forEach(add);
                }
            }
            if (removed && roots.size > 1) {
                for (const root of roots) {
                    if (root !== doc && (!root.host.isConnected || root.host.ownerDocument !== doc ||
                        !roots.has(root.host.getRootNode()))) return discover();
                }
            }
        }
        function discover() {
            observer.disconnect();
            for (const root of roots) {
                for (const name of layoutEvents) root.removeEventListener(name, schedule, true);
            }
            roots.clear();
            LatchForms.openTrees(doc).forEach(add);
        }
        discover();
        watched.set(doc, { discover, trees() {
            // A synchronous rescan may precede MutationObserver delivery.
            const changes = observer.takeRecords();
            if (changes.length) { update(changes); schedule(); }
            return Array.from(roots);
        } });
        doc.addEventListener("input", onInput, events);
        // A programmatic requestSubmit() can yield a trusted submit event.
        // Require the initiating user click or key press instead.
        for (const name of ["click","keydown"]) doc.addEventListener(name, submitIntent, events);
        doc.addEventListener("focus", event => {
            // A component can attach long after the document finished loading.
            const root = sourceControl(event)?.getRootNode?.();
            if (root && !roots.has(root)) discover();
            schedule();
        }, events);
        return () => { watched.delete(doc); controller.abort(); observer.disconnect(); };
    }

    // DOM changes and trusted input events don't bubble out of an iframe.
    // Attach only to the current eligible dialog and disconnect on dismissal.
    let popup = null, stopWatching;
    function observePopup(doc) {
        if (doc === popup) return;
        stopWatching?.();
        popup = doc;
        stopWatching = doc ? watch(doc) : null;
    }

    function start() {
        watch(document);
        scan();
    }
    document.addEventListener("visibilitychange", () => ready() ? scan(true) : forget());
    window.addEventListener("pageshow", schedule);
    window.addEventListener("pagehide", () => { forget(); observePopup(null); attempted = null; });
    for (const name of ["resize","load","focus"]) window.addEventListener(name, schedule, true);
    // Attaching a root to an already-mounted host does not emit childList.
    for (const delay of [300, 1000, 2300]) setTimeout(() => {
        watched.get(document)?.discover();
        if (popup) watched.get(popup)?.discover();
        schedule();
    }, delay);
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
    else start();
})();

