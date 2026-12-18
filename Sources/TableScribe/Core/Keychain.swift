import Foundation
import Security

/// Небольшая обёртка над Keychain для ключа прямого API.
enum Keychain {
    static let service = "local.tablescribe.desktop"
    static let directAPIKeyAccount = "direct-api-key"

#if TABLE_SCRIBE_TEST_BUILD
    static let isTestBackend = true
    private static let storageLock = NSLock()
    private static var storage: [String: String] = [:]

    static func value(for account: String) -> String? {
        storageLock.lock()
        defer { storageLock.unlock() }
        return storage[account]
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        storageLock.lock()
        defer { storageLock.unlock() }
        storage[account] = value
        return true
    }

    static func delete(account: String) {
        storageLock.lock()
        defer { storageLock.unlock() }
        storage.removeValue(forKey: account)
    }
#else
    private static let accessibility = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    static func value(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecParam {
            // Некоторые старые связки ключей не позволяют менять accessibility
            // у существующего элемента; данные сохраняем без потери.
            attributes.removeValue(forKey: kSecAttrAccessible as String)
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            Log.write("keychain: не удалось обновить accessibility")
        }
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = accessibility
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus != errSecSuccess {
                Log.write("keychain: ошибка добавления \(addStatus)")
            }
            return addStatus == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
#endif
}
