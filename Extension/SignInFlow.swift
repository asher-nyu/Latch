import Foundation

extension SiteLogins {
    // The choice of an existing account is independent of saving new logins.
    func needsAccountChoice(kind: String, username: String) -> Bool {
        guard !paused, username.isEmpty, logins.count > 1,
              ["login", "username", "password"].contains(kind) else { return false }
        return match(username: "") == nil
    }
}

/// A submission remains in memory until completion. A new navigation alone
/// isn't proof of a successful sign-in.
struct SignInFlow<Tab: Hashable> {
    enum SaveAction: Equatable {
        case skip, review, save
    }

    struct Offer {
        let id: String
        let origin: String
        let login: Login
        let until: Date
        let automatic: Bool
        let original: Login?

        func action(in site: SiteLogins, automaticEnabled: Bool) -> SaveAction {
            guard !site.paused, site.origin == origin else { return .skip }
            let existing = site.logins.first { $0.username == login.username }
            guard existing == original else { return .skip }
            guard automatic && automaticEnabled else { return .review }
            guard !login.username.isEmpty else { return .skip }
            // A second identity is a new decision. Never replace the sole
            // account just because it is the only one listed for this host.
            if site.logins.count > 1 || (existing == nil && !site.logins.isEmpty) { return .review }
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
                         now: Date = Date()) -> String? {
        expire(now: now)
        if site.paused { cancel(tab: tab); return nil }
        if let step = steps[tab], step.origin != site.origin { steps[tab] = nil }
        if kind == "username" || kind == "login" { steps[tab] = nil }
        if kind == "password" {
            if offers[tab]?.origin == site.origin && offers[tab]?.login.password == nil {
                offers[tab] = nil // An email step is part of this password flow.
            }
            if let step = steps[tab] {
                guard hint.isEmpty || hint == step.username else { return nil }
                return step.username
            }
        }
        return hint
    }

    mutating func propose(tab: Tab, site: SiteLogins, id: String, kind: String, username: String,
                          password: String?, automatic: Bool = false, now: Date = Date()) -> Offer? {
        expire(now: now)
        guard !site.paused else { cancel(tab: tab); return nil }
        let isName = kind == "username"
        guard (isName && password == nil) ||
                (!isName && password?.isEmpty == false && (password?.utf8.count ?? 0) <= 8192) else { return nil }
        var account = username.trimmingCharacters(in: .whitespacesAndNewlines)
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
        if let saved = original {
            if isName { return nil }
            if let old = saved.password, let password, old.utf8.elementsEqual(password.utf8) { return nil }
        }
        let proposed = Offer(id: id, origin: site.origin,
                             login: Login(username: account, password: password),
                             until: now.addingTimeInterval(45), automatic: automatic, original: original)
        offers[tab] = proposed
        return proposed
    }

    func pending(tab: Tab, id: String, now: Date = Date()) -> Offer? {
        guard let offer = offers[tab], offer.id == id, offer.until > now else { return nil }
        return offer
    }

    mutating func take(tab: Tab, id: String, now: Date = Date()) -> Offer? {
        guard let offer = pending(tab: tab, id: id, now: now) else { return nil }
        offers[tab] = nil
        return offer
    }
}
