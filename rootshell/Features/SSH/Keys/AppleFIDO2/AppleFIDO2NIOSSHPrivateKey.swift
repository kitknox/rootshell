//
//  AppleFIDO2NIOSSHPrivateKey.swift
//  rootshell
//
//  NIOSSH integration for Apple FIDO2 SK (Security Key) SSH authentication
//  Routes signing through AppleFIDO2Signer and formats responses for
//  sk-ecdsa-sha2-nistp256@openssh.com
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import NIOSSH
import NIOCore
import os

// MARK: - Shared Logger

nonisolated private let appleFIDO2NIOSSHLogger = Logger(
    subsystem: "com.rootshell",
    category: "AppleFIDO2NIOSSH"
)

// MARK: - Apple FIDO2 Reference

/// Reference to an Apple FIDO2 credential for use in SSHPrivateKeyVariant
/// Contains only the information needed to locate and use the credential
struct AppleFIDO2Reference: Sendable, Hashable {
    /// SSHKey.id for looking up metadata
    let keyID: UUID

    /// Credential ID from registration
    let credentialID: Data

    /// Cached public key blob in SSH wire format
    let publicKeyBlob: Data

    /// User name for display
    let userName: String

    /// Authentication Services credential store used for assertions.
    let backing: AppleFIDO2CredentialBacking
    let publicKeyPoint: Data
    let requireVerification: Bool
}

// MARK: - ECDSA-SK P-256 Public Key for Apple FIDO2

/// ECDSA P-256 SK public key for Apple FIDO2 authentication
struct AppleFIDO2ECDSASKP256PublicKey: NIOSSHPublicKeyProtocol, Hashable, Sendable {
    // Use WebAuthn-specific key type that matches the signature format
    static var publicKeyPrefix: String { "webauthn-sk-ecdsa-sha2-nistp256@openssh.com" }

    /// OpenSSH certificate support: certs minted by `ssh-keygen -s` over an sk-ecdsa
    /// public key carry this type name; the embedded components (curve, point,
    /// application) parse via `read(from:)`. The userauth signature stays the
    /// WebAuthn format above.
    static var certifiedKeyPrefix: String? { "sk-ecdsa-sha2-nistp256-cert-v01@openssh.com" }

    private let publicKeyPoint: Data  // Uncompressed EC point (65 bytes: 0x04 + x + y)
    private let application: String   // "ssh:" for SSH keys
    let publicKeyBlob: Data

    var rawRepresentation: Data { publicKeyPoint }

    init(reference: AppleFIDO2Reference) {
        self.publicKeyBlob = reference.publicKeyBlob
        self.application = AppleFIDO2CredentialInfo.sshRpID
        self.publicKeyPoint = reference.publicKeyPoint
    }

    init(publicKeyPoint: Data, application: String = AppleFIDO2CredentialInfo.sshRpID) {
        self.publicKeyPoint = publicKeyPoint
        self.application = application
        self.publicKeyBlob = Self.buildPublicKeyBlob(publicKeyPoint: publicKeyPoint, application: application)
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D) -> Bool {
        return false  // Server verifies signatures
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        var written = 0

        // Write curve identifier
        let curve = "nistp256"
        let curveData = curve.data(using: .utf8) ?? Data()
        written += buffer.writeInteger(UInt32(curveData.count))
        written += buffer.writeBytes(curveData)

        // Write EC point
        written += buffer.writeInteger(UInt32(publicKeyPoint.count))
        written += buffer.writeBytes(publicKeyPoint)

        // Write application string
        let appData = application.data(using: .utf8) ?? Data()
        written += buffer.writeInteger(UInt32(appData.count))
        written += buffer.writeBytes(appData)

        return written
    }

    static func read(from buffer: inout ByteBuffer) throws -> AppleFIDO2ECDSASKP256PublicKey {
        // Mirrors write(to:): string curve, string ec point, string application.
        // Used when parsing sk-ecdsa certificates (the cert embeds these components).
        guard
            let curveLength = buffer.readInteger(as: UInt32.self),
            let curve = buffer.readBytes(length: Int(curveLength)),
            String(decoding: curve, as: UTF8.self) == "nistp256",
            let pointLength = buffer.readInteger(as: UInt32.self),
            let point = buffer.readBytes(length: Int(pointLength)),
            let appLength = buffer.readInteger(as: UInt32.self),
            let app = buffer.readBytes(length: Int(appLength))
        else {
            throw AppleFIDO2Error.assertionFailed(
                String(
                    localized: "Invalid sk-ecdsa public key encoding.",
                    comment: "WebAuthn SSH key parsing error detail"
                )
            )
        }

        return AppleFIDO2ECDSASKP256PublicKey(
            publicKeyPoint: Data(point),
            application: String(decoding: app, as: UTF8.self)
        )
    }

    private static func buildPublicKeyBlob(publicKeyPoint: Data, application: String) -> Data {
        var buffer = Data()

        // Algorithm string
        let algo = "sk-ecdsa-sha2-nistp256@openssh.com"
        var algoLength = UInt32(algo.utf8.count).bigEndian
        buffer.append(Data(bytes: &algoLength, count: 4))
        buffer.append(algo.data(using: .utf8)!)

        // Curve identifier
        let curve = "nistp256"
        var curveLength = UInt32(curve.utf8.count).bigEndian
        buffer.append(Data(bytes: &curveLength, count: 4))
        buffer.append(curve.data(using: .utf8)!)

        // EC point
        var pointLength = UInt32(publicKeyPoint.count).bigEndian
        buffer.append(Data(bytes: &pointLength, count: 4))
        buffer.append(publicKeyPoint)

        // Application
        let appData = application.data(using: .utf8) ?? Data()
        var appLength = UInt32(appData.count).bigEndian
        buffer.append(Data(bytes: &appLength, count: 4))
        buffer.append(appData)

        return buffer
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(publicKeyBlob)
    }

