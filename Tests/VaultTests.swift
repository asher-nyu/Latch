#if LATCH_VAULT_TESTS
import CryptoKit
import Foundation
import Security

/// Runs in isolated, sandboxed development hosts. Pass one shared test UUID and a
/// phase per invocation, then invoke cleanup on the shared group even on failure.
@main
enum VaultTests {
    private enum Failure: Error { case wrongHost, check(String) }
    private static let first = "https://login.example.test"
    private static let second = "https://tenant.example.test:8443"
    private static let legacy = "https://example.org"
    private static let bare = "https://example.com"
    private static let www = "https://www.example.com"
    private static let original = Login(username: "synthetic", password: "test-value-1")
    private static let updated = Login(username: "synthetic", password: "test-value-2")

    static func main() {
        do { try run() }
        catch {
            print("Vault test failed: \(error)")
            exit(1)
        }
    }

    private static func run() throws {
        guard CommandLine.arguments.count == 3,
              let token = UUID(uuidString: CommandLine.arguments[1]) else { throw Failure.wrongHost }
        let service = "com.asherbloom.Latch.tests." + token.uuidString
        guard Bundle.main.bundleIdentifier?.hasPrefix(service + ".") == true,
              let group = Bundle.main.object(forInfoDictionaryKey: "LatchKeychainGroup") as? String,
              group.contains("." + service + ".") else { throw Failure.wrongHost }
        let vault = Vault(service: service)
        let preference = SavePreference(service: service + ".preferences")
        let phase = CommandLine.arguments[2]

        switch phase {
        case "opt-in":
            try check(preference.savedChoice() == nil, "first setup has no stored choice")
            try check(SavePreference.defaultChoice, "automatic saving starts checked")
            try check(!preference.isEnabled, "no background saving before setup")
            let badFlag: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: group,
                kSecAttrService as String: preference.service,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrSynchronizable as String: false,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                kSecAttrAccount as String: "automatically-save-logins",
                kSecValueData as String: Data([1, 0])
            ]
            try check(SecItemAdd(badFlag as CFDictionary, nil) == errSecSuccess, "malformed preference fixture")
            try check(!preference.isEnabled, "malformed preference cannot grant consent")
            try preference.setEnabled(true)
            try check(preference.savedChoice() == true, "opt-in repairs malformed preference")
            try preference.setEnabled(false)
            try preference.setEnabled(true)
            try check(preference.isEnabled, "explicit opt-in")
            try check(vault.all().isEmpty, "preference stored outside login service")
        case "opt-isolation":
            try check(preference.savedChoice() == nil, "separate access group cannot see opt-in")
        case "opt-read":
            try check(preference.savedChoice() == true, "Safari extension sees persistent opt-in")
        case "returns":
            MainActor.assumeIsolated {
                ReturnVisits.run(vault: vault, preference: preference)
            }
        case "automatic":
            try testAutomaticSaving(vault, preference: preference)
        case "opt-out":
            try preference.setEnabled(false)
            try check(preference.savedChoice() == false, "explicit opt-out is stored")
        case "opt-disabled":
            try check(preference.savedChoice() == false, "extension distinguishes opt-out from first launch")
            try check(!preference.isEnabled, "extension sees opt-out")
        case "write":
            try check(vault.all().isEmpty, "new test service isn't empty")
            let start = Date()
            try vault.save(original, for: first)
            let saved = try savedLogin(vault, first)
            try check(saved.password == original.password && saved.history.isEmpty, "first save")
            try check(saved.passwordChangedAt.map { $0 >= start && $0 <= Date() } == true, "first save date")
            try vault.setPinned(true, for: first, username: saved.username)
            try check(savedLogin(vault, first) == saved, "pinning preserves login, date and history")
            let sso = Login(username: "synthetic", password: nil)
            try vault.save(sso, for: second)
            try check(vault.site(second).pinnedAccounts == nil, "matching username elsewhere remains unpinned")
            try check(vault.site(second).match(username: nil) == sso, "username-only SSO")
            try check(vault.site(first).match(username: "other") == nil, "wrong account")
            try check(vault.site(first + ":8443").logins.isEmpty, "port scope")
            try check(vault.site("https://other.example.test").logins.isEmpty, "host scope")
            try check(vault.site("https://example.test").logins.isEmpty, "parent scope")
            do {
                try vault.save(updated, for: "http://example.test")
                throw Failure.check("insecure origin")
            } catch VaultError.invalid {}
            let attributes: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: group,
                kSecAttrService as String: service,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrSynchronizable as String: false,
                kSecMatchLimit as String: kSecMatchLimitAll,
                kSecReturnAttributes as String: true
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(attributes as CFDictionary, &result)
            guard status == errSecSuccess, let rows = result as? [[String: Any]] else {
                throw Failure.check("test record attributes")
            }
            try check(rows.count == 2 && rows.allSatisfy { row in
                row[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
            }, "device-only accessible storage")
        case "isolated":
            try check(vault.all().isEmpty, "different access group")
        case "share":
            try check(vault.all().count == 2, "cross-host sharing")
            try check(vault.site(first).pinnedAccounts == [original.username], "pin survives relaunch")
            let saved = try savedLogin(vault, first)
            try check(saved.password == original.password && saved.passwordChangedAt != nil, "cross-host read")
            do {
                try vault.save(updated, for: first)
                throw Failure.check("implicit overwrite")
            } catch VaultError.changed {}
            try vault.save(updated, for: first, replacing: saved)
            let changed = try savedLogin(vault, first)
            try check(changed.history.count == 1 && changed.history.first?.changedAt == saved.passwordChangedAt,
                      "extension records previous date")
            do {
                try vault.save(original, for: first, replacing: saved)
                throw Failure.check("stale replacement")
            } catch VaultError.changed {}
        case "check":
            let saved = try savedLogin(vault, first)
            try check(vault.site(first).pinnedAccounts == [saved.username], "pin survives extension password edits")
            try check(saved.password == updated.password && saved.history.count == 1, "manual update")
            try check(saved.history.first?.password == original.password &&
                      saved.history.first?.replacedAt == saved.passwordChangedAt, "cross-host history")
            try vault.save(updated, for: first, replacing: saved)
            try check(savedLogin(vault, first) == saved, "identical password preserves date and history")
            let alternate = Login(username: "alternate", password: "test-value-3")
            try vault.save(alternate, for: first)
            let other = try savedLogin(vault, first, username: alternate.username)
            try check(other.passwordChangedAt != nil && other.history.isEmpty, "new account has independent history")
            try check(vault.site(first).match(username: nil) == nil, "ambiguous account")
            try vault.rememberUse(other, for: first)
            try check(vault.site(first).match(username: nil) == other, "last sign-in selects the account")
            try check(vault.site(first).pinnedAccounts == [saved.username], "remembering usage preserves pin")
            try vault.setPinned(true, for: first, username: alternate.username)
            try check(vault.site(first).pinnedAccounts == [saved.username, alternate.username], "two pins on one site")
            try vault.setPinned(false, for: first, username: saved.username)
            try check(vault.site(first).pinnedAccounts == [alternate.username], "unpin only one account")
            try check(vault.site(first).match(username: nil) == other, "unpin preserves last-used login")
            do {
                try vault.change(first) { snapshot in
                    try vault.change(first) { $0.paused = true }
                    snapshot.logins.removeAll()
                }
                throw Failure.check("lost concurrent update")
            } catch VaultError.changed {}
            try check(vault.site(first).logins.count == 2, "concurrent edit preservation")
            try check(vault.site(first).match(username: alternate.username) == nil, "paused site")
            try vault.change(first) { site in
                site.paused = false
                site.logins.removeAll { $0.username == alternate.username }
            }
            try check(vault.site(first).lastUsed == nil, "removed account usage")
            try check(vault.site(first).pinnedAccounts == nil, "deleting pinned login removes its pin")
            do {
                try vault.setPinned(true, for: first, username: alternate.username)
                throw Failure.check("stale pin action on deleted account")
            } catch VaultError.missing {}
            try check(savedLogin(vault, first) == saved, "unrelated edits preserve history")
        case "unicode":
            let a = Login(username: "unicode", password: "test-é")
            let expected = "test-e\u{301}"
            let b = Login(username: "unicode", password: expected)
            try vault.save(a, for: second)
            let saved = try savedLogin(vault, second, username: a.username)
            try vault.save(b, for: second, replacing: saved)
            let stored = try savedLogin(vault, second, username: b.username)
            try check(stored.password?.utf8.elementsEqual(expected.utf8) == true, "exact password bytes")
            try check(stored.history.first?.password.utf8.elementsEqual("test-é".utf8) == true,
                      "exact previous password bytes")
        case "legacy":
            try testLegacy(vault, group: group)
        case "history":
            try testHistory(vault)
            try testWWWAccess(vault)
        case "cleanup", "cleanup-preference":
            let testPreference: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccessGroup as String: group, kSecAttrService as String: preference.service,
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrAccount as String: "automatically-save-logins"
            ]
            let result = SecItemDelete(testPreference as CFDictionary)
            try check(result == errSecSuccess || result == errSecItemNotFound, "remove test preference")
            try check(preference.savedChoice() == nil, "temporary preference removed")
            if phase == "cleanup-preference" { break }
            for origin in [first, second, legacy, bare, www] + ReturnVisits.origins {
                try vault.change(origin) { site in
                    site.paused = false
                    site.logins.removeAll()
                }
            }
            try check(vault.all().isEmpty, "cleanup")
        default:
            throw Failure.wrongHost
        }
        print("Vault test phase passed: \(phase)")
    }

    private static func savedLogin(_ vault: Vault, _ origin: String, username: String = "synthetic") throws -> Login {
        guard let login = try vault.site(origin).match(username: username) else { throw Failure.check("missing login") }
        return login
    }

    private static func testAutomaticSaving(_ vault: Vault, preference: SavePreference) throws {
        var flow = SignInFlow<Int>()
        func submit(_ origin: String, _ kind: String, _ account: String, _ password: String?, tab: Int = 1) throws {
            let id = UUID().uuidString
            let site = try vault.safariSite(origin)
            _ = flow.propose(tab: tab, site: site, id: id, kind: kind, username: account,
                             password: password, automatic: preference.isEnabled)
            guard let offer = flow.take(tab: tab, id: id),
                  try offer.action(in: vault.safariSite(origin), automaticEnabled: preference.isEnabled) == .save
            else { throw Failure.check("expected automatic save for \(kind)") }
            try vault.saveFromSafari(offer.login, for: offer.origin, replacing: offer.original, completedSignIn: offer.signIn)
        }

        try submit(first, "login", original.username, original.password)
        let initial = try savedLogin(vault, first)
        try check(initial.password == original.password && initial.passwordChangedAt != nil && initial.history.isEmpty,
                  "automatic first save")
        try submit(first, "change", updated.username, updated.password)
        let changed = try savedLogin(vault, first)
        try check(changed.password == updated.password && changed.history.count == 1 &&
                  changed.history.first?.password == original.password &&
                  changed.history.first?.changedAt == initial.passwordChangedAt &&
                  changed.history.first?.replacedAt == changed.passwordChangedAt, "automatic password history")
        do {
            try vault.saveFromSafari(original, for: first, replacing: initial)
            throw Failure.check("stale automatic replacement")
        } catch VaultError.changed {}
        try check(savedLogin(vault, first) == changed, "stale replacement preserves history")

        try check(vault.site(first).lastUsed == changed.username, "password change preserves last sign-in")
        let alternate = Login(username: "alternate", password: "test-value-3")
        try submit(first, "login", alternate.username, alternate.password)
        let added = try savedLogin(vault, first, username: alternate.username)
        let pair = try vault.safariSite(first)
        try check(pair.logins == [changed, added] && added.password == alternate.password &&
                  added.history.isEmpty && pair.lastUsed == added.username && pair.match(username: nil) == added,
                  "automatic additional login preserves the first account and remembers the new sign-in")
        try submit(first, "login", alternate.username, "test-value-4")
        let revised = try savedLogin(vault, first, username: alternate.username)
        let afterUpdate = try vault.safariSite(first)
        try check(afterUpdate.logins == [changed, revised] && revised.password == "test-value-4" &&
                  revised.history.map(\.password) == ["test-value-3"] && afterUpdate.match(username: nil) == revised,
                  "automatic update changes only the matching account and its history")
        try vault.rememberUse(changed, for: first)
        try check(vault.safariSite(first).match(username: nil) == changed, "returning to the first account updates autofill")

        try submit(second, "username", original.username, nil)
        try check(savedLogin(vault, second) == Login(username: original.username, password: nil),
                  "automatic username only")
        let site = try vault.safariSite(second)
        try check(flow.lookup(tab: 1, site: site, kind: "password", hint: "") == original.username,
                  "password page retains the same identifier")
        try submit(second, "password", "", original.password)
        let upgraded = try savedLogin(vault, second)
        try check(vault.site(second).logins == [upgraded] && upgraded.password == original.password &&
                  upgraded.passwordChangedAt != nil && upgraded.history.isEmpty, "username upgrade in place")

        // Two tabs on one identity provider, both using email then password.
        // A second account must not turn either step into a save confirmation.
        let oneAccount = try vault.safariSite(second)
        _ = flow.propose(tab: 3, site: oneAccount, id: "known", kind: "username",
                         username: original.username, password: nil, automatic: preference.isEnabled)
        try submit(second, "username", alternate.username, nil, tab: 4)
        let twoAccounts = try vault.safariSite(second)
        try check(flow.lookup(tab: 4, site: twoAccounts, kind: "password", hint: "") == alternate.username &&
                  flow.lookup(tab: 3, site: twoAccounts, kind: "password", hint: "") == original.username,
                  "password steps retain separate identities across tabs")
        try submit(second, "password", "", alternate.password, tab: 4)
        let savedPair = try vault.safariSite(second)
        try check(savedPair.logins.count == 2 && savedPair.match(username: original.username) == upgraded &&
                  savedPair.match(username: alternate.username)?.password == alternate.password,
                  "two-step auto-save leaves the other account intact")
        try check(savedPair.match(username: "")?.username == alternate.username, "latest successful account fills")
        func repeatLogin(_ id: String) throws -> SignInFlow<Int>.Offer {
            guard let offer = flow.propose(tab: 3, site: savedPair, id: id, kind: "password",
                                           username: "", password: original.password, automatic: true),
                  offer.usageOnly, offer.login == upgraded else { throw Failure.check("usage only") }
            return offer
        }
        _ = try repeatLogin("rejected")
        _ = flow.take(tab: 3, id: "rejected")
        try check(vault.site(second) == savedPair, "failed attempt does not change the selected account")
        _ = try repeatLogin("accepted")
        guard let confirmed = flow.take(tab: 3, id: "accepted"),
              try confirmed.action(in: vault.safariSite(second), automaticEnabled: true) == .remember
        else { throw Failure.check("unchanged account completed sign-in") }
        try vault.rememberUse(confirmed.login, for: second)
        let reopened = try Vault(service: vault.service).safariSite(second)
        try check(reopened.match(username: "") == upgraded && reopened.logins == savedPair.logins,
                  "a return visit follows the new account without changing either password or history")
        try vault.change(second) { $0.logins.removeAll { $0.username == upgraded.username } }
        try check(vault.site(second).lastUsed == nil, "deleted account leaves no usage record")
        do {
            try vault.rememberUse(upgraded, for: second)
            throw Failure.check("removed login remembered")
        } catch VaultError.changed {}
        for origin in [first, second] { try vault.change(origin) { $0.logins.removeAll() } }
    }

    private static func testLegacy(_ vault: Vault, group: String) throws {
        // Write the original v1 format directly to this run's unique service and access group.
        let data = Data(#"{"origin":"https://example.org","paused":false,"logins":[{"username":"synthetic","password":"test-value-1"},{"username":"sso"}]}"#.utf8)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: vault.service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrAccount as String: Data(SHA256.hash(data: Data(legacy.utf8))).base64EncodedString(),
            kSecAttrGeneric as String: Data(UUID().uuidString.utf8),
            kSecValueData as String: data
        ]
        try check(SecItemAdd(item as CFDictionary, nil) == errSecSuccess, "legacy fixture")
        let saved = try savedLogin(vault, legacy)
        try check(saved == original && saved.passwordChangedAt == nil && saved.history.isEmpty, "legacy login")
        try check(vault.site(legacy).pinnedAccounts == nil, "legacy logins start unpinned")
        try check(vault.safariSite("https://www.example.org").match(username: saved.username) == saved,
                  "legacy login works on www without a migration")
        try vault.save(original, for: legacy, replacing: saved)
        try vault.rememberUse(saved, for: legacy)
        try check(savedLogin(vault, legacy) == saved, "legacy date remains unknown until changed")
        try vault.change(legacy) { $0.logins[0] = updated }
        let next = try savedLogin(vault, legacy)
        try check(next.passwordChangedAt != nil && next.history.count == 1 &&
                  next.history.first?.changedAt == nil && next.history.first?.password == saved.password,
                  "first change after upgrade")
        try check(savedLogin(vault, legacy, username: "sso") == Login(username: "sso", password: nil), "legacy SSO")

        // A saved default in an older record must neither invent a past sign-in
        // nor displace a different account the user actually signed in with.
        struct LegacySelection: Encodable {
            let origin: String
            let logins: [Login]
            let paused = false
            let preferred: String
            let lastUsed: String?
        }
        let accounts = try vault.site(legacy).logins
        for recent in [nil, "sso"] as [String?] {
            let old = LegacySelection(origin: legacy, logins: accounts, preferred: next.username, lastUsed: recent)
            let decoded = try JSONDecoder().decode(SiteLogins.self, from: JSONEncoder().encode(old))
            try check(decoded.lastUsed == recent && decoded.match(username: nil)?.username == recent,
                      "legacy preferred account cannot override or substitute for last use")
            try check(decoded.logins == accounts && decoded.match(username: next.username) == next,
                      "legacy account choice preserves both logins, password dates and history")
            let encoded = try JSONEncoder().encode(decoded)
            guard let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                throw Failure.check("expected a site record")
            }
            try check(fields["preferred"] == nil && JSONDecoder().decode(SiteLogins.self, from: encoded) == decoded,
                      "rewriting a legacy record drops the old preference without losing account data")
        }
    }

    private static func testHistory(_ vault: Vault) throws {
        let originalSnapshot = try savedLogin(vault, first)
        do {
            try vault.change(first) { $0.logins.append(updated) }
            throw Failure.check("duplicate account")
        } catch VaultError.changed {}
        try check(savedLogin(vault, first) == originalSnapshot, "duplicate leaves original untouched")
        // The same username on another origin begins with its own empty history.
        let sso = try savedLogin(vault, second)
        try vault.save(original, for: second, replacing: sso)
        let added = try savedLogin(vault, second)
        try check(added.history.isEmpty && added.passwordChangedAt != nil, "adding a password to SSO")
        try vault.save(sso, for: second, replacing: added)
        let removed = try savedLogin(vault, second)
        try check(removed.passwordChangedAt == nil && removed.history.count == 1 &&
                  removed.history.first?.password == original.password, "removing a password")
        try vault.save(original, for: second, replacing: removed)
        let readded = try savedLogin(vault, second)
        try check(readded.history == removed.history, "no entry for an absent password")
        let unicode = try savedLogin(vault, second, username: "unicode")
        do {
            try vault.change(second) { snapshot in
                try vault.clearHistory(for: second, login: unicode)
                snapshot.logins.removeAll()
            }
            throw Failure.check("concurrent clear lost")
        } catch VaultError.changed {}
        try check(savedLogin(vault, second, username: "unicode").history.isEmpty, "concurrent clear preserved")
        try check(savedLogin(vault, second) == readded, "clear stays scoped to username")

        for index in 0...11 {
            try vault.change(first) { $0.logins[0] = Login(username: original.username, password: "example-\(index)") }
        }
        let latest = try savedLogin(vault, first)
        let expected = (1...10).reversed().map { "example-\($0)" }
        try check(latest.history.map(\.password) == expected, "last ten previous passwords, newest first")
        try check(Set(latest.history.map(\.id)).count == 10 && savedLogin(vault, first) == latest, "stable IDs")
        do {
            try vault.clearHistory(for: first, login: originalSnapshot)
            throw Failure.check("stale clear")
        } catch VaultError.changed {}
        try check(savedLogin(vault, first) == latest, "stale clear leaves history untouched")
        try vault.clearHistory(for: first, login: latest)
        let cleared = try savedLogin(vault, first)
        try check(cleared.history.isEmpty && cleared.password == latest.password &&
                  cleared.passwordChangedAt == latest.passwordChangedAt, "clear preserves current password and date")
        try check(savedLogin(vault, second) == readded, "clear stays scoped to origin")
        do {
            try vault.save(updated, for: first, replacing: latest)
            throw Failure.check("stale edit after clearing history")
        } catch VaultError.changed {}
    }

    private static func testWWWAccess(_ vault: Vault) throws {
        let name = "shared"
        let identifier = Login(username: name, password: nil)
        let initial = Login(username: name, password: "first-fixture")
        let next = Login(username: name, password: "second-fixture")
        let other = Login(username: "local", password: "local-fixture")
        func rejectEdit(_ snapshot: Login, _ message: String) throws {
            do {
                try vault.saveFromSafari(Login(username: snapshot.username, password: "unexpected"),
                                         for: www, replacing: snapshot)
                throw Failure.check(message)
            } catch VaultError.changed {}
        }

        try vault.save(identifier, for: bare)
        try vault.setPinned(true, for: bare, username: name)
        try check(vault.safariSite(www).match(username: nil) == identifier, "www enabled by default")
        try check(vault.safariSite("https://www.login.example.test").logins.isEmpty, "unknown suffix stays exact")
        do {
            try vault.setWWWAccess(true, for: bare, username: other.username)
            throw Failure.check("changed www access for a missing account")
        } catch VaultError.missing {}
        do {
            try vault.setWWWAccess(true, for: second, username: original.username)
            throw Failure.check("approved a nonstandard port")
        } catch VaultError.invalid {}

        try vault.save(other, for: bare)
        try check(vault.safariSite(www).match(username: nil) == nil, "ambiguous login on www")
        let otherSaved = try savedLogin(vault, bare, username: other.username)
        try vault.rememberUse(otherSaved, for: www)
        try check(vault.site(bare).lastUsed == other.username &&
                  vault.safariSite(www).match(username: nil) == otherSaved && vault.site(www).logins.isEmpty,
                  "www remembers the used account on the original record")
        try vault.setWWWAccess(false, for: bare, username: other.username)
        let shared = try vault.safariSite(www)
        try check(shared.origin == www && shared.logins == [identifier] && shared.lastUsed == nil,
                  "www hides restricted accounts and their usage")
        do {
            try vault.rememberUse(otherSaved, for: www)
            throw Failure.check("remembered a restricted account")
        } catch VaultError.changed {}
        let restricted = try vault.site(bare)
        try check(restricted.exactOnlyAccounts == [other.username] && restricted.match(username: nil)?.username == other.username,
                  "opt-out persists without changing the last login on the original site")
        try check(vault.safariSite(www + ":8443").logins.isEmpty &&
                  vault.safariSite("https://login.example.com").logins.isEmpty, "www scope")
        try rejectEdit(savedLogin(vault, bare, username: other.username), "opted-out account update")

        try vault.saveFromSafari(initial, for: www, replacing: identifier)
        let added = try savedLogin(vault, bare, username: name)
        try check(added.password == initial.password && added.history.isEmpty && added.passwordChangedAt != nil,
                  "www upgrade from username only")
        try vault.saveFromSafari(next, for: www, replacing: added)
        let changed = try savedLogin(vault, bare, username: name)
        try check(vault.site(bare).pinnedAccounts == [name], "pin survives www password update")
        try check(changed.password == next.password && changed.history.map(\.password) == ["first-fixture"] &&
                  changed.history.first?.changedAt == added.passwordChangedAt &&
                  changed.history.first?.replacedAt == changed.passwordChangedAt, "www edit preserves source history")
        try check(vault.safariSite(www).match(username: nil) == changed && vault.site(www).logins.isEmpty &&
                  !vault.all().contains { $0.origin == www }, "www reads and updates without a duplicate record")
        try rejectEdit(added, "stale www update")

        for origin in [bare, www] {
            try vault.change(origin) { $0.paused = true }
            try check(vault.safariSite(www).logins.isEmpty, "pause on either host blocks sharing")
            try rejectEdit(changed, "pause did not block pending www update")
            try vault.change(origin) { $0.paused = false }
        }
        try vault.setWWWAccess(false, for: bare, username: name)
        try check(vault.safariSite(www).logins.isEmpty, "www revocation")
        try rejectEdit(changed, "revoked www update")
        try vault.setWWWAccess(true, for: bare, username: name)
        try check(vault.safariSite(www).logins == [changed], "restore only one login")
        try vault.setWWWAccess(true, for: bare, username: other.username)
        try check(vault.site(bare).exactOnlyAccounts == nil &&
                  vault.safariSite(www).match(username: nil) == changed, "restoring access preserves the latest sign-in")

        let exact = Login(username: name, password: "separate-fixture")
        try vault.saveFromSafari(exact, for: www, replacing: nil)
        let stored = try savedLogin(vault, www, username: name)
        try check(vault.safariSite(www).logins == [stored] && stored.password == exact.password &&
                  stored.history.isEmpty, "exact login takes precedence over all shared accounts")
        try rejectEdit(changed, "shared snapshot cannot overwrite a newer exact account")
        try vault.saveFromSafari(initial, for: www, replacing: stored)
        try check(savedLogin(vault, www, username: name).history.first?.password == exact.password &&
                  savedLogin(vault, bare, username: name) == changed, "exact update stays independent")

        try vault.change(www) { $0.logins.removeAll() }
        try vault.setWWWAccess(false, for: bare, username: name)
        try vault.setWWWAccess(false, for: bare, username: other.username)
        try vault.change(bare) { $0.logins.removeAll { $0.username == name } }
        try vault.save(identifier, for: bare)
        try check(vault.safariSite(www).logins == [identifier], "deletion clears only that account's opt-out")
        try check(vault.site(bare).pinnedAccounts == nil, "a recreated login does not inherit a deleted pin")
        try vault.change(bare) { $0.logins.removeAll() }
        try check(vault.safariSite(www).logins.isEmpty, "deleted source cannot fill")
        try rejectEdit(changed, "pending update recreated a deleted login")
        try vault.save(initial, for: www)
        try check(vault.safariSite(bare).match(username: name)?.password == initial.password &&
                  vault.site(bare).logins.isEmpty, "www to bare access without copying")
        try vault.setWWWAccess(false, for: www, username: name)
        try check(vault.safariSite(bare).logins.isEmpty, "opt out from www to bare")
        try vault.setWWWAccess(true, for: www, username: name)
        let route = Site.FormRoute(page: bare + "/login", destination: "https://processor.example.org/ui/login.aspx")!
        let different = Site.FormRoute(page: bare + "/login", destination: "https://processor.example.org/other")!
        try check(vault.safariSite(bare).limited(to: route).logins.isEmpty, "no external form by default")
        let current = try savedLogin(vault, www, username: name)
        try vault.rememberUse(current, for: bare)
        try check(vault.safariSite(bare).limited(to: route).lastUsed == nil,
                  "a last-used login never grants permission for another form")
        try vault.approveForm(route, for: current)
        try check(vault.safariSite(bare).limited(to: route).logins == [current], "approved page and form only")
        try check(vault.safariSite(www).limited(to: route).logins.isEmpty, "www approval does not alter the approved page")
        try check(vault.safariSite(bare).limited(to: different).logins.isEmpty, "changed endpoint")
        try vault.setWWWAccess(false, for: www, username: name)
        try vault.setWWWAccess(true, for: www, username: name)
        try check(vault.safariSite(bare).limited(to: route).logins.isEmpty, "revoked form does not reappear")
        for invalid in ["http://processor.example.org/a", bare + "/a", "https://user@processor.example.org/a",
                        "https://processor.example.org:9443/a", "https://processor.example.org/a?q=1",
                        "https://processor.example.org/a#fragment", "https://processor.example.org/a%2Fb"] {
            try check(Site.FormRoute(page: bare + "/login", destination: invalid) == nil, "unsafe or ambiguous route")
        }
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure.check(message) }
    }
}
#endif
