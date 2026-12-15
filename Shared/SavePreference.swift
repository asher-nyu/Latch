import Foundation
import Security

/// A device-local choice shared by Latch and its Safari extension. This
/// service contains a single flag, separate from all saved login records.
struct SavePreference: Sendable {
    static let shared = SavePreference(service: "com.asherbloom.Latch.preferences.v1")
    static let defaultChoice = true
    private static let enabledValue = Data([1])
    private static let disabledValue = Data([0])
    let service: String

    private func query() throws -> [String: Any] {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "LatchKeychainGroup") as? String,
              !group.isEmpty else { throw Failure.unavailable }
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: group,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "automatically-save-logins",
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
    }

    // The app presents the default during setup. The extension acts only on
    // the saved choice, never on a missing, unreadable or malformed flag.
    var isEnabled: Bool { (try? savedChoice()) == true }

    func savedChoice() throws -> Bool? {
        var search = try query()
        search[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.unavailable }
        return value as? Data == Self.enabledValue
    }

    func setEnabled(_ enabled: Bool) throws {
        let match = try query()
        let flag = enabled ? Self.enabledValue : Self.disabledValue
        var item = match
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = flag
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes = [kSecValueData as String: flag]
            status = SecItemUpdate(match as CFDictionary, changes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    private enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? {
            "Latch couldn’t access its preference in Keychain. Unlock your Mac and try again."
        }
    }
}
