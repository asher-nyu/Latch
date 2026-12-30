import Foundation

extension SiteLogins {
    static let surveyHome = "https://www.surveymonkey.com"
    static let surveySignIn = "https://auth-us.surveymonkey.com"

    // Open the first-party login in the same tab, without trusting an
    // iframe URL supplied by the surrounding page.
    var standaloneSignIn: URL? {
        guard !paused, origin == "https://www.shutterstock.com" || origin == "https://shutterstock.com" else { return nil }
        return URL(string: "https://accounts.shutterstock.com/login")
    }
}

/// A submission remains in memory until completion. A new navigation alone
/// isn't proof of a successful sign-in.
struct SignInFlow<Tab: Hashable> {
    enum SaveAction: Equatable {
        case skip, review, save, remember
    }

    struct Offer {
        let id: String
        let origin: String
        let login: Login
        let until: Date
        let automatic: Bool
        let original: Login?
        let signIn: Bool
        let verifiedAccountSignIn: Bool
        let submittedDocument: String?
        let embeddingOrigin: String?
        var usageOnly: Bool { original == login }
        private var surveyReturn: Bool {
            (automatic || usageOnly) && embeddingOrigin == nil &&
                verifiedAccountSignIn && submittedDocument != nil && origin == SiteLogins.surveySignIn
        }
        var checksLoginReturn: Bool { requiresAccountReturn || surveyReturn }
        var requiresAccountReturn: Bool {
            (automatic || usageOnly) && (embeddingOrigin != nil ||
                (verifiedAccountSignIn && origin == "https://accounts.shutterstock.com"))
        }

        // Only a status check can cross back to an account home. Keep the
        // login on the original host and never accept a callback as proof.
        func allowsAccountReturn(to url: URL) -> Bool {
            guard let landing = Site.origin(url.absoluteString) else { return false }
            if surveyReturn {
                guard landing == SiteLogins.surveyHome,
                      let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
                else { return false }
                return ["", "/", "/home", "/home/", "/dashboard", "/dashboard/", "/my-surveys", "/my-surveys/"].contains(path)
            }
            guard requiresAccountReturn else { return false }
            if let embeddingOrigin, origin != "https://accounts.shutterstock.com" {
                return landing == embeddingOrigin && Site.canEmbedLogin(parent: embeddingOrigin, account: origin)
            }
            guard verifiedAccountSignIn,
                  let signInURL = SiteLogins(origin: landing).standaloneSignIn,
                  Site.origin(signInURL.absoluteString) == origin,
                  let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
            else { return false }
            return ["", "/", "/account", "/account/", "/account/profile", "/account/profile/"].contains(path)
        }

        func action(in site: SiteLogins, automaticEnabled: Bool) -> SaveAction {
            guard !site.paused, site.origin == origin else { return .skip }
            // A more recent account choice must never redirect this save.
            let matches = site.logins.filter { $0.username == login.username }
            guard matches.count <= 1, matches.first == original else { return .skip }
            if usageOnly { return .remember }
            guard automatic && automaticEnabled else { return .review }
            guard !login.username.isEmpty else { return .skip }
            return .save
        }
    }

    private struct Step {
        let origin: String
        let username: String
        let until: Date
    }

    private var steps = [Tab: Step]()
    private var offers = [Tab: Offer]()

    mutating func expire(now: Date = Date()) {
        steps = steps.filter { $0.value.until > now }
        offers = offers.filter { $0.value.until > now }
    }

    mutating func cancel(tab: Tab) {
        steps[tab] = nil
        offers[tab] = nil
    }

    mutating func lookup(tab: Tab, site: SiteLogins, kind: String, hint: String,
                         usernameEdited: Bool = false, now: Date = Date()) -> String? {
        expire(now: now)
        if site.paused { cancel(tab: tab); return nil }
        if let step = steps[tab], step.origin != site.origin { steps[tab] = nil }
        if kind == "username" || (kind == "login" && usernameEdited) { steps[tab] = nil }
        if kind == "password" || kind == "login" {
            if offers[tab]?.origin == site.origin && offers[tab]?.login.password == nil {
                offers[tab] = nil // An email step is part of this password flow.
            }
            // A second page may repeat the username in an empty editable field.
            // Keep the submitted account through retries, unless the user edits it.
            if let step = steps[tab] {
                guard hint.isEmpty || hint == step.username else { return nil }
                return step.username
            }
        }
        return hint
    }

