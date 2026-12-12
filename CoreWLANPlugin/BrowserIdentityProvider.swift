// The standalone Catalyst app already embeds this native macOS bundle.
// Catalyst SecItem queries only see the data protection keychain (TN3137).
// Explicitly target the user's Mac keychain search list from the native SDK.
#if STANDALONE
import Foundation
import Security

extension CoreWLANProvider: BrowserIdentityProvider {
    nonisolated func clientIdentities() -> [Any]? {
        var list: CFArray?
        guard SecKeychainCopySearchList(&list) == errSecSuccess, let list else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecMatchSearchList as String: list,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { return nil }
        return result as? [SecIdentity]
    }
}
#endif
