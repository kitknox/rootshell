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
import Security

nonisolated struct RemoteAskpassSavedPassword: Hashable, Identifiable, Sendable {
    /// `user@host:port`, as shown in Settings.
    let connection: String
    let prompt: String

    var id: String { account }
    /// Neither part can hold a newline: prompts are sanitized on arrival.
    var account: String { "\(connection)\n\(prompt)" }

    private static let service = "com.ghostty.ssh.askpass"
    /// Names the entries without protection, so that listing them never asks for Face ID.
    private static let indexService = "com.ghostty.ssh.askpass.index"

    init(host: String, port: Int, user: String, prompt: String) {
        connection = "\(user)@\(host.lowercased()):\(port)"
        self.prompt = prompt
    }

    init?(attributes: [String: Any]) {
        guard let account = attributes[kSecAttrAccount as String] as? String else { return nil }
        let parts = account.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        connection = String(parts[0])
        prompt = String(parts[1])
    }

    /// Without a device passcode there is nothing to protect the password with.
    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    // MARK: - Keychain

    static func all(accessGroup: String) -> [RemoteAskpassSavedPassword] {
        var query = baseQuery(service: indexService, accessGroup: accessGroup)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let rows = result as? [[String: Any]] else { return [] }
        return rows.compactMap(Self.init(attributes:)).sorted { $0.account < $1.account }
    }

    func exists(accessGroup: String) -> Bool {
        SecItemCopyMatching(indexQuery(accessGroup: accessGroup) as CFDictionary, nil) == errSecSuccess
    }

    func save(_ password: String, accessGroup: String) throws {
        let attributes = try passwordAttributes(password, accessGroup: accessGroup)
        try delete(accessGroup: accessGroup)
        try Self.check(SecItemAdd(attributes as CFDictionary, nil))
        do {
            try Self.check(SecItemAdd(indexAttributes(accessGroup: accessGroup) as CFDictionary, nil))
        } catch {
            // Never leave a password that Settings cannot show.
            SecItemDelete(passwordQuery(accessGroup: accessGroup) as CFDictionary)
            throw error
        }
    }

    /// `context` should already be authenticated. Otherwise the Keychain asks
    /// for Face ID and blocks, so call this off the main actor.
    func load(accessGroup: String, context: LAContext) throws -> String {
        var query = passwordQuery(accessGroup: accessGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        try Self.check(SecItemCopyMatching(query as CFDictionary, &result))
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw Self.error(errSecDecode)
        }
        return password
    }

    func delete(accessGroup: String) throws {
        // The password goes first: if that fails, the entry stays listed.
        for query in [passwordQuery(accessGroup: accessGroup), indexQuery(accessGroup: accessGroup)] {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try Self.check(status) }
        }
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

    private static func baseQuery(service: String, accessGroup: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessGroup as String: accessGroup,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw error(status) }
    }

    private static func error(_ status: OSStatus) -> any Error {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: message])
    }
}
