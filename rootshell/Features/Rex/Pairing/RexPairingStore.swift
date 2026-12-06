//
//  RexPairingStore.swift
//  rootshell
//
//  The servers this device is paired with. Each entry holds the server's
//  address and this device's key for it, so the whole list lives in one
//  keychain item that never leaves the device: a pairing belongs to the
//  device the server's owner allowed, not to the account.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import Security

nonisolated struct RexPairedServer: Codable, Sendable, Identifiable, Equatable {
    let id: UUID
    var name: String
    /// Where the server waits: its keys and relays. A secret.
    var address: String
    /// This device's identity to that server. A secret, one per server.
    var deviceKey: Data
    var pairedAt: Date
}

extension Notification.Name {
    static let rexPairedServersDidChange = Notification.Name("rexPairedServersDidChange")
}

nonisolated enum RexPairingStore {
    private static let service = "com.rootshell.rex.pairing"
    private static let account = "servers"
    private static let lock = NSLock()

    /// The saved servers, or none when the list cannot be read. Reading
    /// never changes it.
    static func servers() -> [RexPairedServer] {
        lock.withLock { (try? load()) ?? [] }
    }

    static func server(id: UUID) -> RexPairedServer? {
        servers().first { $0.id == id }
    }

    /// Adds a server, or replaces the entry with the same id.
    static func save(_ server: RexPairedServer) throws {
        try lock.withLock {
            var all = try load()
            all.removeAll { $0.id == server.id }
            all.append(server)
            try write(all)
        }
        announce()
    }

    /// Forgets a server here. The server still lists the device until its
    /// owner removes it there.
    static func remove(id: UUID) throws {
        try lock.withLock {
            var all = try load()
            all.removeAll { $0.id == id }
            try write(all)
        }
        announce()
    }

    private static func announce() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .rexPairedServersDidChange, object: nil)
        }
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: AppIdentifiers.keychainAccessGroup]
    }

    /// Only a missing item is an empty list. Any other failure is thrown,
    /// so a save or a removal can never write over device keys it could
    /// not read (a locked keychain, a list from a newer version).
    private static func load() throws -> [RexPairedServer] {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else {
            throw RexPairingError.failed(String(
                localized: "The saved pairings could not be read from the keychain (\(status)).",
                comment: "Rex pairing error"))
        }
        do {
            return try JSONDecoder().decode([RexPairedServer].self, from: data)
        } catch {
            throw RexPairingError.failed(String(
                localized: "The saved pairings are in a form this version cannot read, so they were left as they are.",
                comment: "Rex pairing error"))
        }
    }

    private static func write(_ servers: [RexPairedServer]) throws {
        if servers.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
            return
        }
        let data = try JSONEncoder().encode(servers)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        attributes[kSecAttrSynchronizable as String] = false
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ] as CFDictionary)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    private static func failure(_ status: OSStatus) -> RexPairingError {
        .failed(String(
            localized: "The pairing could not be saved to the keychain (\(status)).", comment: "Rex pairing error"))
    }
}
