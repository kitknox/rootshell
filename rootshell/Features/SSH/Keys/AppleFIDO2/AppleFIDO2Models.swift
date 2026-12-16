//
//  AppleFIDO2Models.swift
//  rootshell
//
//  Data models for Apple AuthenticationServices WebAuthn SSH key support.
//  Credentials may be backed by either an external FIDO2 security key or a
//  platform passkey held by the user's passkey provider.
//
//  Supports: sk-ecdsa-sha2-nistp256@openssh.com (ECDSA P-256 only)
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import CryptoKit

// MARK: - Credential Backing

/// The Authentication Services credential store that owns the private key.
///
/// Raw values are persisted in SSH key metadata. Do not rename them.
nonisolated enum AppleFIDO2CredentialBacking: String, Codable, Hashable, Sendable {
    case securityKey
    case platformPasskey

    var isPasskey: Bool { self == .platformPasskey }
}

// MARK: - Apple FIDO2 Credential Info

/// Information about a FIDO2 credential created via Apple AuthenticationServices
/// This data is stored alongside SSH key metadata for signing operations
nonisolated struct AppleFIDO2CredentialInfo: Codable, Hashable, Sendable {
    /// Credential ID returned from registration (opaque blob)
    let credentialID: Data

    /// WebAuthn relying party ID embedded in the OpenSSH public key.
    let rpID: String

    /// User handle provided during credential creation
    let userHandle: Data

    /// User name associated with the credential (for display)
    let userName: String

    /// Public key in uncompressed EC point format (65 bytes: 0x04 + x + y)
    let publicKeyPoint: Data

    /// Date when the credential was created
    let createdDate: Date

    /// Whether the credential lives on an external authenticator or in the
    /// system passkey store. This determines which provider must be used for
    /// every future assertion.
    let backing: AppleFIDO2CredentialBacking

    /// Older external keys request verification when available. Passkeys always require it.
    let requireVerification: Bool

    /// Relying Party ID for FIDO2 credentials
    /// This must match the domain configured in Associated Domains entitlement
    /// and have a valid apple-app-site-association file at /.well-known/
    ///
    /// Note: OpenSSH uses "ssh:" but Apple requires a real web domain
    /// The domain only needs to serve the AASA file, not be a full website
    static let sshRpID = "beta.rootshell.com"

    /// SSH key type for ECDSA P-256 SK keys
    static let sshKeyType = "sk-ecdsa-sha2-nistp256@openssh.com"

    /// Public key in SSH wire format for authorized_keys
    var publicKeySSH: Data {
        buildSSHPublicKeyBlob()
    }

    /// Public key string for authorized_keys file
    var sshPublicKeyString: String {
        let base64 = publicKeySSH.base64EncodedString()
        return "\(Self.sshKeyType) \(base64) \(userName)"
    }

    init(
        credentialID: Data,
        rpID: String = AppleFIDO2CredentialInfo.sshRpID,
        userHandle: Data,
        userName: String,
        publicKeyPoint: Data,
        backing: AppleFIDO2CredentialBacking = .securityKey,
        requireVerification: Bool = false,
        createdDate: Date = Date()
    ) {
        self.credentialID = credentialID
        self.rpID = rpID
        self.userHandle = userHandle
        self.userName = userName
        self.publicKeyPoint = publicKeyPoint
        self.backing = backing
        self.requireVerification = backing.isPasskey || requireVerification
        self.createdDate = createdDate
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case credentialID, rpID, userHandle, userName, publicKeyPoint
        case createdDate, backing, requireVerification
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        credentialID = try container.decode(Data.self, forKey: .credentialID)
        rpID = try container.decode(String.self, forKey: .rpID)
        userHandle = try container.decode(Data.self, forKey: .userHandle)
        userName = try container.decode(String.self, forKey: .userName)
        publicKeyPoint = try container.decode(Data.self, forKey: .publicKeyPoint)
        createdDate = try container.decode(Date.self, forKey: .createdDate)
        // Metadata written before passkey support only represented external
        // security keys, so that is the safe backward-compatible default.
        backing = try container.decodeIfPresent(
            AppleFIDO2CredentialBacking.self,
            forKey: .backing
        ) ?? .securityKey
        let required = try container.decodeIfPresent(Bool.self, forKey: .requireVerification) ?? false
        requireVerification = backing.isPasskey || required
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(credentialID, forKey: .credentialID)
        try container.encode(rpID, forKey: .rpID)
        try container.encode(userHandle, forKey: .userHandle)
        try container.encode(userName, forKey: .userName)
        try container.encode(publicKeyPoint, forKey: .publicKeyPoint)
        try container.encode(createdDate, forKey: .createdDate)
        try container.encode(backing, forKey: .backing)
        try container.encode(requireVerification, forKey: .requireVerification)
    }

    /// Build SSH wire format public key blob
    /// Format: algorithm || curve || point || application
    private func buildSSHPublicKeyBlob() -> Data {
        var buffer = Data()

        // Algorithm string
        let algo = Self.sshKeyType
        var algoLength = UInt32(algo.utf8.count).bigEndian
        buffer.append(Data(bytes: &algoLength, count: 4))
        buffer.append(algo.data(using: .utf8)!)

        // Curve identifier
        let curve = "nistp256"
        var curveLength = UInt32(curve.utf8.count).bigEndian
        buffer.append(Data(bytes: &curveLength, count: 4))
        buffer.append(curve.data(using: .utf8)!)

        // EC point (uncompressed)
        var pointLength = UInt32(publicKeyPoint.count).bigEndian
        buffer.append(Data(bytes: &pointLength, count: 4))
        buffer.append(publicKeyPoint)

        // Application (rpID)
        let appData = rpID.data(using: .utf8) ?? Data()
        var appLength = UInt32(appData.count).bigEndian
        buffer.append(Data(bytes: &appLength, count: 4))
        buffer.append(appData)

        return buffer
    }
}

