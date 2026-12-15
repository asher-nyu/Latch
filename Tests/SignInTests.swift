import Foundation

@main enum SignInTests {
    static func main() {
        let date = Date()
        var count = 0
        func check(_ ok: Bool, _ message: String) {
            precondition(ok, message)
            count += 1
        }
        let name = "visitor@example.invalid"
        let test = "fictional-password"
        let host = "https://login.example.invalid"
        let site = SiteLogins(origin: host)
        var choices = SiteLogins(origin: host, logins: [Login(username: name, password: nil)])
        check(!choices.needsAccountChoice(kind: "login", username: ""), "single account stays silent")
        choices.logins.append(Login(username: "second@example.invalid", password: nil))
        for kind in ["login", "username", "password"] {
            check(choices.needsAccountChoice(kind: kind, username: ""), "choose account for " + kind)
            check(!choices.needsAccountChoice(kind: kind, username: name), "typed account has priority")
        }
        for kind in ["change", "signup"] {
            check(!choices.needsAccountChoice(kind: kind, username: ""), "no chooser for " + kind)
        }
        choices.preferred = name
        check(!choices.needsAccountChoice(kind: "login", username: ""), "use explicit default")
        choices.preferred = "deleted@example.invalid"
        check(choices.needsAccountChoice(kind: "login", username: ""), "deleted default means ask")
        choices.paused = true
        check(!choices.needsAccountChoice(kind: "login", username: ""), "paused site stays silent")
        var flow = SignInFlow<Int>()
        func propose(_ id: String, _ kind: String, _ account: String, _ value: String?,
                     tab: Int = 1, at target: SiteLogins? = nil) -> Bool {
            flow.propose(tab: tab, site: target ?? site, id: id, kind: kind,
                         username: account, password: value, now: date) != nil
        }
        check(propose("a", "username", name, nil), "username save without SSO")
        check(flow.pending(tab: 2, id: "a") == nil, "never cross tabs")
        check(flow.take(tab: 1, id: "a")?.login == Login(username: name, password: nil), "only a username")
        check(flow.take(tab: 1, id: "a") == nil, "offer once")
        check(propose("b", "username", name, nil), "another identifier step")
        check(flow.lookup(tab: 2, site: site, kind: "password", hint: "") == "", "second tab isolated")
        check(flow.lookup(tab: 1, site: site, kind: "password", hint: "") == name, "retain identifier")
        check(flow.lookup(tab: 1, site: site, kind: "password", hint: "someone else") == nil, "reject conflict")
        check(flow.take(tab: 1, id: "b") == nil, "second step cancels username prompt")
        check(propose("c", "password", "", test), "password on next page")
        check(flow.take(tab: 1, id: "c")?.login == Login(username: name, password: test), "both saved together")
        check(propose("d", "login", name, test), "one-page offer")
        check(flow.take(tab: 1, id: "d", now: date.addingTimeInterval(46)) == nil, "candidate timeout")
        let other = SiteLogins(origin: "https://other.example.invalid")
        check(flow.lookup(tab: 1, site: other, kind: "password", hint: "") == "", "no cross-origin username")
        let saved = SiteLogins(origin: host, logins: [Login(username: name, password: test)])
        check(!propose("e", "username", name, nil, at: saved), "no password downgrade")
        check(!propose("f", "login", name, test, at: saved), "no duplicate")
        check(propose("g", "login", name, "updated", at: saved), "password update")
        check(flow.pending(tab: 1, id: "g")?.login.password == "updated", "current candidate")
        check(propose("h", "change", name, "updated2", at: saved), "change replaces candidate")
        check(flow.pending(tab: 1, id: "g") == nil, "stale confirmation")
        check(flow.lookup(tab: 1, site: SiteLogins(origin: host, paused: true), kind: "login", hint: name) == nil, "pause")
        check(flow.pending(tab: 1, id: "h") == nil, "pause removes pending")
        check(!propose("i", "username", name, test), "wrong kind")
        check(!propose("j", "login", name, ""), "blank password")
        check(propose("k", "username", name, nil), "new step")
        flow.expire(now: date.addingTimeInterval(121))
        check(flow.lookup(tab: 1, site: site, kind: "password", hint: "") == "", "identifier expiry")
        let usernameOnly = SiteLogins(origin: host, logins: [Login(username: name, password: nil)])
        check(propose("savedName", "username", name, nil), "first identifier prompt")
        check(flow.take(tab: 1, id: "savedName") != nil, "user granted save username")
        check(flow.lookup(tab: 1, site: usernameOnly, kind: "password", hint: "") == name, "identifier still known after save")
        check(propose("savedPassword", "password", "", test, at: usernameOnly), "second prompt adds password to existing username")
        check(flow.take(tab: 1, id: "savedPassword")?.login == Login(username: name, password: test), "correct target")

        // Automatic saving requires permission at submission and again at completion.
        typealias Offer = SignInFlow<Int>.Offer
        func submission(_ target: SiteLogins, automatic: Bool = true,
                        account: String = name, value: String? = test) -> Offer? {
            flow.propose(tab: 3, site: target, id: "automatic", kind: value == nil ? "username" : "login",
                         username: account, password: value, automatic: automatic, now: date)
        }
        let declined = submission(site, automatic: false)
        check(declined?.action(in: site, automaticEnabled: false) == .review, "declined automatic saving")
        check(declined?.action(in: site, automaticEnabled: true) == .review, "later opt-in is not retroactive")
        let first = submission(site)
        check(first?.action(in: site, automaticEnabled: true) == .save, "first login after opt-in")
        check(first?.action(in: site, automaticEnabled: false) == .review, "revoked before completion")
        check(first?.action(in: other, automaticEnabled: true) == .skip, "unrelated origin")
        check(first?.action(in: saved, automaticEnabled: true) == .skip, "another save won the race")
        let paused = SiteLogins(origin: host, paused: true)
        check(first?.action(in: paused, automaticEnabled: true) == .skip, "paused while pending")
        check(submission(paused) == nil, "no offers for paused sites")
        check(submission(site, account: "  ")?.action(in: site, automaticEnabled: true) == .skip,
              "missing identity cannot be auto-saved")
        check(submission(site, value: nil)?.action(in: site, automaticEnabled: true) == .save,
              "username-only sign-in")
        let upgrade = submission(usernameOnly)
        check(upgrade?.original == usernameOnly.logins.first &&
              upgrade?.action(in: usernameOnly, automaticEnabled: true) == .save, "upgrade the same username")
        check(submission(saved) == nil, "automatic duplicate")
        check(submission(saved, value: nil) == nil, "automatic username cannot erase a saved password")
        let changed = submission(saved, value: "new-fixture")
        check(changed?.action(in: saved, automaticEnabled: true) == .save, "update the only account")
        check(changed?.action(in: usernameOnly, automaticEnabled: true) == .skip, "stale password snapshot")
        check(changed?.action(in: site, automaticEnabled: true) == .skip, "deleted account stays deleted")
        let alternate = Login(username: "alternate", password: "other-fixture")
        let multiple = SiteLogins(origin: host, logins: saved.logins + [alternate], preferred: name)
        check(submission(saved, account: alternate.username)?.action(in: saved, automaticEnabled: true) == .review,
              "second identity requires a choice")
        check(changed?.action(in: multiple, automaticEnabled: true) == .review,
              "second account appeared while pending")
        check(submission(multiple, value: "new-fixture")?.action(in: multiple, automaticEnabled: true) == .review,
              "preferred account does not bypass a choice")
        print("\(count) sign-in flow checks passed.")
    }
}
