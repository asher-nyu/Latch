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
        for origin in ["https://www.shutterstock.com", "https://shutterstock.com"] {
            var page = SiteLogins(origin: origin)
            check(page.standaloneSignIn?.absoluteString == "https://accounts.shutterstock.com/login", "fixed account destination")
            page.paused = true
            check(page.standaloneSignIn == nil, "no action on a paused site")
        }
        for origin in [host, "https://accounts.shutterstock.com", "https://shutterstock.com.example.invalid",
                       "https://www.shutterstock.com:444", "http://www.shutterstock.com"] {
            check(SiteLogins(origin: origin).standaloneSignIn == nil, "do not offer an account link for other origins")
        }
        var choices = SiteLogins(origin: host, logins: [Login(username: name, password: nil)])
        check(choices.match(username: "")?.username == name, "single account stays silent")
        let another = "second@example.invalid"
        choices.logins.append(Login(username: another, password: nil))
        check(choices.match(username: "") == nil, "no arbitrary account on first visit")
        choices.lastUsed = another
        check(choices.match(username: nil)?.username == another, "last account for empty fields")
        check(choices.match(username: name)?.username == name, "typed account takes priority")
        check(choices.match(username: "unknown") == nil, "never fill a different account")
        choices.pinnedAccounts = [name]
        check(choices.match(username: "")?.username == another, "pinning cannot override the last-used account")
        choices.lastUsed = name
        check(choices.match(username: "")?.username == name, "a subsequent sign-in changes the suggested account")
        check(choices.match(username: another)?.username == another, "entered email beats the most recent sign-in")
        choices.lastUsed = "deleted@example.invalid"
        check(choices.match(username: nil) == nil, "never guess after deletion")
        choices.paused = true
        choices.lastUsed = another
        check(choices.match(username: nil) == nil, "paused site stays silent")
        var flow = SignInFlow<Int>()
        #if APPLE_IMPORT_TESTS
        // A standalone login and its embedded equivalent share only the
        // account origin. The containing site never receives a second row.
        for firstInDialog in [false, true] {
            let account = "https://accounts.shutterstock.com"
            let root = "https://www.shutterstock.com"
            let dialog = firstInDialog ? root : nil
            var record = SiteLogins(origin: account)
            let first = firstInDialog ? 7 : 6
            let created = flow.propose(tab: first, site: record, id: "attempt", kind: "login",
                                       username: name, password: test, automatic: true, verifiedPath: "/login",
                                       submittedDocument: "form", embeddingOrigin: dialog, now: date)
            check(created?.requiresAccountReturn == true, "wait for successful sign-in")
            let landing = URL(string: root + "/")!
            check(flow.accountReturn(tab: first, to: landing, document: "parent", now: date)?.id == "attempt",
                  "accept a signed-in homepage in the same tab")
            let offer = flow.take(tab: first, id: "attempt", now: date)!
            check(offer.action(in: record, automaticEnabled: true) == .save, "save in account host")
            check(offer.action(in: SiteLogins(origin: root), automaticEnabled: true) == .skip,
                  "never copy to embedding page")
            record.logins = [offer.login]
            for target in [6, 7] {
                let hint = flow.lookup(tab: target, site: record, kind: "login", hint: "", now: date)
                let filled = record.match(username: hint)
                check(filled?.username == name && filled?.password == test, "both fields for either route")
            }
        }
        do {
            let site = SiteLogins(origin: "https://login.photos.co.uk")
            func embed(_ parent: String) -> SignInFlow<Int>.Offer? {
                flow.propose(tab: 7, site: site, id: "photos", kind: "login", username: name,
                             password: test, automatic: true, verifiedPath: "/sign-in", submittedDocument: "frame",
                             embeddingOrigin: parent, now: date)
            }
            check(embed("https://other.co.uk") == nil, "sharing a suffix is insufficient")
            let submitted = embed("https://photos.co.uk")
            check(submitted?.allowsAccountReturn(to: URL(string: "https://photos.co.uk/home")!) == true,
                  "generic embedded login returns to original parent")
            check(submitted?.allowsAccountReturn(to: URL(string: "https://cdn.photos.co.uk/")!) == false,
                  "other siblings cannot confirm a dialog")
            flow.cancel(tab: 7)
        }
        #endif
        // A known account page can acknowledge a completed login. This does
        // not give that page a copy of the login or change its owning site.
        do {
            let source = SiteLogins(origin: "https://accounts.shutterstock.com")
            let profile = URL(string: "https://www.shutterstock.com/account/profile")!
            let tab = 90
            func offer(_ at: SiteLogins = source, path: String? = "/login", kind: String = "login",
                       automatic: Bool = true) -> SignInFlow<Int>.Offer? {
                flow.propose(tab: tab, site: at, id: "stock", kind: kind, username: name,
                             password: kind == "username" ? nil : test, automatic: automatic,
                             verifiedPath: path, submittedDocument: "source", now: date)
            }
            let login = offer()!
            check(flow.accountReturn(tab: tab, to: profile, document: "target")?.id == login.id, "early profile readiness")
            check(flow.accountReturn(tab: tab, to: profile, document: "source") == nil, "same document")
            check(flow.accountReturn(tab: tab + 1, to: profile, document: "target") == nil, "other tab")
            check(flow.accountReturn(tab: tab, to: profile, document: "target", now: date.addingTimeInterval(46)) == nil,
                  "readiness cannot revive an expired sign-in")
            for landing in ["https://www.shutterstock.com", "https://shutterstock.com"] {
                for path in ["/", "/account", "/account/", "/account/profile", "/account/profile/?view=profile"] {
                    check(login.allowsAccountReturn(to: URL(string: landing + path)!), "valid account page")
                }
                check(login.action(in: SiteLogins(origin: landing), automaticEnabled: true) == .skip,
                      "never store at the return origin")
            }
            for address in ["https://shutterstock.com/signup", "https://shutterstock.com/accounting",
                            "https://shutterstock.com/account/settings", "https://shutterstock.com/account/%70rofile",
                            "http://shutterstock.com/account/profile", "https://accounts.shutterstock.com/account",
                            "https://cdn.shutterstock.com/account", "https://www.shutterstock.com:444/account",
                            "https://shutterstock.com.example.invalid/account", "https://example.invalid@shutterstock.com/account"] {
                check(!login.allowsAccountReturn(to: URL(string: address)!), "reject unrelated account pages")
            }
            check(flow.pending(tab: tab + 1, id: login.id) == nil, "return bound to tab")
            check(flow.pending(tab: tab, id: "earlier") == nil, "return bound to offer")
            check(flow.pending(tab: tab, id: login.id, now: date.addingTimeInterval(46)) == nil, "expired return")
            check(flow.take(tab: tab, id: login.id)?.action(in: source, automaticEnabled: true) == .save,
                  "save to accounts after confirmation")
            check(flow.take(tab: tab, id: login.id) == nil, "no duplicate on repeated checks")
            _ = offer()
            check(!flow.returnedToLogin(tab: tab, origin: source.origin, path: "/login", document: "source"),
                  "edits do not discard the current attempt")
            check(!flow.returnedToLogin(tab: tab, origin: host, path: "/login", document: "other"),
                  "a different origin cannot cancel the login")
            check(flow.returnedToLogin(tab: tab, origin: source.origin, path: "/login", document: "next"),
                  "a fresh login document ends an unconfirmed submission")
            check(flow.accountReturn(tab: tab, to: profile, document: "late") == nil,
                  "a delayed profile reply cannot save a previous attempt")
            check(offer(site)?.allowsAccountReturn(to: profile) == false, "unrelated source")
            check(offer(path: nil)?.allowsAccountReturn(to: profile) == false, "missing source verification")
            check(offer(path: "/reset")?.allowsAccountReturn(to: profile) == false, "unrelated source path")
            check(offer(automatic: false)?.allowsAccountReturn(to: profile) == false, "manual save remains manual")
            for kind in ["signup", "change", "username"] {
                check(offer(kind: kind)?.allowsAccountReturn(to: profile) == false, "only a submitted password login")
            }
            let accounts = SiteLogins(origin: source.origin, logins: [
                Login(username: name, password: test), Login(username: another, password: test)
            ])
            let repeatVisit = offer(accounts)
            check(repeatVisit?.allowsAccountReturn(to: profile) == true &&
                  repeatVisit?.action(in: accounts, automaticEnabled: true) == .remember, "last-used account after redirect")
            flow.cancel(tab: tab)
        }
        do {
            let source = SiteLogins(origin: "https://auth-us.surveymonkey.com")
            let tab = 91
            let home = URL(string: "https://www.surveymonkey.com/home/")!
            func submission(_ sourceSite: SiteLogins, path: String = "/login", document: String? = "password-page")
                -> SignInFlow<Int>.Offer? {
                flow.propose(tab: tab, site: sourceSite, id: "survey", kind: "password", username: name,
                             password: test, automatic: true, verifiedPath: path, submittedDocument: document)
            }
            let offer = submission(source)!
            check(offer.allowsAccountReturn(to: home), "SurveyMonkey regional sign-in returns to Home")
            check(!offer.requiresAccountReturn, "same-host verification step can also complete")
            check(flow.accountReturn(tab: tab, to: home, document: "new")?.id == offer.id, "SurveyMonkey tab")
            check(flow.accountReturn(tab: tab, to: home, document: "password-page") == nil, "original document")
            check(flow.accountReturn(tab: tab + 1, to: home, document: "new") == nil, "other tab")
            for address in ["https://www.surveymonkey.com/login/callback", "https://www.surveymonkey.com/login",
                            "https://www.surveymonkey.com/r/example", "https://www.surveymonkey.com/%68ome/",
                            "https://surveymonkey.com/home/", "https://www.surveymonkey.com:444/home/",
                            "http://www.surveymonkey.com/home/", "https://www.surveymonkey.com.example.invalid/home/"] {
                check(!offer.allowsAccountReturn(to: URL(string: address)!), "SurveyMonkey rejects unrelated returns")
            }
            check(offer.action(in: source, automaticEnabled: true) == .save, "save to the regional login host")
            check(offer.action(in: SiteLogins(origin: SiteLogins.surveyHome), automaticEnabled: true) == .skip,
                  "the home page never receives a credential")
            check(flow.returnedToLogin(tab: tab, origin: source.origin, path: "/login", document: "retry"),
                  "a new login cancels the previous submission")
            check(submission(source, path: "/reset")?.allowsAccountReturn(to: home) == false, "reject password reset")
            check(submission(source, document: nil)?.allowsAccountReturn(to: home) == false, "missing document")
            check(submission(site)?.allowsAccountReturn(to: home) == false, "unrelated login origin")
            flow.cancel(tab: tab)
        }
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
        let multiple = SiteLogins(origin: host, logins: saved.logins + [alternate], lastUsed: name)
        let reuse = submission(multiple, automatic: false, account: alternate.username, value: alternate.password)
        check(reuse?.usageOnly == true && reuse?.action(in: multiple, automaticEnabled: false) == .remember,
              "unchanged login needs no save prompt even with manual saving")
        check(reuse?.action(in: saved, automaticEnabled: true) == .skip, "do not remember a deleted account")
        check(reuse?.action(in: other, automaticEnabled: true) == .skip, "no cross-site usage")
        check(flow.take(tab: 3, id: "automatic", now: date.addingTimeInterval(46)) == nil, "unconfirmed use expires")
        check(submission(multiple, account: alternate.username, value: nil) == nil,
              "starting an email step cannot mark a password account as used")
        let second = submission(saved, account: alternate.username, value: alternate.password)
        check(second?.original == nil && second?.login == alternate &&
              second?.action(in: saved, automaticEnabled: true) == .save, "append a distinct second account")
        check(second?.action(in: saved, automaticEnabled: false) == .review, "second account respects revocation")
        check(second?.action(in: multiple, automaticEnabled: true) == .skip, "second account already added")
        check(changed?.action(in: multiple, automaticEnabled: true) == .save, "unrelated addition preserves the target")
        let update = submission(multiple, account: alternate.username, value: "new-fixture")
        check(update?.original == alternate && update?.action(in: multiple, automaticEnabled: true) == .save,
              "update the exact account even when another was used last")
        check(update?.action(in: saved, automaticEnabled: true) == .skip, "never fall back to the remaining account")
        var edited = multiple
        edited.logins[1] = Login(username: alternate.username, password: "concurrent-edit")
        check(update?.action(in: edited, automaticEnabled: true) == .skip, "preserve a concurrent account edit")
        var ambiguous = multiple
        ambiguous.logins.append(alternate)
        check(update?.action(in: ambiguous, automaticEnabled: true) == .skip, "reject duplicate matching identities")
        check(submission(multiple, automatic: false, value: "new-fixture")?.action(in: multiple, automaticEnabled: true) == .review,
              "a previous sign-in does not grant automatic saving")
        check(submission(multiple, account: "")?.action(in: multiple, automaticEnabled: true) == .skip,
              "a previous sign-in cannot supply a missing save identity")
        check(submission(multiple, account: "third", value: nil)?.action(in: multiple, automaticEnabled: true) == .save,
              "a distinct username-only account can also be added")

        // The next page may ask for both fields again. Choosing another account
        // on the first page must override the last sign-in, including on a rescan.
        let tab = 4
        func startStep(_ account: String, in target: SiteLogins) {
            _ = flow.propose(tab: tab, site: target, id: "identifier", kind: "username",
                             username: account, password: nil, now: date)
        }
        func repeatedUsername(_ hint: String = "", in target: SiteLogins = multiple,
                              edited: Bool = false, after seconds: TimeInterval = 1) -> String? {
            flow.lookup(tab: tab, site: target, kind: "login", hint: hint, usernameEdited: edited,
                        now: date.addingTimeInterval(seconds))
        }
        startStep(alternate.username, in: multiple)
        check(flow.lookup(tab: 5, site: multiple, kind: "login", hint: "", now: date) == "",
              "a blank login in another tab cannot inherit the step")
        check(repeatedUsername() == alternate.username && repeatedUsername(after: 2) == alternate.username,
              "a repeated editable username keeps the submitted account over the last sign-in")
        check(repeatedUsername(alternate.username) == alternate.username, "matching repeated username")
        check(repeatedUsername(name) == nil, "a different page-supplied username blocks autofill")
        check(flow.propose(tab: tab, site: multiple, id: "conflict", kind: "login", username: name,
                           password: "new-fixture", automatic: true, now: date) == nil,
              "a late conflicting account cannot be saved")
        check(repeatedUsername(name, edited: true) == name && repeatedUsername() == "",
              "a trusted edit supersedes the first step")
        startStep(alternate.username, in: multiple)
        check(flow.propose(tab: tab, site: multiple, id: "edit", kind: "login", username: name,
                           password: "new-fixture", usernameEdited: true, now: date)?.login.username == name,
              "an edit and immediate submission use the edited account")
        startStep(alternate.username, in: multiple)
        check(repeatedUsername(in: other) == "" && repeatedUsername() == "", "a different origin clears the step")
        startStep(alternate.username, in: multiple)
        check(repeatedUsername(after: 119) == alternate.username && repeatedUsername(after: 120) == "",
              "rescans cannot prolong the two-minute window")
        startStep(name, in: site)
        check(repeatedUsername(in: site) == name && flow.pending(tab: tab, id: "identifier", now: date) == nil,
              "an editable password page cancels a username-only offer")
        startStep(name, in: usernameOnly)
        check(repeatedUsername(in: usernameOnly) == name, "repeat an already saved username")
        let added = flow.propose(tab: tab, site: usernameOnly, id: "upgrade", kind: "login", username: name,
                                 password: test, automatic: true, now: date)
        check(added?.original == usernameOnly.logins.first && added?.login == saved.logins.first &&
              added?.action(in: usernameOnly, automaticEnabled: true) == .save, "upgrade the repeated username")
        check(repeatedUsername() == "", "completed login submission consumes the step")
        print("\(count) sign-in flow checks passed.")
    }
}
