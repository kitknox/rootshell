//
//  SecureEnclaveP384Key.swift
//  rootshell
//
//  ECDSA P-384 signing key held by the Secure Enclave, and its NIOSSH wrapper.
//

import Crypto
import Foundation
import LocalAuthentication
import NIOCore
import NIOSSH
import Security

/// P-384 signing key generated in, and bound to, the Secure Enclave.
/// CryptoKit has no enclave type for this curve, so it goes through SecKey;
/// the shape mirrors `SecureEnclave.P256.Signing.PrivateKey`.
nonisolated struct SecureEnclaveP384Key: @unchecked Sendable {
    nonisolated enum KeyError: Error {
        case missingKeyReference
        case missingPublicKey
    }

    let publicKey: P384.Signing.PublicKey
    /// Opaque device-bound reference to the enclave key; the only thing stored.
    let dataRepresentation: Data
    private let key: SecKey

    /// Key attribute holding the enclave's reference to the key.
    private static var tokenObjectID: CFString { "toid" as CFString }

    /// Generates a new key in the enclave. Never prompts.
    init(accessControl: SecAccessControl) throws {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 384,
            kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs: [
                kSecAttrIsPermanent: false,
                kSecAttrAccessControl: accessControl,
            ] as [CFString: Any],
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw Self.failure(error, fallback: .missingKeyReference)
        }
        guard let reference = (SecKeyCopyAttributes(key) as? [CFString: Any])?[Self.tokenObjectID] as? Data else {
            throw KeyError.missingKeyReference
        }
        self.key = key
        self.dataRepresentation = reference
        self.publicKey = try Self.publicKey(of: key)
    }

    /// Rebuilds a key from its stored reference. `authenticationContext`
    /// carries an already-evaluated authentication so signing stays silent.
    init(dataRepresentation: Data, authenticationContext: LAContext? = nil) throws {
        var attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrTokenID: kSecAttrTokenIDSecureEnclave,
            Self.tokenObjectID: dataRepresentation,
        ]
        if let authenticationContext {
            attributes[kSecUseAuthenticationContext] = authenticationContext
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(Data() as CFData, attributes as CFDictionary, &error) else {
            throw Self.failure(error, fallback: .missingKeyReference)
        }
        self.key = key
        self.dataRepresentation = dataRepresentation
        // Also rejects a reference to a key on another curve.
        self.publicKey = try Self.publicKey(of: key)
    }

    /// ECDSA over SHA-384, computed inside the enclave.
    func signature<D: DataProtocol>(for data: D) throws -> P384.Signing.ECDSASignature {
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCreateSignature(
            key, .ecdsaSignatureMessageX962SHA384, Data(data) as CFData, &error
        ) else {
            throw Self.failure(error, fallback: .missingKeyReference)
        }
        return try P384.Signing.ECDSASignature(derRepresentation: der as Data)
    }

    private static func publicKey(of key: SecKey) throws -> P384.Signing.PublicKey {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let x963 = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
            throw KeyError.missingPublicKey
        }
        return try P384.Signing.PublicKey(x963Representation: x963)
    }

    private static func failure(_ error: Unmanaged<CFError>?, fallback: KeyError) -> Error {
        error.map { $0.takeRetainedValue() as Error } ?? fallback
    }
}

// MARK: - NIOSSH

/// NIOSSH signer for an enclave P-384 key. On the wire it is an ordinary
/// `ecdsa-sha2-nistp384` key.
nonisolated struct SecureEnclaveP384PrivateKey: NIOSSHPrivateKeyProtocol {
    static let keyPrefix = "ecdsa-sha2-nistp384"

    let key: SecureEnclaveP384Key

    var publicKey: NIOSSHPublicKeyProtocol {
        SecureEnclaveP384PublicKey(key: key.publicKey)
    }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        SecureEnclaveP384Signature(signature: try key.signature(for: data))
    }
}

nonisolated struct SecureEnclaveP384PublicKey: NIOSSHPublicKeyProtocol {
    static let publicKeyPrefix = "ecdsa-sha2-nistp384"

    let key: P384.Signing.PublicKey

    var rawRepresentation: Data { key.x963Representation }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let signature = signature as? SecureEnclaveP384Signature else { return false }
        return key.isValidSignature(signature.signature, for: data)
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        let start = buffer.writerIndex
        buffer.writeSSHString("nistp384")
        buffer.writeSSHBuffer(ByteBuffer(bytes: key.x963Representation))
        return buffer.writerIndex - start
    }

    static func read(from buffer: inout ByteBuffer) throws -> SecureEnclaveP384PublicKey {
        // Only ever sent; NIOSSH's own P-384 type parses keys off the wire.
        throw SecureEnclaveP384Key.KeyError.missingPublicKey
    }
}

nonisolated struct SecureEnclaveP384Signature: NIOSSHSignatureProtocol {
    static let signaturePrefix = "ecdsa-sha2-nistp384"

    let signature: P384.Signing.ECDSASignature

    var rawRepresentation: Data { signature.rawRepresentation }

    func write(to buffer: inout ByteBuffer) -> Int {
        // r and s are the two 48-byte halves, each sent as an mpint.
        let raw = signature.rawRepresentation
        var body = ByteBuffer()
        body.writeSSHMPInt(raw.prefix(48))
        body.writeSSHMPInt(raw.suffix(48))
        let start = buffer.writerIndex
        buffer.writeSSHBuffer(body)
        return buffer.writerIndex - start
    }

    static func read(from buffer: inout ByteBuffer) throws -> SecureEnclaveP384Signature {
        throw SecureEnclaveP384Key.KeyError.missingKeyReference
    }
}