    public static func == (lhs: AppleFIDO2ECDSASKP256PublicKey, rhs: AppleFIDO2ECDSASKP256PublicKey) -> Bool {
        lhs.publicKeyBlob == rhs.publicKeyBlob
    }
}

// MARK: - WebAuthn ECDSA-SK P-256 Signature for Apple FIDO2

/// WebAuthn ECDSA P-256 SK signature format for Apple FIDO2
/// Uses webauthn-sk-ecdsa-sha2-nistp256@openssh.com format which includes clientData
struct AppleFIDO2ECDSASKP256Signature: NIOSSHSignatureProtocol, Hashable, Sendable {
    static var signaturePrefix: String { AppleFIDO2SignatureResult.signaturePrefix }
    let rawRepresentation: Data

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeBytes(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> Self {
        // Retain the original wire bytes including the signed extensions.
        var cursor = buffer
        guard let sigLength = cursor.readInteger(as: UInt32.self),
              cursor.readSlice(length: Int(sigLength)) != nil,
              let flags = cursor.readInteger(as: UInt8.self),
              cursor.readInteger(as: UInt32.self) != nil,
              let originLength = cursor.readInteger(as: UInt32.self),
              cursor.readSlice(length: Int(originLength)) != nil,
              let clientLength = cursor.readInteger(as: UInt32.self),
              cursor.readSlice(length: Int(clientLength)) != nil,
              let extLength = cursor.readInteger(as: UInt32.self),
              (flags & 0x80 != 0) == (extLength > 0),
              cursor.readSlice(length: Int(extLength)) != nil,
              let bytes = buffer.readBytes(length: cursor.readerIndex - buffer.readerIndex) else {
            throw AppleFIDO2Error.assertionFailed(String(localized: "Failed to read the WebAuthn SK signature."))
        }
        return Self(rawRepresentation: Data(bytes))
    }
}

// MARK: - ECDSA-SK P-256 Private Key for Apple FIDO2

/// ECDSA P-256 SK private key wrapper that routes signing through AppleFIDO2Signer
final class AppleFIDO2ECDSASKP256PrivateKey: NIOSSHPrivateKeyProtocol, @unchecked Sendable {
    static var keyPrefix: String { "sk-ecdsa-sha2-nistp256@openssh.com" }

    private let reference: AppleFIDO2Reference
    private let cachedPublicKey: AppleFIDO2ECDSASKP256PublicKey
    private static let signingTimeout: TimeInterval = 60.0

    init(reference: AppleFIDO2Reference) {
        self.reference = reference
        self.cachedPublicKey = AppleFIDO2ECDSASKP256PublicKey(reference: reference)
        appleFIDO2NIOSSHLogger.info("Created AppleFIDO2ECDSASKP256PrivateKey for key: \(reference.keyID)")
    }

    var publicKey: NIOSSHPublicKeyProtocol { cachedPublicKey }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        appleFIDO2NIOSSHLogger.info("ECDSA-SK P-256 signature requested for key \(self.reference.keyID)")

        return try performAppleFIDO2Signing(data: Data(data), reference: reference, timeout: Self.signingTimeout)
    }
}

// NIOSSH calls on its event loop. Keep the result synchronized even when the
// caller times out, and dismiss the system sheet on cancellation.
private func performAppleFIDO2Signing(
    data: Data, reference: AppleFIDO2Reference, timeout: TimeInterval
) throws -> AppleFIDO2ECDSASKP256Signature {
    guard !Thread.isMainThread else {
        throw AppleFIDO2Error.assertionFailed(String(localized: "Cannot present the security key prompt on a blocked UI thread."))
    }
    let semaphore = DispatchSemaphore(value: 0)
    let result = OSAllocatedUnfairLock<Result<AppleFIDO2SignatureResult, Error>?>(initialState: nil)
    let task = Task { @MainActor in
        do {
            let signed = try await AppleFIDO2Signer().signSSHData(reference: reference, sessionData: data)
            result.withLock { $0 = .success(signed) }
        } catch {
            result.withLock { $0 = .failure(error) }
        }
        semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + timeout) == .success, let signed = result.withLock({ $0 }) else {
        task.cancel()
        throw AppleFIDO2Error.assertionFailed(String(localized: "Signing timed out."))
    }
    return try AppleFIDO2ECDSASKP256Signature(rawRepresentation: signed.get().body)
}

// MARK: - Factory Function

/// Creates an Apple FIDO2 NIOSSH private key implementation
/// - Parameter reference: The Apple FIDO2 reference containing credential metadata
/// - Returns: An ECDSA P-256 SK private key wrapper
func createAppleFIDO2PrivateKey(reference: AppleFIDO2Reference) -> any NIOSSHPrivateKeyProtocol {
    appleFIDO2NIOSSHLogger.info("Creating Apple FIDO2 private key for key \(reference.keyID)")
    return AppleFIDO2ECDSASKP256PrivateKey(reference: reference)
}

// MARK: - Algorithm Registration

/// Register Apple FIDO2 SK algorithm types with NIOSSH
/// Call this during app initialization before using Apple FIDO2 authentication
func registerAppleFIDO2Algorithms() {
    NIOSSHAlgorithms.register(
        publicKey: AppleFIDO2ECDSASKP256PublicKey.self,
        signature: AppleFIDO2ECDSASKP256Signature.self
    )

    appleFIDO2NIOSSHLogger.info("Registered Apple FIDO2 SK algorithms with NIOSSH")
}
