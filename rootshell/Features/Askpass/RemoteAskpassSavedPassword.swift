//
//  RemoteAskpassSavedPassword.swift
//  rootshell
//
//  A password the user chose to keep for one credential prompt on one
//  connection. It lives in this device's Keychain only, and the Secure
//  Enclave releases it after Face ID, Touch ID, or the device passcode.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import LocalAuthentication
import Observation
import Security

nonisolated struct RemoteAskpassSavedPassword: Hashable, Identifiable, Sendable {
    /// Only endpoint identity travels with the request, never a hop's credentials.
    struct Hop: Hashable, Sendable {
        let host: String
        let port: Int
        let user: String

        /// Keep separators unambiguous even for usernames containing @ or spaces.
        fileprivate var key: String {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:"))
            let name = user.addingPercentEncoding(withAllowedCharacters: allowed) ?? user
            let address = host.lowercased().addingPercentEncoding(withAllowedCharacters: allowed) ?? host.lowercased()
            return "\(name)@\(address):\(port)"
        }
    }

    private let route: String
    var connection: String { route.removingPercentEncoding ?? route }
    let prompt: String

    var id: String { account }
    var account: String { "\(route)\n\(prompt)" }

    private static let service = "com.ghostty.ssh.askpass"
    /// Names the entries without protection, so that listing them never asks for Face ID.
    fileprivate static let indexService = "com.ghostty.ssh.askpass.index"

    init(host: String, port: Int, user: String, prompt: String, jumpChain: [Hop] = []) {
        let target = Hop(host: host, port: port, user: user).key
        let hops = jumpChain.map(\.key).joined(separator: " → ")
        route = hops.isEmpty ? target : "\(target) via \(hops)"
        self.prompt = prompt
    }

    init?(attributes: [String: Any]) {
        guard let account = attributes[kSecAttrAccount as String] as? String else { return nil }
        let parts = account.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        route = String(parts[0])
        prompt = String(parts[1])
    }

    // MARK: - Queries

    func passwordQuery(accessGroup: String) -> [String: Any] {
        query(service: Self.service, accessGroup: accessGroup)
    }

    func indexQuery(accessGroup: String) -> [String: Any] {
        query(service: Self.indexService, accessGroup: accessGroup)
    }

    func passwordAttributes(_ password: String, accessGroup: String) throws -> [String: Any] {
        var failure: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, &failure
        ) else {
            throw failure?.takeRetainedValue() ?? Self.error(errSecParam)
        }
        var attributes = passwordQuery(accessGroup: accessGroup)
        attributes[kSecAttrAccessControl as String] = access
        attributes[kSecValueData as String] = Data(password.utf8)
        return attributes
    }

    func indexAttributes(accessGroup: String) -> [String: Any] {
        var attributes = indexQuery(accessGroup: accessGroup)
        // Same class as the password: iOS erases both if the passcode is turned off.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        return attributes
    }

    private func query(service: String, accessGroup: String) -> [String: Any] {
        var query = Self.baseQuery(service: service, accessGroup: accessGroup)
        query[kSecAttrAccount as String] = account
        return query
    }

    fileprivate static func baseQuery(service: String, accessGroup: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    fileprivate static func error(_ status: OSStatus) -> any Error {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Serialize the two-item writes across windows and keep blocking Security calls
/// off the main actor. No suspension points between a write and its rollback.
actor RemoteAskpassPasswordStore {
    typealias Entry = RemoteAskpassSavedPassword

    nonisolated struct Keychain: Sendable {
        var read: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }
        var add: @Sendable (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }
        var delete: @Sendable (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    }

    private let accessGroup: String
    private let keychain: Keychain

    init(accessGroup: String, keychain: Keychain = Keychain()) {
        self.accessGroup = accessGroup
        self.keychain = keychain
    }

    func isAvailable() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func all() throws -> [Entry] {
        var query = Entry.baseQuery(service: Entry.indexService, accessGroup: accessGroup)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = keychain.read(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let rows = result as? [[String: Any]] else { throw Entry.error(errSecDecode) }
        return try rows.map { row in
            guard let entry = Entry(attributes: row) else { throw Entry.error(errSecDecode) }
            return entry
        }.sorted { $0.account < $1.account }
    }

    func exists(_ entry: Entry) throws -> Bool {
        let status = keychain.read(entry.indexQuery(accessGroup: accessGroup) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    func create(_ password: String, for entry: Entry) throws {
        try Task.checkCancellation()
        let attributes = try entry.passwordAttributes(password, accessGroup: accessGroup)
        // Reserve the index first. Even an interrupted save leaves a visible,
        // removable entry. A concurrent first save must not replace it.
        try check(keychain.add(entry.indexAttributes(accessGroup: accessGroup) as CFDictionary))
        let status = keychain.add(attributes as CFDictionary)
        if status != errSecSuccess {
            // A duplicate means we just restored the index of an orphaned
            // password. Leave it listed and never overwrite its value.
            if status != errSecDuplicateItem {
                try remove(entry.indexQuery(accessGroup: accessGroup) as CFDictionary)
            }
            throw Entry.error(status)
        }
    }

    func replace(_ password: String, for entry: Entry, context: LAContext) throws {
        try Task.checkCancellation()
        let query = authenticatedQuery(entry, context: context)
        let changes = [kSecValueData as String: Data(password.utf8)]
        try check(keychain.update(query as CFDictionary, changes as CFDictionary))
    }

    /// The sheet owns the only interactive prompt. Never wait for a second
    /// system prompt while holding the store actor.
    private func authenticatedQuery(_ entry: Entry, context: LAContext) -> [String: Any] {
        context.interactionNotAllowed = true
        var query = entry.passwordQuery(accessGroup: accessGroup)
        query[kSecUseAuthenticationContext as String] = context
        return query
    }

    func load(_ entry: Entry, context: LAContext) throws -> String {
        try Task.checkCancellation()
        var query = authenticatedQuery(entry, context: context)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        try check(keychain.read(query as CFDictionary, &result))
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw Entry.error(errSecDecode)
        }
        return password
    }

    func delete(_ entry: Entry) throws {
        // Keep the index visible if the password cannot be removed.
        try remove(entry.passwordQuery(accessGroup: accessGroup) as CFDictionary)
        try remove(entry.indexQuery(accessGroup: accessGroup) as CFDictionary)
    }

    private func remove(_ query: CFDictionary) throws {
        let status = keychain.delete(query)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Entry.error(status) }
    }
}

/// Shared by the Connections summary and Saved Passwords. Only metadata is
/// cached. A failed scan leaves the last successful snapshot visible.
@MainActor
@Observable
final class RemoteAskpassPasswordList {
    let store: RemoteAskpassPasswordStore
    private(set) var entries: [RemoteAskpassSavedPassword]?
    private(set) var readError: String?
    @ObservationIgnored private var revision = 0

    init(store: RemoteAskpassPasswordStore) {
        self.store = store
    }

    func totalCount(sshCount: Int) -> Int? {
        entries.map { sshCount + $0.count }
    }

    func refresh() async {
        revision += 1
        let scan = revision
        do {
            let loaded = try await store.all()
            guard scan == revision else { return }
            entries = loaded
            readError = nil
        } catch {
            guard scan == revision else { return }
            readError = error.localizedDescription
        }
    }

    func create(_ password: String, for entry: RemoteAskpassSavedPassword) async throws {
        do {
            try await store.create(password, for: entry)
        } catch {
            // Creation may have repaired a missing index or left one after a
            // failed rollback. Refresh any open Settings list.
            if revision > 0 { await refresh() }
            throw error
        }
        await updateSnapshot { entries in
            guard !entries.contains(entry) else { return }
            entries.append(entry)
            entries.sort { $0.account < $1.account }
        }
    }

    func delete(_ entry: RemoteAskpassSavedPassword) async throws {
        try await store.delete(entry)
        await updateSnapshot { entries in entries.removeAll { $0 == entry } }
    }

    /// Skip enumeration when Settings hasn't opened. Restart an initial scan
    /// if a write may have overtaken it, otherwise update the cached rows.
    private func updateSnapshot(_ apply: (inout [RemoteAskpassSavedPassword]) -> Void) async {
        guard var snapshot = entries else {
            if revision > 0 { await refresh() }
            return
        }
        revision += 1
        apply(&snapshot)
        entries = snapshot
    }
}
