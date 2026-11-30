import CryptoKit
import Foundation
import Security

/// One nonsynchronizing key in the app's default access group for each local rehearsal.
struct PilotDeviceKey {
    private let account: String
    private let service = "org.pulseproject.demo.private-pilot.v1"

    init(account: String) { self.account = account }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read() throws -> SymmetricKey? {
        var request = query
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.unavailable }
        guard let attributes = result as? [String: Any],
            let data = attributes[kSecValueData as String] as? Data, data.count == 32,
            let protection = attributes[kSecAttrAccessible as String] as? String,
            protection == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        else {
            throw WorkoutError(
                "pilot-key-policy", "Pulse could not verify the device-only pilot key.")
        }
        return SymmetricKey(data: data)
    }

    func create() throws -> SymmetricKey {
        let key = SymmetricKey(size: .bits256)
        var request = query
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        request[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem,
            let stored = try read()
        else { throw Self.unavailable }
        return stored
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.unavailable
        }
    }

    private static var unavailable: WorkoutError {
        WorkoutError(
            "pilot-key-unavailable",
            "Pulse could not access the private pilot key. Unlock this device and try again.")
    }
}
