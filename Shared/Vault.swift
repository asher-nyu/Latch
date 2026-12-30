import Foundation
import Combine
import CryptoKit
import Security

/// A change hint only. Never send a site, account, credential or count.
/// The receiver always reads its own Keychain and ignores message contents.
struct LibraryChanges: Sendable {
    static let safari = LibraryChanges(name: Notification.Name("com.asherbloom.Latch.libraryChanged"))
    let name: Notification.Name

    func post() {
        // AppKit suspends ordinary delivery while Safari is in front.
        DistributedNotificationCenter.default().postNotificationName(
            name, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    var updates: AnyPublisher<Void, Never> {
        DistributedNotificationCenter.default().publisher(for: name)
            .map { _ in () }
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}

struct PasswordHistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let password: String
    let changedAt: Date?
    let replacedAt: Date

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.changedAt == rhs.changedAt && lhs.replacedAt == rhs.replacedAt &&
            lhs.password.utf8.elementsEqual(rhs.password.utf8)
    }
}

struct Login: Codable, Identifiable, Equatable {
    static let historyLimit = 10
    let username: String
    let password: String?
    private(set) var passwordChangedAt: Date?
    fileprivate(set) var history: [PasswordHistoryEntry]
    var id: String { username }

    init(username: String, password: String?) {
        self.username = username
        self.password = password
        history = []
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        username = try fields.decode(String.self, forKey: .username)
        password = try fields.decodeIfPresent(String.self, forKey: .password)
        // Older records have neither a change date nor a password history.
        passwordChangedAt = try fields.decodeIfPresent(Date.self, forKey: .passwordChangedAt)
        history = try fields.decodeIfPresent([PasswordHistoryEntry].self, forKey: .history) ?? []
    }

    func hasSamePassword(as other: Login) -> Bool {
        switch (password, other.password) {
        case (nil, nil): return true
        case let (left?, right?): return left.utf8.elementsEqual(right.utf8)
        default: return false
        }
    }

    static func == (lhs: Login, rhs: Login) -> Bool {
        lhs.username == rhs.username && lhs.hasSamePassword(as: rhs) &&
            lhs.passwordChangedAt == rhs.passwordChangedAt && lhs.history == rhs.history
    }

    /// Always derive history from this origin's latest record, even for an edit from another host.
    fileprivate func recordingChange(from old: Login?, at date: Date) -> Login {
        if let old, hasSamePassword(as: old) { return old }
        var next = Login(username: username, password: password)
        if password != nil { next.passwordChangedAt = date }
        if let old {
            next.history = old.history
            if let previous = old.password {
                let entry = PasswordHistoryEntry(id: UUID(), password: previous,
                                                 changedAt: old.passwordChangedAt, replacedAt: date)
                next.history = [entry] + old.history.prefix(Self.historyLimit - 1)
            }
        }
        return next
    }
}

struct SiteLogins: Codable, Identifiable, Equatable {
    let origin: String
    var logins: [Login] = []
    var paused = false
    var preferred: String?
    // Separate from an explicitly chosen default. Older sites may have no history.
    var lastUsed: String?
    // The library order is independent of the default account used by Safari.
    var pinnedAccounts: Set<String>?
    var exactOnlyAccounts: Set<String>?
    var approvedForms: [String: Site.FormRoute]?

    func limited(to route: Site.FormRoute) -> SiteLogins {
        guard Site.origin(route.page) == origin else { return SiteLogins(origin: origin) }
        let permitted = logins.filter { approvedForms?[$0.username] == route }
        let selected = preferred.flatMap { name in permitted.contains { $0.username == name } ? name : nil }
        let recent = lastUsed.flatMap { name in permitted.contains { $0.username == name } ? name : nil }
        return SiteLogins(origin: origin, logins: permitted, paused: paused, preferred: selected, lastUsed: recent)
    }
    var id: String { origin }

    func match(username: String?) -> Login? {
        guard !paused else { return nil }
        if let username, !username.isEmpty {
            return logins.first { $0.username == username }
        }
        if logins.count == 1 { return logins.first }
        if let preferred, let fixed = logins.first(where: { $0.username == preferred }) { return fixed }
        guard let lastUsed else { return nil }
        return logins.first { $0.username == lastUsed }
    }
}

enum VaultError: LocalizedError {
    case invalid, changed, missing, unreadable, status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalid: return "Enter an HTTPS website and a username."
        case .changed: return "This login changed. Reopen it to review the latest version."
        case .missing: return "This login is no longer saved."
        case .unreadable: return "Latch couldn’t read this login. Its Keychain item was preserved."
        case .status(let code):
            if code == errSecInteractionNotAllowed { return "Unlock your Mac to use Latch." }
            return "Keychain is unavailable (\(code)). Try again after unlocking your Mac."
        }
    }
}

