import Foundation
import Security

public enum Keychain {
    private static func query(_ account: String, legacy: Bool = false) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.emaildan.dan.session",
            kSecAttrAccount as String: account
        ]
        if let group = Bundle.main.object(forInfoDictionaryKey: "PMKeychainGroup") as? String {
            query[kSecAttrAccessGroup as String] = legacy ? String(group.dropLast(".shared".count)) : group
        }
        return query
    }

    public static func read(_ account: String, legacy: Bool = false) -> String? {
        var q = query(account, legacy: legacy)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func write(_ value: String, for account: String, unlockedOnly: Bool = false) -> Bool {
        let q = query(account)
        let attrs: [String: Any] = [
            kSecAttrAccessible as String: unlockedOnly ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(value.utf8)
        ]
        let result = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if result != errSecItemNotFound { return result == errSecSuccess }
        return SecItemAdd(q.merging(attrs) { _, value in value } as CFDictionary, nil) == errSecSuccess
    }

    public static func removeLegacyToken() {
        SecItemDelete(query("appToken", legacy: true) as CFDictionary)
    }

    public static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
