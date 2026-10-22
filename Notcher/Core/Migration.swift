//
//  Migration.swift
//  Notcher
//
//  One-time import from "Notched", the name this app briefly ran under
//  (bundle ID com.notched.app) before returning to Notcher.
//
//  Notcher's own domain, com.notcher.app, still holds settings from the much
//  older original app. The Notched values are the user's current ones, so they
//  are copied over the top. The source is left in place.
//

import Foundation
import Security

enum Migration {
    private static let completionKey = "notcher.migratedFromNotched"

    /// The interim app's bundle identifier: a UserDefaults suite and a
    /// Keychain service name.
    static let interimDomain = "com.notched.app"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: completionKey) else { return }

        guard let interim = UserDefaults(suiteName: interimDomain)?
            .persistentDomain(forName: interimDomain), !interim.isEmpty else {
            defaults.set(true, forKey: completionKey)
            return
        }

        var imported = 0
        for (key, value) in interim {
            // "notched.*" keys become "notcher.*"; unprefixed keys keep their names.
            let newKey = key.hasPrefix("notched.") ? "notcher." + key.dropFirst("notched.".count) : key
            defaults.set(value, forKey: newKey)
            imported += 1
        }

        moveSpendHistory()

        defaults.set(true, forKey: completionKey)
        Log.shared.log(.info, "Migration from Notched complete — \(imported) settings imported")
    }

    /// Spend history lived under Application Support/Notched.
    private static func moveSpendHistory() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("Notched/spend-history.json")
        let newDir = support.appendingPathComponent("Notcher", isDirectory: true)
        let new = newDir.appendingPathComponent("spend-history.json")
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return }
        try? fm.createDirectory(at: newDir, withIntermediateDirectories: true)
        try? fm.copyItem(at: old, to: new)
    }
}

// MARK: - Keychain

enum ClaudeCredentials {
    /// A fresh account name. The original Notcher left an item under
    /// "claude-session" in this same service whose access list belongs to that
    /// old binary, so it can be neither read nor replaced without a prompt.
    /// Using a new name sidesteps it entirely.
    static let account = "claude-session-v2"
}

/// Minimal generic-password wrapper.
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
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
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