// MARK: - Apple FIDO2 Signature Result

/// Validated WebAuthn fields. Preserve both signed byte strings verbatim, including
/// any CBOR extensions after the fixed 37-byte assertion header (OpenSSH PROTOCOL.u2f).
nonisolated struct AppleFIDO2SignatureResult: Sendable {
    let flags: UInt8
    let counter: UInt32
    static let signaturePrefix = "webauthn-sk-ecdsa-sha2-nistp256@openssh.com"
    let body: Data

    var agentBlob: Data {
        SSHAgentWriter.publicKeyBlobPrefix(Self.signaturePrefix) + body
    }

    init(signature: Data, authenticatorData: Data, clientDataJSON: Data, challenge: Data,
         publicKeyPoint: Data, requireVerification: Bool) throws {
        let rp = AppleFIDO2CredentialInfo.sshRpID
        let auth = [UInt8](authenticatorData)
        let expectedChallenge = challenge.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard auth.count >= 37, auth.prefix(32).elementsEqual(SHA256.hash(data: Data(rp.utf8))),
              auth[32] & 0x01 != 0, auth[32] & 0x40 == 0,
              (auth[32] & 0x80 != 0) == (auth.count > 37),
              !requireVerification || auth[32] & 0x04 != 0,
              let json = try? JSONSerialization.jsonObject(with: clientDataJSON) as? [String: Any],
              json["type"] as? String == "webauthn.get",
              json["challenge"] as? String == expectedChallenge,
              let origin = json["origin"] as? String, origin == "https://\(rp)",
              let key = try? P256.Signing.PublicKey(x963Representation: publicKeyPoint),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature),
              key.isValidSignature(parsed, for: authenticatorData + Data(SHA256.hash(data: clientDataJSON)))
        else {
            throw AppleFIDO2Error.invalidCredential(String(localized: "The security key returned an invalid or unverified SSH assertion."))
        }

        flags = auth[32]
        counter = auth[33..<37].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let raw = parsed.rawRepresentation
        var inner = Data()
        SSHAgentWriter.appendMPInt(raw.prefix(32), to: &inner)
        SSHAgentWriter.appendMPInt(raw.suffix(32), to: &inner)
        var writer = SSHAgentWriter()
        writer.writeString(inner)
        writer.writeByte(flags)
        writer.writeUInt32(counter)
        writer.writeString(origin)
        writer.writeString(clientDataJSON)
        writer.writeString(Data(auth.dropFirst(37)))
        body = writer.data
    }
}

// MARK: - Apple FIDO2 State

/// State for Apple FIDO2 operations (for UI feedback)
enum AppleFIDO2State: Equatable, Sendable {
    /// No operation in progress
    case idle

    /// Waiting for user interaction with security key
    case waitingForSecurityKey(operation: String)

    /// Operation completed successfully
    case success

    /// Operation failed
    case failed(String)

