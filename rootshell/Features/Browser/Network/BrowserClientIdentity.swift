//
//  BrowserClientIdentity.swift
//  rootshell
//

import CryptoKit
import Foundation
import Security

nonisolated struct BrowserCertificateRequest {
    let endpoint: String
    let authorities: [Data]

    init?(_ space: URLProtectionSpace, failures: Int) {
        guard failures == 0, !space.isProxy(),
              space.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              space.protocol?.lowercased() == "https",
              (1...65535).contains(space.port), !space.host.isEmpty,
              space.host.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let host = space.host
        let display = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        endpoint = "\(display):\(space.port)"
        authorities = space.distinguishedNames ?? []
    }
}

nonisolated enum BrowserCertificateError: LocalizedError {
    case file, archive, unsuitable, duplicate, keychain, system

    var errorDescription: String? {
        switch self {
        case .file: String(localized: "Choose a readable .p12 or .pfx file up to 4 MB.")
        case .archive: String(localized: "Check the password and make sure the file contains one certificate with its private key.")
        case .unsuitable: String(localized: "Choose a valid, unexpired certificate for TLS client authentication.")
        case .duplicate: String(localized: "This client certificate is already imported.")
        case .keychain: String(localized: "Couldn’t access the client certificate in Keychain. Unlock your device and try again.")
        case .system: String(localized: "Couldn’t read identities from the Mac keychain.")
        }
    }
}

/// Public certificate material only. The private key stays in Keychain until
/// WebKit needs a reference to the identity the user explicitly selected.
nonisolated struct BrowserClientIdentity: Identifiable, Sendable {
    let id: String
    let subject: String
    let issuer: String?
    let validFrom: Date
    let expires: Date
    private let path: [SecCertificate]
    /// The leaf and intermediates only. A supplied root is retained as public
    /// metadata for the issuer label, never sent or installed as trusted.
    let chain: ArraySlice<SecCertificate>

    var isCurrent: Bool { validFrom <= .now && .now < expires }

    init(leaf: SecCertificate, chain: [SecCertificate]) throws {
        guard let start = SecCertificateCopyNotValidBeforeDate(leaf) as Date?,
              let end = SecCertificateCopyNotValidAfterDate(leaf) as Date? else {
            throw BrowserCertificateError.unsuitable
        }
        validFrom = start
        expires = end
        id = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined()
        subject = SecCertificateCopySubjectSummary(leaf) as String? ?? String(id.prefix(16))

        // Follow issuer names, independent of PKCS#12 bag order. Bound the
        // walk and stop at a self-issued root, missing parent or cycle.
        var path = [leaf]
        var hasRoot = false
        while let tip = path.last, let name = SecCertificateCopyNormalizedIssuerSequence(tip) {
            if SecCertificateCopyNormalizedSubjectSequence(tip) == name {
                hasRoot = path.count > 1
                break
            }
            guard path.count < 16, let parent = chain.first(where: {
                SecCertificateCopyNormalizedSubjectSequence($0) == name && !path.contains($0)
            }) else { break }
            path.append(parent)
        }
        self.path = path
        self.chain = path.dropLast(hasRoot ? 1 : 0)
        issuer = path.dropFirst().first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
    }

    func encodedPath() throws -> Data {
        try PropertyListEncoder().encode(path.map { SecCertificateCopyData($0) as Data })
    }

    /// A damaged or concurrently removed item must not hide other identities.
    /// If nothing could be read, surface an error instead of showing an empty store.
    static func restore(accounts: [String], read: (String) -> Data?) throws -> [BrowserClientIdentity] {
        let items = accounts.compactMap { id -> BrowserClientIdentity? in
            guard let data = read(id),
                  let ders = try? PropertyListDecoder().decode([Data].self, from: data) else { return nil }
            let chain = ders.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            guard let leaf = chain.first, chain.count == ders.count,
                  let item = try? BrowserClientIdentity(leaf: leaf, chain: chain), item.id == id else { return nil }
            return item
        }
        if items.isEmpty && !accounts.isEmpty { throw BrowserCertificateError.keychain }
        return items.sorted { $0.subject.localizedStandardCompare($1.subject) == .orderedAscending }
    }

    func credential(key: SecKey) throws -> URLCredential {
        guard isCurrent, let identity = SecIdentityCreate(nil, path[0], key) else {
            throw BrowserCertificateError.keychain
        }
        return credential(identity: identity)
    }

    func credential(identity: SecIdentity) -> URLCredential {
        URLCredential(identity: identity, certificates: chain.count > 1 ? Array(chain.dropFirst()) : nil,
                      persistence: .forSession)
    }

    static func decode(_ data: Data, password: String) throws -> (BrowserClientIdentity, SecKey) {
        var result: CFArray?
        let options: [String: Any] = [
            kSecImportToMemoryOnly as String: true,
            kSecImportExportPassphrase as String: password
        ]
        guard SecPKCS12Import(data as CFData, options as CFDictionary, &result) == errSecSuccess,
              let records = result as? [[String: Any]], records.count == 1,
              let record = records.first,
              let ref = record[kSecImportItemIdentity as String],
              CFGetTypeID(ref as CFTypeRef) == SecIdentityGetTypeID() else {
            throw BrowserCertificateError.archive
        }
        let identity = ref as! SecIdentity
        var leaf: SecCertificate?
        var key: SecKey?
        guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf,
              SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
              SecIdentityCreate(nil, leaf, key) != nil else { throw BrowserCertificateError.archive }
        let chain = record[kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        return (try BrowserClientIdentity(leaf: leaf, chain: chain), key)
    }
}
