// macOS developer utility only. Never export private bytes or put them in argv.
import CryptoKit
import Foundation
import Security

typealias CatalogKey = Curve25519.Signing.PrivateKey

struct SigningFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    init(_ status: OSStatus) {
        description = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain status \(status)"
    }
}

let item: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "rootshell.wasm-tools.development",
    kSecAttrAccount as String: NSUserName(),
    kSecAttrSynchronizable as String: false
]

func readKey() throws -> CatalogKey? {
    var query = item
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else { throw SigningFailure(status) }
    return try CatalogKey(rawRepresentation: bytes)
}

// Recognize only the unencrypted RFC 8410 Ed25519 PKCS#8 file produced
// by the original local test packager. Never create a new PEM file.
func legacyKey(_ url: URL) throws -> CatalogKey {
    let pem = try String(contentsOf: url, encoding: .utf8)
    let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
    let header = Data([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20])
    guard let der = Data(base64Encoded: body), der.count == header.count + 32, der.starts(with: header) else {
        throw SigningFailure("Unrecognized development key format")
    }
    return try CatalogKey(rawRepresentation: der.suffix(32))
}

func sign() throws {
    guard CommandLine.arguments.count == 3 else { throw SigningFailure("Expected catalog and public key paths") }
    let catalog = URL(fileURLWithPath: CommandLine.arguments[1])
    let publicURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let legacyURL = URL.applicationSupportDirectory.appending(path: "rootshell/wasm-tools/debug.pem")
    let legacy = FileManager.default.fileExists(atPath: legacyURL.path) ? try legacyKey(legacyURL) : nil
    if let legacy {
        guard try Data(contentsOf: publicURL) == legacy.publicKey.rawRepresentation else {
            throw SigningFailure("Development key differs from existing public key")
        }
    }
    if try readKey() == nil {
        guard legacy != nil || !FileManager.default.fileExists(atPath: publicURL.path) else {
            throw SigningFailure("The catalog signing key is missing from Keychain. Refusing to replace the shared public key.")
        }
        let key = legacy ?? CatalogKey()
        var record = item
        record[kSecAttrLabel as String] = "rootshell WASM developer catalog"
        record[kSecValueData as String] = key.rawRepresentation
        let status = SecItemAdd(record as CFDictionary, nil)
        guard status == errSecSuccess else { throw SigningFailure(status) }
    }
    guard let key = try readKey() else { throw SigningFailure("Could not read the new Keychain entry") }
    if FileManager.default.fileExists(atPath: publicURL.path),
       try Data(contentsOf: publicURL) != key.publicKey.rawRepresentation {
        throw SigningFailure("Catalog public key does not match Keychain")
    }
    let bytes = try Data(contentsOf: catalog)
    let signature = try key.signature(for: bytes)
    let verifier = legacy?.publicKey ?? key.publicKey
    guard verifier.isValidSignature(signature, for: bytes) else { throw SigningFailure("Keychain signature mismatch") }
    try signature.write(to: catalog.deletingPathExtension().appendingPathExtension("sig"), options: .atomic)
    if !FileManager.default.fileExists(atPath: publicURL.path) {
        try verifier.rawRepresentation.write(to: publicURL, options: .atomic)
    }
    if legacy != nil { try FileManager.default.removeItem(at: legacyURL) }
}

do { try sign() } catch {
    FileHandle.standardError.write(Data("Catalog signing failed: \(error)\n".utf8))
    exit(1)
}
