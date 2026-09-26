import Foundation
import Security

/// Stores API keys and console session cookies in the macOS Keychain.
/// Each item is a generic password in the app's bundle-id service, named
/// by account UUID plus a suffix. Items stored under a previous bundle id
/// are migrated on first read.
enum KeychainStore {
    private static let service = "com.arcinix.llmbar"
    private static let legacyService = "com.cyril.llmbar"

    private static func accountName(for accountID: UUID, suffix: String) -> String {
        accountID.uuidString + suffix
    }

    static func saveKey(_ key: String, for accountID: UUID) {
        save(key, name: accountName(for: accountID, suffix: ""))
    }

    static func readKey(for accountID: UUID) -> String? {
        readMigrated(name: accountName(for: accountID, suffix: ""))
    }

    static func deleteKey(for accountID: UUID) {
        delete(name: accountName(for: accountID, suffix: ""))
    }

    static func saveConsoleCookies(_ cookies: String, for accountID: UUID) {
        save(cookies, name: accountName(for: accountID, suffix: "-console-cookies"))
    }

    static func readConsoleCookies(for accountID: UUID) -> String? {
        readMigrated(name: accountName(for: accountID, suffix: "-console-cookies"))
    }

    static func deleteConsoleCookies(for accountID: UUID) {
        delete(name: accountName(for: accountID, suffix: "-console-cookies"))
    }

    /// Reads from the current service; an item last written under the
    /// previous bundle id is copied over once.
    private static func readMigrated(name: String) -> String? {
        if let value = read(name: name, service: service) {
            return value
        }
        guard let legacy = read(name: name, service: legacyService) else { return nil }
        save(legacy, name: name)
        return legacy
    }

    private static func save(_ value: String, name: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]

        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    private static func read(name: String, service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func delete(name: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
