//
//  SecureEnclaveMLDSA87P384Key.swift
//  rootshell
//
//  ML-DSA-87 + ECDSA P-384 composite signing key with both halves held by
//  the Secure Enclave.
//

import Citadel
import Crypto
import Foundation
import LocalAuthentication
import NIOSSH
import Security

/// An `ssh-mldsa87-p384` key made of two enclave keys, one per half. Neither
/// private key can be read; the composite is only ever assembled from their
/// signatures. Both share one access control, so one authentication covers a
/// signature.
@available(iOS 26, macOS 26, macCatalyst 26, visionOS 26, *)
nonisolated struct SecureEnclaveMLDSA87P384Key: Sendable {
    nonisolated enum KeyError: Error {
        case invalidKeyReference
    }

    let publicKey: MLDSA87P384SSH.PublicKey
    /// Both opaque device-bound references; the only thing stored.
    let dataRepresentation: Data
    private let mldsaKey: SecureEnclave.MLDSA87.PrivateKey
    private let p384Key: SecureEnclaveP384Key

    /// Generates both halves in the enclave. Never prompts.
    init(accessControl: SecAccessControl) throws {
        try self.init(
            mldsaKey: SecureEnclave.MLDSA87.PrivateKey(accessControl: accessControl),
            p384Key: SecureEnclaveP384Key(accessControl: accessControl)
        )
    }

    /// Rebuilds the key from its stored references. `authenticationContext`
    /// carries an already-evaluated authentication so signing stays silent.
    init(dataRepresentation: Data, authenticationContext: LAContext? = nil) throws {
        var remaining = dataRepresentation[...]
        guard let mldsaReference = Self.readReference(&remaining),
              let p384Reference = Self.readReference(&remaining),
              remaining.isEmpty else {
            throw KeyError.invalidKeyReference
        }
        try self.init(
            mldsaKey: SecureEnclave.MLDSA87.PrivateKey(
                dataRepresentation: mldsaReference,
                authenticationContext: authenticationContext
            ),
            p384Key: SecureEnclaveP384Key(
                dataRepresentation: p384Reference,
                authenticationContext: authenticationContext
            )
        )
    }

    private init(mldsaKey: SecureEnclave.MLDSA87.PrivateKey, p384Key: SecureEnclaveP384Key) throws {
        self.mldsaKey = mldsaKey
        self.p384Key = p384Key
        self.publicKey = try MLDSA87P384SSH.PublicKey(
            mldsaPublicKey: mldsaKey.publicKey.rawRepresentation,
            p384PublicKey: p384Key.publicKey
        )
        self.dataRepresentation = Self.reference(mldsaKey.dataRepresentation)
            + Self.reference(p384Key.dataRepresentation)
    }

    var nioSSHPrivateKey: NIOSSHPrivateKey { NIOSSHPrivateKey(custom: signer) }

    /// The NIOSSH signer: each half signs inside the enclave.
    var signer: MLDSA87P384SSH.DelegatedPrivateKey {
        MLDSA87P384SSH.DelegatedPrivateKey(
            publicKey: publicKey,
            signMLDSA: { [mldsaKey] message, context in
                try mldsaKey.signature(for: message, context: context)
            },
            signECDSA: { [p384Key] message in
                try p384Key.signature(for: message)
            }
        )
    }

    // MARK: - Stored form: two length-prefixed references

    private static func reference(_ data: Data) -> Data {
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
    }

    private static func readReference(_ bytes: inout Data.SubSequence) -> Data? {
        guard bytes.count >= 4 else { return nil }
        let length = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        bytes = bytes.dropFirst(4)
        guard length > 0, length <= bytes.count else { return nil }
        defer { bytes = bytes.dropFirst(length) }
        return Data(bytes.prefix(length))
    }
}
