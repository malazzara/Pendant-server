import Foundation
import Security

/// Server URL + token. Stored only in the Keychain, never in UserDefaults or logs.
struct Pairing: Codable, Sendable, Equatable {
    let url: URL
    let token: String
}

/// The pairing lives in a Keychain group the app and its widgets share, so a widget can ask
/// the server for the pendant's battery and timers itself.
enum Keychain {
    private static let service = "com.lazzara.pendant"
    private static let account = "pairing"
    /// Team ID + the group named in both targets' `keychain-access-groups` entitlement.
    static let sharedGroup = "55JAWAKBS3.com.lazzara.pendant.shared"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> Pairing? {
        if let data = read(group: sharedGroup) { return decode(data) }
        // Saved by an older build, before the group existed: the app can still read it.
        // Move it into the shared group so the widgets can too.
        guard let data = read(group: nil), let pairing = decode(data) else { return nil }
        save(pairing)
        return pairing
    }

    @discardableResult
    static func save(_ pairing: Pairing) -> Bool {
        guard let data = try? JSONEncoder().encode(pairing) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var add = baseQuery
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var shared = add
        shared[kSecAttrAccessGroup as String] = sharedGroup
        if SecItemAdd(shared as CFDictionary, nil) == errSecSuccess { return true }
        // No shared-group entitlement (e.g. an unsigned simulator build): keep it app-only.
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static func read(group: String?) -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let group { query[kSecAttrAccessGroup as String] = group }
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    private static func decode(_ data: Data) -> Pairing? {
        try? JSONDecoder().decode(Pairing.self, from: data)
    }
}
