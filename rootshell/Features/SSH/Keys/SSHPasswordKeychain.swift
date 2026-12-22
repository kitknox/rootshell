import Foundation
import Security
import LocalAuthentication

nonisolated enum SSHPasswordKeychain {
    static let service = "com.ghostty.ssh.password"

    /// Device-only and backup items share the local Keychain domain.
    /// The same account can also have an independent synchronized item.
    struct Item: Hashable, Sendable {
        let connectionKey: String
        let synchronized: Bool

        init(connectionKey: String, synchronized: Bool) {
            self.connectionKey = connectionKey
            self.synchronized = synchronized
        }

        static func inPreferenceOrder(for connectionKey: String) -> [Item] {
            [Item(connectionKey: connectionKey, synchronized: false),
             Item(connectionKey: connectionKey, synchronized: true)]
        }

        init?(attributes: [String: Any]) {
            guard let account = attributes[kSecAttrAccount as String] as? String else { return nil }
            connectionKey = account
            synchronized = attributes[kSecAttrSynchronizable as String] as? Bool ?? false
        }

        func query(service: String, accessGroup: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: connectionKey,
                kSecAttrAccessGroup as String: accessGroup,
                kSecAttrSynchronizable as String: synchronized
            ]
        }
    }

    /// VPN startup and the app's readiness probe must resolve the same
    /// password. A locked local item still takes priority over a synced one.
    static func backgroundPassword(
        connectionKey: String,
        accessGroup: String,
        read: ([String: Any]) -> (OSStatus, Data?) = readData
    ) -> String? {
        let context = LAContext()
        context.interactionNotAllowed = true
        for item in Item.inPreferenceOrder(for: connectionKey) {
            var query = item.query(service: service, accessGroup: accessGroup)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            query[kSecUseAuthenticationContext as String] = context
            let (status, data) = read(query)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess, let data, !data.isEmpty else { return nil }
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    private static func readData(_ query: [String: Any]) -> (OSStatus, Data?) {
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    static let metadataService = "com.ghostty.ssh.password.metadata"

    /// SecItemCopyMatching prohibits returning password data for all matches.
    /// List attributes first, then read data for one account and domain at a time.
    static func metadataQuery(accessGroup: String, item: Item? = nil) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query: [String: Any]
        if let item {
            query = item.query(service: metadataService, accessGroup: accessGroup)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
        } else {
            query = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: metadataService,
                kSecAttrAccessGroup as String: accessGroup,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ]
        }
        query[kSecUseAuthenticationContext as String] = context
        return query
    }

    /// Probe one exact domain without reading the password. Face ID can
    /// reactivate the app and trigger another foreground refresh (#892).
    static func existsWithoutInteraction(
        _ item: Item,
        accessGroup: String,
        lookup: ([String: Any]) -> OSStatus = { SecItemCopyMatching($0 as CFDictionary, nil) }
    ) throws -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = item.query(service: service, accessGroup: accessGroup)
        query[kSecUseAuthenticationContext as String] = context
        let status = lookup(query)
        // A protected local password must still take priority over a synced copy.
        switch status {
        case errSecSuccess, errSecInteractionNotAllowed: return true
        case errSecItemNotFound: return false
        default: throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