    var isWaiting: Bool {
        if case .waitingForSecurityKey = self { return true }
        return false
    }

    var operationDescription: String? {
        if case .waitingForSecurityKey(let operation) = self {
            return operation
        }
        return nil
    }
}

// MARK: - Apple FIDO2 Error

/// Errors specific to Apple AuthenticationServices FIDO2 operations
nonisolated enum AppleFIDO2Error: LocalizedError, Sendable {
    /// User cancelled the operation
    case cancelled

    /// No security key available
    case noSecurityKey

    /// Passkeys cannot currently be created or used on this device.
    case passkeyUnavailable

    /// Credential not found on security key
    case credentialNotFound

    /// Invalid credential data
    case invalidCredential(String)

    /// Registration failed
    case registrationFailed(String)

    /// Assertion (signing) failed
    case assertionFailed(String)

    /// Platform not supported
    case platformNotSupported

    /// Invalid rpID for SSH
    case invalidRpID

    case domainAssociation

    // AuthenticationServices reports #778 as a generic failure. Inspect the
    // underlying messages too, but never classify a generic failure by code alone.
    static func isDomainAssociationFailure(_ error: Error) -> Bool {
        var cause: NSError? = error as NSError
        for _ in 0..<5 {
            guard let current = cause else { break }
            let details = [current.localizedDescription, current.localizedFailureReason,
                           current.userInfo[NSDebugDescriptionErrorKey] as? String].compactMap { $0 }
            if details.contains(where: {
                $0.localizedCaseInsensitiveContains("not associated with domain")
                    && $0.localizedCaseInsensitiveContains(AppleFIDO2CredentialInfo.sshRpID)
            }) { return true }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Unknown AuthenticationServices error
    case authServicesError(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return String(
                localized: "Operation was cancelled",
                comment: "WebAuthn SSH credential error: user cancelled"
            )
        case .noSecurityKey:
            return String(
                localized: "No security key detected. Connect your security key via USB-C, Lightning, or NFC.",
                comment: "WebAuthn SSH credential error: external security key unavailable"
            )
        case .passkeyUnavailable:
            return String(
                localized: "Passkeys are unavailable. Make sure a passkey provider is set up (iCloud Keychain, or a third-party manager like 1Password) and this device has a passcode.",
                comment: "WebAuthn SSH credential error: platform passkeys unavailable"
            )
        case .credentialNotFound:
            return String(
                localized: "Credential not found. It may not have synced to this device yet.",
                comment: "WebAuthn SSH credential error: saved credential is absent"
            )
        case .invalidCredential(let detail):
            return String(
                localized: "Invalid credential: \(detail)",
                comment: "WebAuthn SSH credential error with technical detail"
            )
        case .registrationFailed(let detail):
            return String(
                localized: "Failed to create credential: \(detail)",
                comment: "WebAuthn SSH credential registration error with technical detail"
            )
        case .assertionFailed(let detail):
            return String(
                localized: "Failed to sign: \(detail)",
                comment: "WebAuthn SSH credential signing error with technical detail"
            )
        case .platformNotSupported:
            return String(
                localized: "WebAuthn credentials are not supported on this device.",
                comment: "WebAuthn SSH credential error: unsupported platform"
            )
        case .invalidRpID:
            return String(
                localized: "Invalid relying party ID for SSH.",
                comment: "WebAuthn SSH credential error: invalid relying party"
            )
        case .domainAssociation:
            #if targetEnvironment(macCatalyst) && STANDALONE
            return String(localized: "macOS couldn’t verify rootshell’s association with \(AppleFIDO2CredentialInfo.sshRpID). You don’t need to reset your key or PIN. For USB security keys, you can create or import a separate key with Native OpenSSH Security Key (Mac USB). The server must accept its public key.")
            #else
            return String(localized: "The system couldn’t verify rootshell’s association with \(AppleFIDO2CredentialInfo.sshRpID). Check your internet connection and try again later. You don’t need to reset your security key or PIN.")
            #endif
        case .authServicesError(let detail):
            return String(
                localized: "Authentication error: \(detail)",
                comment: "Authentication Services error with technical detail"
            )
        }
    }

    /// Whether this error indicates the user should retry
    var isRetryable: Bool {
        switch self {
        case .domainAssociation, .cancelled, .noSecurityKey, .passkeyUnavailable, .credentialNotFound:
            return true
        default:
            return false
        }
    }
}
