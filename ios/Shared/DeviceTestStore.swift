#if OSCSYNC_DEVICE_TEST
import Foundation
import Security

protocol DeviceTestStorage {
    func read(_ key: String) -> Data?
    func write(_ data: Data?, for key: String)
}

/// Only the direct-install configuration uses this store. All three binaries
/// must have the same first keychain access group in DeviceTest.entitlements.
struct DeviceTestItems: DeviceTestStorage {
    static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.zosc.oscsync.devshared.settings.v1",
         kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ key: String) -> Data? {
        var query = Self.query(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess else { return nil }
        return data as? Data
    }

    func write(_ data: Data?, for key: String) {
        var query = Self.query(key)
        guard let data else { SecItemDelete(query as CFDictionary); return }
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        guard result == errSecItemNotFound else { return }
        query.merge(fields) { _, updated in updated }
        if SecItemAdd(query as CFDictionary, nil) == errSecDuplicateItem {
            // An extension inserted this key between the update and the add.
            SecItemUpdate(Self.query(key) as CFDictionary, fields as CFDictionary)
        }
    }
}

/// Keep the existing UserDefaults interface used by HubLink and BroadcastGroup.
/// Store one value per key so a status update cannot replace the chosen host.
final class DeviceTestStore: UserDefaults {
    private let storage: DeviceTestStorage
    private static let shared: Set<String> = [
        "computer", "deviceID", "deviceName", "outputCheck", "refused",
        "sending", "lastSeen", "broadcast.lastGroup", "broadcast.shownGroup"
    ]
    private static let local: Set<String> = ["linked", "typed", "networkAsked"]

    init(storage: DeviceTestStorage, localDomain: String = "com.zosc.oscsync.devshared.local") {
        self.storage = storage
        super.init(suiteName: localDomain)!
    }

    override func object(forKey key: String) -> Any? {
        if Self.local.contains(key) { return super.object(forKey: key) }
        guard Self.shared.contains(key), let data = storage.read(key) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }

    override func set(_ value: Any?, forKey key: String) {
        if Self.local.contains(key) { return super.set(value, forKey: key) }
        guard Self.shared.contains(key) else { return }
        guard let value else { return storage.write(nil, for: key) }
        guard let encoded = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else { return }
        storage.write(encoded, for: key)
    }

    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    override func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    override func string(forKey key: String) -> String? { object(forKey: key) as? String }
    override func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    override func removeObject(forKey key: String) { set(nil, forKey: key) }
    override func dictionaryRepresentation() -> [String: Any] {
        var result = [String: Any]()
        for key in Self.shared.union(Self.local) { result[key] = object(forKey: key) }
        return result
    }
}
#endif