    mutating func propose(tab: Tab, site: SiteLogins, id: String, kind: String, username: String,
                          password: String?, usernameEdited: Bool = false, automatic: Bool = false,
                          verifiedPath: String? = nil, submittedDocument: String? = nil,
                          embeddingOrigin: String? = nil,
                          now: Date = Date()) -> Offer? {
        expire(now: now)
        guard !site.paused else { cancel(tab: tab); return nil }
        if let parent = embeddingOrigin {
            guard kind == "login", submittedDocument != nil, verifiedPath != nil,
                  Site.canEmbedLogin(parent: parent, account: site.origin) else { return nil }
        }
        let isName = kind == "username"
        guard (isName && password == nil) ||
                (!isName && password?.isEmpty == false && (password?.utf8.count ?? 0) <= 8192) else { return nil }
        var account = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == "login", let step = steps[tab], step.origin == site.origin {
            // The submitted value must still match, even if the page changed it
            // after lookup. A trusted edit may precede the debounced lookup.
            guard !account.isEmpty, usernameEdited || account == step.username else { return nil }
            steps[tab] = nil
        }
        if kind == "password", let step = steps[tab], step.origin == site.origin {
            guard account.isEmpty || account == step.username else { return nil }
            account = step.username
        }
        guard account.utf8.count <= 1024, !isName || !account.isEmpty else { return nil }
        offers[tab] = nil
        if isName {
            steps[tab] = Step(origin: site.origin, username: account, until: now.addingTimeInterval(120))
        }
        let original = site.logins.first { $0.username == account }
        let signIn = isName || kind == "login" || kind == "password"
        var login = Login(username: account, password: password)
        if let saved = original {
            if isName && saved.password != nil { return nil }
            if saved.hasSamePassword(as: login) {
                guard signIn, site.logins.count > 1 else { return nil }
                login = saved // Wait for completion, then update only lastUsed.
            }
        }
        let proposed = Offer(id: id, origin: site.origin,
                             login: login, until: now.addingTimeInterval(45), automatic: automatic,
                             original: original, signIn: signIn,
                             verifiedAccountSignIn: verifiedPath == "/login" && !account.isEmpty &&
                                (kind == "login" || kind == "password"),
                             submittedDocument: submittedDocument, embeddingOrigin: embeddingOrigin)
        offers[tab] = proposed
        return proposed
    }

    func pending(tab: Tab, id: String, now: Date = Date()) -> Offer? {
        guard let offer = offers[tab], offer.id == id, offer.until > now else { return nil }
        return offer
    }

    func accountReturn(tab: Tab, to url: URL, document: String, now: Date = Date()) -> Offer? {
        guard let offer = offers[tab], offer.until > now,
              let original = offer.submittedDocument, original != document,
              offer.allowsAccountReturn(to: url) else { return nil }
        return offer
    }

    // A newly loaded login form ends a previous unconfirmed round trip.
    // Debounced lookups and edits in the original document must not cancel it.
    mutating func returnedToLogin(tab: Tab, origin: String, path: String, document: String,
                                 now: Date = Date()) -> Bool {
        guard let offer = offers[tab], offer.until > now, offer.checksLoginReturn,
              origin == offer.origin, (path == "/login" || offer.embeddingOrigin != nil),
              let submitted = offer.submittedDocument, submitted != document else { return false }
        cancel(tab: tab)
        return true
    }

    mutating func take(tab: Tab, id: String, now: Date = Date()) -> Offer? {
        guard let offer = pending(tab: tab, id: id, now: now) else { return nil }
        offers[tab] = nil
        return offer
    }
}
