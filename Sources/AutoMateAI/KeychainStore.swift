import Foundation
import Security

/// Sekrety funkcji AI: tylko w Pęku kluczy, nigdy w UserDefaults ani w logach.
public enum KeychainStore {
    private static let service = "pl.automate.ai"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    @discardableResult
    public static func save(_ secret: String, account: String) -> Bool {
        delete(account: account)
        var item = query(account)
        item[kSecValueData as String] = Data(secret.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    public static func read(account: String) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func delete(account: String) { SecItemDelete(query(account) as CFDictionary) }
}
