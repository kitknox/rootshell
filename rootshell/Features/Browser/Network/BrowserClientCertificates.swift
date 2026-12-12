//
//  BrowserClientCertificates.swift
//  rootshell
//

import CCryptoBoringSSL
import Foundation
import Security

/// Serialize imports/removals and keep file, crypto and Keychain work off the UI thread.
actor BrowserClientCertificates {
    static let shared = BrowserClientCertificates()
    private let service = "com.rootshell.browser.client-certificate"

    // Keep both records local. A dedicated key tag lets us delete only keys
    // created here, even when another feature uses the same certificate.
    private func query(_ id: String? = nil, privateKey: Bool = false) -> [String: Any] {
        var query: [String: Any] = [
            kSecAttrAccessGroup as String: AppIdentifiers.keychainAccessGroup,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: false
        ]
        if privateKey, let id {
            query[kSecClass as String] = kSecClassKey
            query[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate
            query[kSecAttrApplicationTag as String] = Data("\(service).\(id)".utf8)
        } else {
            query[kSecClass as String] = kSecClassGenericPassword
            query[kSecAttrService as String] = service
            query[kSecAttrAccount as String] = id
        }
        return query
    }

    func importFile(_ url: URL, password: String) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let limit = 4 * 1024 * 1024
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let file = try? FileHandle(forReadingFrom: url) else { throw BrowserCertificateError.file }
        defer { try? file.close() }
        guard var data = try? file.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit else {
            throw BrowserCertificateError.file
        }
        defer { data.resetBytes(in: 0..<data.count) }
        let (item, key) = try BrowserClientIdentity.decode(data, password: password)
        guard item.isCurrent, item.supportsClientAuth else { throw BrowserCertificateError.unsuitable }

        // Write the public chain first, so an interrupted import never leaves
        // an unlisted private key. Never overwrite or delete a duplicate key.
        var chain = query(item.id)
        chain[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        chain[kSecValueData as String] = try item.encodedPath()
        let status = SecItemAdd(chain as CFDictionary, nil)
        if status == errSecDuplicateItem { throw BrowserCertificateError.duplicate }
        guard status == errSecSuccess else { throw BrowserCertificateError.keychain }
        var attributes = query(item.id, privateKey: true)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueRef as String] = key
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            SecItemDelete(query(item.id) as CFDictionary)
            throw BrowserCertificateError.keychain
        }
    }

    func remove(_ item: BrowserClientIdentity) throws {
        for record in [query(item.id, privateKey: true), query(item.id)] {
            let status = SecItemDelete(record as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw BrowserCertificateError.keychain }
        }
    }

    func imported() throws -> [BrowserClientIdentity] {
        var list = query()
        list[kSecReturnAttributes as String] = true
        list[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(list as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let records = result as? [[String: Any]] else { throw BrowserCertificateError.keychain }
        // SecItemCopyMatching disallows kSecReturnData with kSecMatchLimitAll
        // for generic passwords. Read each public path by its exact account.
        let accounts = records.compactMap { $0[kSecAttrAccount as String] as? String }
        return try BrowserClientIdentity.restore(accounts: accounts) { id in
            var request = query(id)
            request[kSecReturnData as String] = true
            var data: CFTypeRef?
            guard SecItemCopyMatching(request as CFDictionary, &data) == errSecSuccess else { return nil }
            return data as? Data
        }
    }

    func credential(for item: BrowserClientIdentity, request: BrowserCertificateRequest) throws -> URLCredential {
        guard item.matches(request) else { throw BrowserCertificateError.unsuitable }
        var lookup = query(item.id, privateKey: true)
        lookup[kSecReturnRef as String] = true
        var ref: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &ref) == errSecSuccess,
              let ref, CFGetTypeID(ref) == SecKeyGetTypeID() else { throw BrowserCertificateError.keychain }
        return try item.credential(key: ref as! SecKey)
    }

    #if targetEnvironment(macCatalyst) && STANDALONE
    /// Only enumerate the Mac keychain on explicit request, never on page load.
    func systemIdentities(for request: BrowserCertificateRequest) throws -> [BrowserMacIdentity] {
        guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("CoreWLANPlugin.bundle"),
              let bundle = Bundle(url: url), bundle.load(),
              let principal = bundle.principalClass as? NSObject.Type,
              let provider = principal.init() as? BrowserIdentityProvider,
              let identities = provider.clientIdentities() as? [SecIdentity] else { throw BrowserCertificateError.system }
        var seen = Set<String>()
        return identities.compactMap { identity in
            var leaf: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf else { return nil }
            // Build an offline path for issuer matching and intermediates.
            // The server decides whether it trusts this client.
            var trust: SecTrust?
            guard SecTrustCreateWithCertificates(leaf, SecPolicyCreateSSL(false, nil), &trust) == errSecSuccess,
                  let trust, SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess else { return nil }
            _ = SecTrustEvaluateWithError(trust, nil)
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
            guard let item = try? BrowserClientIdentity(leaf: leaf, chain: chain),
                  item.matches(request), seen.insert(item.id).inserted else { return nil }
            return BrowserMacIdentity(item: item, identity: identity)
        }
    }
    #endif
}

#if targetEnvironment(macCatalyst) && STANDALONE
nonisolated struct BrowserMacIdentity: @unchecked Sendable {
    let item: BrowserClientIdentity
    let identity: SecIdentity
}
#endif

extension BrowserClientIdentity {
    nonisolated var supportsClientAuth: Bool {
        withX509(chain[0]) { cert in
            CCryptoBoringSSL_X509_check_ca(cert) == 0 &&
            CCryptoBoringSSL_X509_check_purpose(cert, X509_PURPOSE_SSL_CLIENT, 0) == 1 &&
            CCryptoBoringSSL_X509_get_key_usage(cert) & UInt32(X509v3_KU_DIGITAL_SIGNATURE) != 0
        }
    }

    nonisolated func matches(_ request: BrowserCertificateRequest) -> Bool {
        guard isCurrent, supportsClientAuth else { return false }
        // CertificateRequest carries DER names, not display strings. The
        // server can name the issuer of any certificate along the path.
        return request.authorities.isEmpty || chain.contains { cert in
            withX509(cert) { x509 in
                var bytes: UnsafeMutablePointer<UInt8>?
                let count = CCryptoBoringSSL_i2d_X509_NAME(CCryptoBoringSSL_X509_get_issuer_name(x509), &bytes)
                guard count > 0, let bytes else { return false }
                defer { CCryptoBoringSSL_OPENSSL_free(bytes) }
                return request.authorities.contains(Data(bytes: bytes, count: Int(count)))
            }
        }
    }

    private nonisolated func withX509(_ cert: SecCertificate, check: (OpaquePointer) -> Bool) -> Bool {
        (SecCertificateCopyData(cert) as Data).withUnsafeBytes { raw in
            var bytes = raw.bindMemory(to: UInt8.self).baseAddress
            guard let x509 = CCryptoBoringSSL_d2i_X509(nil, &bytes, raw.count) else { return false }
            defer { CCryptoBoringSSL_X509_free(x509) }
            return check(x509)
        }
    }
}
