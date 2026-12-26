import Foundation
import Security

/// Keychain-backed JSON. Used instead of files because Apple TV has no permanent app documents,
/// and because IPTV addresses usually contain the account password.
enum SecureStore {
    private static func query(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "ithamedia", kSecAttrAccount: key]
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        var request = query(key)
        request[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func remove(key: String) { SecItemDelete(query(key) as CFDictionary) }

    /// Removes everything the app has saved.
    static func eraseAll() -> Bool {
        let all: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "ithamedia"]
        let status = SecItemDelete(all as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    @discardableResult
    static func save<T: Encodable>(_ value: T, key: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let update = [kSecValueData: data] as CFDictionary
        var status = SecItemUpdate(query(key) as CFDictionary, update)
        if status == errSecItemNotFound {
            var item = query(key)
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(item as CFDictionary, nil)
        }
        return status == errSecSuccess
    }
}
