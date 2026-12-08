//
//  Keychain.swift
//  Notcher
//
//  Minimal generic-password storage, for the one secret Notcher keeps: the
//  claude.ai session key.
//

import Foundation
import Security

enum Keychain {
    static let service = "com.notcher.app"

    /// Store `data`, then read it back. Returns true only if the stored value is
    /// confirmed — callers must not discard any other copy unless this succeeds.
    @discardableResult
    static func save(account: String, data: Data, service: String = Keychain.service) -> Bool {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = match
            add[kSecValueData as String] = data
            // Stays on this Mac: never part of a keychain that syncs or migrates.
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            Log.shared.log(.error, "Keychain save failed for \(service)/\(account): OSStatus \(status)")
            return false
        }
        guard load(account: account, service: service) == data else {
            Log.shared.log(.error, "Keychain save for \(service)/\(account) did not read back")
            return false
        }
        return true
    }

    static func load(account: String, service: String = Keychain.service) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    @discardableResult
    static func delete(account: String, service: String = Keychain.service) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
