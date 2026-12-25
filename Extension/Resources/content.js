(() => {
    "use strict";

    if (window !== window.top || location.protocol !== "https:" || !globalThis.LatchForms) return;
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

    const ready = () => document.visibilityState === "visible" && location.origin === origin;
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
    const accountMatches = (model, name) => !identity(model) || identity(model) === name;

    function belongsTo(button, model) {
        if (button.form) return button.form === model.form;
        return button === model.adjacent || model.form.contains(button);
    }

    function loginForm(submitter = null) {
        if (!ready()) return null;
        const forms = LatchForms.analyze(document, true, observePopup);
        if (forms.length <= 1) return forms[0] || null;
        // A button can move focus before click, especially when a login and
        // a signup share a page. Retain only the already active, rechecked form.
        const control = submitter || document.activeElement;
        if (active && control?.matches("button, [role=button], input[type=submit], input[type=image], input[type=checkbox]")) {
            return forms.find(m => same(m, active) && belongsTo(control, m)) || null;
        }
        const focus = document.activeElement;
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

    function request(model, manual = false) {
        const id = crypto.randomUUID();
        const username = identity(model);
        latestRequest = { id, model, username, manual };
        post("request", {
            id, documentID, kind: model.kind, username, manual,
            ...(model.destination ? { destination: model.destination, source: model.source } : {}),
            wantsPassword: Boolean(model.password && !model.password.value && !model.newPassword &&
                (manual || !edited.has(model.password)))
        });
    }

    function scan(force = false) {
        const model = loginForm();
        if (!model) {
            if (active) forget();
            return;
        }
        if (!force && same(model, active)) return;
        forget();
        if (model.username) continuation = null;
        active = model;
        request(model);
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

    function fill(input, value, account) {
        if (!input?.isConnected || !value || input.value || input.disabled || input.readOnly || edited.has(input)) return;
        inserted.set(input, { value, account });
        write(input, value);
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
        latestRequest = null;
        if (info.error) { inform(info.error); return; }
        if (info.paused) { verified = false; pending = { paused: true }; return; }
        if (model.destination && (info.destination !== model.destination || info.source !== model.source)) {
            verified = false;
            pending = { paused: true };
            return;
        }
        verified = info.allowSave === true;
        pending = { account: info.account || "", lookup: lookup.username, requestID: lookup.id };
        if (info.manual && !info.account) { inform("Choose a login for this site in Latch."); return; }
        if (!info.account || model.kind === "signup" || model.kind === "change") return;
        if (lookup.manual && !nameOf(model)) continuation = null;
        if (!accountMatches(model, info.account)) {
            pending.account = "";
            return;
        }
        if (model.username && !nameOf(model) && edited.has(model.username)) return;
        fill(model.username, info.account, info.account);
        pending.lookup = identity(model) || lookup.username;
        if (model.kind === "username" && nameOf(model)) {
            continuation = { name: nameOf(model), until: Date.now() + 120000 };
        }
        if (!info.password || !ready()) return;
        // The username input handler may have replaced either control, moved
        // to a new account, or changed where this form submits.
        const current = loginForm();
        if (!same(current, model)) { schedule(); return; }
        if (current.username && nameOf(current) !== info.account) return;
        if (current.password && !current.newPassword && accountMatches(current, info.account)) {
            fill(current.password, info.password, info.account);
        }
    }

    function typed(event) {
        if (!event.isTrusted || !ready() || event.target?.localName !== "input") return;
        const model = loginForm();
        if (!model || ![model.username, field(model)].includes(event.target)) return;
        inserted.delete(event.target);
        edited.add(event.target);
        if (event.target === field(model) && model.kind !== "username") lastTyped.set(event.target, event.target.value);
        if (!same(model, active)) scan();
        clearTimeout(matchTimer);
        if (event.target !== model.username) return;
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

    function submissionState(doc) {
        const shown = selector => Array.from(doc.querySelectorAll(selector))
            .some(el => el.checkVisibility({ opacityProperty: true, visibilityProperty: true }));
        if (shown('[aria-invalid=true]') || Array.from(doc.querySelectorAll('[role=alert]')).some(alert =>
            alert.checkVisibility({ opacityProperty: true, visibilityProperty: true }) &&
            (alert.textContent.trim() || alert.querySelector('img,svg,[aria-label]')))) return "failed";
        if (shown('[aria-busy=true], [role=progressbar], input[type=password]')) return "pending";
        return "clear";
    }

    // A redirect can render another sign-in form or an error. The extension
    // only needs a status signal, never any text from the destination page.
    function checkLandingPage(info) {
        // Only a new document may answer a navigation probe. In-place sign-ins
        // must instead pass completionCheck for the actual submitted field.
        if (!info.id || !info.submittedDocument || info.submittedDocument === documentID) return;
        const status = () => {
            if (!ready() || document.readyState !== "complete") return "pending";
            const state = submissionState(document);
            if (state === "failed") return state;
            const forms = LatchForms.analyze(document, true);
            if (forms.some(m => m.kind === "login")) return "failed";
            return forms.length ? "pending" : state;
        };
        const before = status();
        if (before === "pending") return;
        setTimeout(() => {
            const after = status();
            if (after === "failed") post("rejected", { id: info.id, kind: info.kind });
            else if (before === "clear" && after === "clear")
                post("finished", { id: info.id, kind: info.kind });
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
                absent = state !== "clear" || stillHere ? 0 : absent + 1;
                if (absent >= 2) {
                    post("finished", { id, kind: attempted.kind });
                    attempted = null;
                }
            }, delay);
        }
    }

    function submitIntent(event) {
        if (!event.isTrusted || !ready() || !verified || pending?.paused) return;
        const target = event.target;
        const button = event.type === "click"
            ? target.closest("button, [role=button], input[type=submit], input[type=image]") : null;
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
        if (/\b(back|cancel|forgot|show|hide|resend|reveal|help|recover|toggle|one.time|passkey|sso)\b/i.test(action) ||
            /\b(?:continue|sign ?in|log ?in)\s+(?:with|using|via)\b/i.test(action)) return;
        if (button && !["image","submit"].includes(button.type) &&
            !/\b(sign ?in|log ?in|next|continue|verify|submit|sign ?up|register|save|update|change|sso|single sign.on)\b/i.test(action)) return;
        if (model.form.matches(":invalid") || field(model).matches(":invalid, [aria-invalid=true]")) return;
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
            // No candidate from a programmatic fill or an unedited stored password.
            if (!secret?.value || !edited.has(secret) || inserted.has(secret) ||
                lastTyped.get(secret) !== secret.value) return;
            post("candidate", { id, kind, username, password: secret.value, requestID: pending.requestID });
            completionCheck(id);
        }
        attempted = { field: field(model), id, kind, at: Date.now() };
    }

    safari.self.addEventListener("message", event => {
        const info = event.message;
        if (!info || info.origin !== origin || !ready()) return;
        if (event.name === "result") receiveLogin(info);
        if (event.name === "checkCompletion") checkLandingPage(info);
        if (event.name === "refresh") scan(true);
        if (event.name === "choose") {
            const model = loginForm();
            if (model && model.kind !== "signup" && model.kind !== "change") {
                clearTimeout(matchTimer);
                undo(model.password);
                undo(model.username);
                if (model.password) edited.delete(model.password);
                if (model.username) edited.delete(model.username);
                const current = loginForm();
                if (same(current, model)) request(current, true);
            }
        }
    });

    function onInput(event) {
        if (event.isTrusted) { typed(event); return; }
        if (event.target?.localName !== "input") return;
        // A framework can echo the same trusted edit back to the field.
        // A replaced value, even without a second event, is never offered.
        if (!lastTyped.has(event.target) || lastTyped.get(event.target) !== event.target.value) {
            lastTyped.delete(event.target);
            edited.delete(event.target);
        }
        if (active?.username === event.target) {
            const previous = inserted.get(active.password);
            if (previous && nameOf(active) !== previous.account) undo(active.password);
        }
    }

    function watch(doc) {
        const controller = new AbortController();
        const events = { capture: true, signal: controller.signal };
        const observer = new MutationObserver(schedule);
        observer.observe(doc, {
            subtree: true, childList: true, attributes: true,
            attributeFilter: ["type","autocomplete","hidden","disabled","readonly","action","formaction",
                "formmethod","method","formtarget","target","aria-hidden","aria-disabled","aria-readonly","inert","class","style",
                "id","name","placeholder","aria-label","aria-labelledby","inputmode","form",
                "open","role","aria-modal","src","srcdoc","sandbox","credentialless"]
        });
        doc.addEventListener("input", onInput, events);
        // A programmatic requestSubmit() can yield a trusted submit event.
        // Require the initiating user click or key press instead.
        for (const name of ["click","keydown"]) doc.addEventListener(name, submitIntent, events);
        for (const name of ["toggle","focus","animationend","transitionend","scroll"]) {
            doc.addEventListener(name, schedule, events);
        }
        return () => { controller.abort(); observer.disconnect(); };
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
    for (const delay of [300, 1000, 2300]) setTimeout(schedule, delay);
    if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
    else start();
})();