/// One encrypted record per origin. A www match never copies the password
/// or its history into a second Keychain item.
struct Vault {
    static let shared = Vault(service: "com.asherbloom.Latch.logins.v1")
    let service: String

    private var query: [String: Any] {
        var result: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
        if let group = Bundle.main.object(forInfoDictionaryKey: "LatchKeychainGroup") as? String {
            result[kSecAttrAccessGroup as String] = group
        }
        return result
    }

    private func key(_ origin: String) throws -> [String: Any] {
        guard Site.origin(origin) == origin else { throw VaultError.invalid }
        var match = query
        match[kSecAttrAccount as String] = Data(SHA256.hash(data: Data(origin.utf8))).base64EncodedString()
        return match
    }

    private func read(_ match: [String: Any]) throws -> [(SiteLogins, Data)] {
        var search = match
        search[kSecMatchLimit as String] = kSecMatchLimitAll
        search[kSecReturnAttributes as String] = true
        search[kSecReturnData as String] = true
        var output: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &output)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw VaultError.status(status) }
        guard let rows = output as? [[String: Any]] else { throw VaultError.unreadable }
        return try rows.map { row in
            guard let data = row[kSecValueData as String] as? Data,
                  let version = row[kSecAttrGeneric as String] as? Data,
                  let record = try? JSONDecoder().decode(SiteLogins.self, from: data),
                  Site.origin(record.origin) == record.origin else { throw VaultError.unreadable }
            return (record, version)
        }
    }

    func all() throws -> [SiteLogins] {
        try read(query).map(\.0).sorted { $0.origin.localizedStandardCompare($1.origin) == .orderedAscending }
    }

    func site(_ origin: String) throws -> SiteLogins {
        let item = try read(key(origin)).first?.0 ?? SiteLogins(origin: origin)
        guard item.origin == origin else { throw VaultError.unreadable }
        return item
    }

    func safariSite(_ origin: String) throws -> SiteLogins {
        let exact = try site(origin)
        guard exact.logins.isEmpty, !exact.paused,
              let counterpart = Site.wwwCounterpart(origin) else { return exact }
        let source = try site(counterpart)
        guard !source.paused else { return exact }
        let accounts = source.logins.filter { source.exactOnlyAccounts?.contains($0.username) != true }
        guard !accounts.isEmpty else { return exact }
        let preferred = source.preferred.flatMap { name in accounts.contains { $0.username == name } ? name : nil }
        let authorized = source.approvedForms?.filter { pair in accounts.contains { $0.username == pair.key } }
        let recent = source.lastUsed.flatMap { name in accounts.contains { $0.username == name } ? name : nil }
        return SiteLogins(origin: origin, logins: accounts, preferred: preferred, lastUsed: recent, approvedForms: authorized)
    }

    func approveForm(_ route: Site.FormRoute, for login: Login) throws {
        guard let origin = Site.origin(route.page) else { throw VaultError.invalid }
        let exact = try site(origin)
        guard !exact.paused else { throw VaultError.changed }
        let storage = exact.logins.isEmpty ? Site.wwwCounterpart(origin) : origin
        guard let storage else { throw VaultError.missing }
        try update(storage) { item in
            guard !item.paused, item.logins.contains(login),
                  storage == origin || item.exactOnlyAccounts?.contains(login.username) != true else {
                throw VaultError.changed
            }
            var approvals = item.approvedForms ?? [:]
            approvals[login.username] = route
            item.approvedForms = approvals
        }
    }

    func setPinned(_ pinned: Bool, for origin: String, username: String) throws {
        try update(origin) { record in
            guard record.logins.contains(where: { $0.username == username }) else { throw VaultError.missing }
            var names = record.pinnedAccounts ?? []
            if pinned { names.insert(username) } else { names.remove(username) }
            record.pinnedAccounts = names.isEmpty ? nil : names
        }
    }

    func setWWWAccess(_ enabled: Bool, for origin: String, username: String) throws {
        guard Site.wwwCounterpart(origin) != nil else { throw VaultError.invalid }
        try update(origin) { record in
            guard record.logins.contains(where: { $0.username == username }) else { throw VaultError.missing }
            var restricted = record.exactOnlyAccounts ?? []
            if enabled { restricted.remove(username) } else { restricted.insert(username) }
            record.exactOnlyAccounts = restricted.isEmpty ? nil : restricted
            if !enabled, let route = record.approvedForms?[username], Site.origin(route.page) != origin {
                record.approvedForms?[username] = nil
            }
        }
    }

    /// A completed sign-in with an unchanged login updates only the account selection.
    func rememberUse(_ login: Login, for origin: String) throws {
        let exact = try site(origin)
        guard !exact.paused else { throw VaultError.changed }
        let storage = exact.logins.isEmpty ? Site.wwwCounterpart(origin) : origin
        guard let storage else { throw VaultError.missing }
        try update(storage) { record in
            guard !record.paused, record.logins.contains(login),
                  storage == origin || record.exactOnlyAccounts?.contains(login.username) != true else {
                throw VaultError.changed
            }
            record.lastUsed = login.username
        }
    }

    func saveFromSafari(_ login: Login, for origin: String, replacing old: Login?, completedSignIn: Bool = true) throws {
        let exact = try site(origin)
        guard !exact.paused else { throw VaultError.changed }
        if let old, exact.logins.isEmpty, let other = Site.wwwCounterpart(origin) {
            try change(other) { record in
                guard !record.paused, record.exactOnlyAccounts?.contains(old.username) != true,
                      old.username == login.username, let index = record.logins.firstIndex(of: old),
                      let password = login.password, !password.isEmpty, password.utf8.count <= 8192 else {
                    throw VaultError.changed
                }
                record.logins[index] = login
                if completedSignIn { record.lastUsed = login.username }
            }
        } else {
            try save(login, for: origin, replacing: old, completedSignIn: completedSignIn)
        }
    }

    func change(_ origin: String, _ edit: (inout SiteLogins) throws -> Void) throws {
        try update(origin) { site in
            let before = site.logins
            try edit(&site)
            guard site.logins != before else { return }

            let previous = Dictionary(grouping: before, by: \.username)
            guard previous.count == before.count else { throw VaultError.unreadable }
            let now = Date()
            var usernames = Set<String>()
            site.logins = try site.logins.map { login in
                guard usernames.insert(login.username).inserted else { throw VaultError.changed }
                return login.recordingChange(from: previous[login.username]?.first, at: now)
            }
        }
    }

    func clearHistory(for origin: String, login: Login) throws {
        try update(origin) { site in
            guard let index = site.logins.firstIndex(where: { $0.username == login.username }) else {
                throw VaultError.missing
            }
            guard site.logins[index] == login else { throw VaultError.changed }
            site.logins[index].history.removeAll()
        }
    }

    /// A version in the match prevents an older popover from overwriting a concurrent edit.
    private func update(_ origin: String, _ edit: (inout SiteLogins) throws -> Void) throws {
        var match = try key(origin)
        let existing = try read(match).first
        var item = existing?.0 ?? SiteLogins(origin: origin)
        guard item.origin == origin else { throw VaultError.unreadable }
        try edit(&item)
        if !item.logins.contains(where: { $0.username == item.preferred }) { item.preferred = nil }
        if !item.logins.contains(where: { $0.username == item.lastUsed }) { item.lastUsed = nil }
        if let pins = item.pinnedAccounts {
            let remaining = pins.intersection(item.logins.map(\.username))
            item.pinnedAccounts = remaining.isEmpty ? nil : remaining
        }
        if let restricted = item.exactOnlyAccounts {
            let remaining = restricted.intersection(item.logins.map(\.username))
            item.exactOnlyAccounts = remaining.isEmpty ? nil : remaining
        }
        if let rules = item.approvedForms {
            let active = rules.filter { pair in item.logins.contains { $0.username == pair.key } }
            item.approvedForms = active.isEmpty ? nil : active
        }
        guard item != existing?.0 else { return }

        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(item),
            kSecAttrGeneric as String: Data(UUID().uuidString.utf8)
        ]
        let status: OSStatus
        if let (_, version) = existing {
            match[kSecAttrGeneric as String] = version
            if item.logins.isEmpty && !item.paused {
                status = SecItemDelete(match as CFDictionary)
            } else {
                status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
            }
        } else {
            guard !item.logins.isEmpty || item.paused else { return }
            match[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            match.merge(attributes) { _, latest in latest }
            status = SecItemAdd(match as CFDictionary, nil)
        }
        if status == errSecItemNotFound || status == errSecDuplicateItem { throw VaultError.changed }
        guard status == errSecSuccess else { throw VaultError.status(status) }
        if Bundle.main.bundleIdentifier == "com.asherbloom.Latch.Extension" {
            LibraryChanges.safari.post()
        }
    }

    func save(_ login: Login, for origin: String, replacing old: Login? = nil, completedSignIn: Bool = false) throws {
        guard !login.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              login.username.utf8.count <= 1024, (login.password?.utf8.count ?? 0) <= 8192,
              login.password != "" else { throw VaultError.invalid }
        try change(origin) { site in
            if completedSignIn {
                guard !site.paused else { throw VaultError.changed }
                site.lastUsed = login.username
            }
            if let old {
                guard let index = site.logins.firstIndex(of: old),
                      old.username == login.username else { throw VaultError.changed }
                site.logins[index] = login
            } else {
                guard !site.logins.contains(where: { $0.username == login.username }) else { throw VaultError.changed }
                site.logins.append(login)
            }
        }
    }
}
