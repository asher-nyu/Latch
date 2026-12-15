import Foundation
import Security

/// A device-local opt-in shared by Latch and its Safari extension. This
/// service contains a single flag, separate from all saved login records.
struct SavePreference: Sendable {
    static let shared = SavePreference(service: "com.asherbloom.Latch.preferences.v1")
    private static let enabledValue = Data([1])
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

    // Never infer consent from a missing, unreadable or malformed flag.
    var isEnabled: Bool { (try? read()) == true }

    func read() throws -> Bool {
        var search = try query()
        search[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &value)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw Failure.unavailable }
        return value as? Data == Self.enabledValue
    }

    func setEnabled(_ enabled: Bool) throws {
        let match = try query()
        if !enabled {
            let status = SecItemDelete(match as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
            return
        }
        var item = match
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = Self.enabledValue
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let flag = [kSecValueData as String: Self.enabledValue]
            status = SecItemUpdate(match as CFDictionary, flag as CFDictionary)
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
