//
//  SecureEnclaveBiometricKey.swift
//  rootshell
//
//  Signer for Secure Enclave keys that accept biometrics only, and the
//  stored reference and P-256 wire types it needs.
//

import Crypto
import CryptoTokenKit
import Foundation
import LocalAuthentication
import NIOCore
import NIOSSH
import os

/// Why a biometrics-only key did not sign. Each one stops the connection
/// instead of retrying or moving on to another key.
nonisolated enum SecureEnclaveBiometricFailure: LocalizedError, Equatable {
    /// The check was already spent. Loading the key again makes a new one.
    case checkRequired
    case cancelled
    case unavailable
    case rejected

    init(_ error: Error) {
        // SecKey failures are CFErrors, which never cast to LAError.
        let error = error as NSError
        switch error.domain {
        case LAErrorDomain:
            switch LAError.Code(rawValue: error.code) {
            case .userCancel, .appCancel, .systemCancel, .userFallback, .invalidContext:
                self = .cancelled
            case .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                self = .unavailable
            default:
                self = .rejected
            }
        case NSOSStatusErrorDomain where error.code == Int(errSecUserCanceled),
             TKErrorDomain where error.code == TKError.Code.canceledByUser.rawValue:
            self = .cancelled
        default:
            // Includes errSecAuthFailed: the check passed, but not for this key.
            self = .rejected
        }
    }

    var errorDescription: String? {
        switch self {
        case .checkRequired:
            return String(localized: "This key needs a new biometric check for every signature.")
        case .cancelled:
            return String(localized: "Authentication was cancelled.")
        case .unavailable:
            return String(localized: "This key accepts only Face ID, Touch ID, or Optic ID, which is unavailable or locked. Unlock the device with its passcode to restore it, then try again.")
        case .rejected:
            return String(localized: "The Secure Enclave refused to sign. Try again. If this keeps happening, the enrolled biometrics may have changed since this key was created, and the key must be replaced.")
        }
    }
}

/// A completed biometric check, good for one signature. Shared with the SSH
/// client so a check the server never made it spend is not asked for again.
nonisolated final class SecureEnclaveBiometricCheck: Sendable {
    private let context: OSAllocatedUnfairLock<LAContext?>

    /// `nil` when nothing was checked, e.g. a key loaded for its public half.
    init(_ context: LAContext?) {
        self.context = OSAllocatedUnfairLock(uncheckedState: context)
    }

    var isUnspent: Bool { context.withLockUnchecked { $0 != nil } }

    func spend() -> LAContext? {
        context.withLockUnchecked { context in
            defer { context = nil }
            return context
        }
    }
}

/// A biometrics-only enclave key where one check authorizes one signature.
/// The enclave enforces the biometrics. This type makes sure an unlocked
/// context never signs twice, and never prompts: signing runs on the SSH event
/// loop, so another signature needs another asynchronous load.
nonisolated struct SecureEnclaveBiometricKey<PublicKey: NIOSSHPublicKeyProtocol>: NIOSSHPrivateKeyProtocol {
    typealias Signer = (LAContext, Data) throws -> NIOSSHSignatureProtocol

    static var keyPrefix: String { PublicKey.publicKeyPrefix }

    private let wireKey: PublicKey
    private let signer: Signer
    private let check: SecureEnclaveBiometricCheck

    init(publicKey: PublicKey, check: SecureEnclaveBiometricCheck, signer: @escaping Signer) {
        self.wireKey = publicKey
        self.signer = signer
        self.check = check
    }

    var publicKey: NIOSSHPublicKeyProtocol { wireKey }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        guard let held = check.spend() else { throw SecureEnclaveBiometricFailure.checkRequired }
        defer { held.invalidate() }
        // If the check does not satisfy the key, fail instead of asking again.
        held.interactionNotAllowed = true
        do {
            return try signer(held, Data(data))
        } catch {
            throw SecureEnclaveBiometricFailure(error)
        }
    }
}

/// The Keychain form of an enclave reference, marked when the key takes only
/// biometrics. Older builds rewrite key metadata and would drop a flag kept
/// only there. They never rewrite this item, and can't use a marked one.
nonisolated enum SecureEnclaveStoredReference {
    private static let mark = Data([0xFF]) + Data("biometrics-only.v1:".utf8)

    static func encode(_ reference: Data, biometricsOnly: Bool) -> Data {
        biometricsOnly ? mark + reference : reference
    }

    static func decode(_ stored: Data) -> (reference: Data, biometricsOnly: Bool) {
        guard stored.starts(with: mark) else { return (stored, false) }
        return (Data(stored.dropFirst(mark.count)), true)
    }
}

nonisolated extension LAContext {
    /// A context with no passcode button that never counts a recent device unlock.
    static func biometricsOnly(reason: String) -> LAContext {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        return context
    }
}

// MARK: - P-256 wire types

nonisolated private struct SecureEnclaveP256ParsingUnsupported: Error {}

/// NIOSSH's own enclave P-256 key can't wrap its signing call, so these mirror
/// the P-384 types. On the wire it is an ordinary `ecdsa-sha2-nistp256` key.
nonisolated struct SecureEnclaveP256PublicKey: NIOSSHPublicKeyProtocol {
    static let publicKeyPrefix = "ecdsa-sha2-nistp256"

    let key: P256.Signing.PublicKey

    var rawRepresentation: Data { key.x963Representation }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        guard let signature = signature as? SecureEnclaveP256Signature else { return false }
        return key.isValidSignature(signature.signature, for: data)
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        let start = buffer.writerIndex
        buffer.writeSSHString("nistp256")
        buffer.writeSSHBuffer(ByteBuffer(bytes: key.x963Representation))
        return buffer.writerIndex - start
    }

    static func read(from buffer: inout ByteBuffer) throws -> SecureEnclaveP256PublicKey {
        // Only ever sent; NIOSSH's own P-256 type parses keys off the wire.
        throw SecureEnclaveP256ParsingUnsupported()
    }
}

nonisolated struct SecureEnclaveP256Signature: NIOSSHSignatureProtocol {
    static let signaturePrefix = "ecdsa-sha2-nistp256"

    let signature: P256.Signing.ECDSASignature

    var rawRepresentation: Data { signature.rawRepresentation }

    func write(to buffer: inout ByteBuffer) -> Int {
        // r and s are the two 32-byte halves, each sent as an mpint.
        let raw = signature.rawRepresentation
        var body = ByteBuffer()
        body.writeSSHMPInt(raw.prefix(32))
        body.writeSSHMPInt(raw.suffix(32))
        let start = buffer.writerIndex
        buffer.writeSSHBuffer(body)
        return buffer.writerIndex - start
    }

    static func read(from buffer: inout ByteBuffer) throws -> SecureEnclaveP256Signature {
        throw SecureEnclaveP256ParsingUnsupported()
    }
}
