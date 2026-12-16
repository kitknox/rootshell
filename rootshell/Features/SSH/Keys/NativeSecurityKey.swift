// Native OpenSSH resident credentials. Share CTAP2 across standard USB HID
// (Standalone Catalyst) and ISO 7816 NFC (iPhone), separate from WebAuthn.
import CryptoKit
import os
import Foundation

/// OpenSSH resident credential reference. Never include this handle in profile hints.
nonisolated struct NativeFIDO2Info: Codable, Hashable, Sendable {
    let algorithm: String
    let handle: Data
}

#if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
import YubiKit
#if !targetEnvironment(macCatalyst)
import CoreNFC
#endif
#endif

nonisolated enum SecurityKeyFailure: LocalizedError, Equatable {
    case disconnected
    case unavailable, invalid, timeout, cancelled, busy, unsupported, pinRequired, pinRejected(Int?), blocked, full, missing, failed

    var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "Connect a USB security key on Mac or hold an NFC security key to your iPhone.")
        case .invalid: return String(localized: "The security key returned an invalid or unverified response.")
        case .timeout: return String(localized: "The security key operation timed out.")
        case .cancelled: return String(localized: "Security key request cancelled.")
        case .disconnected: return String(localized: "The selected security key was disconnected. Choose a key again.")
        case .busy: return String(localized: "Finish the pending security key request, then try again.")
        case .unsupported: return String(localized: "The security key doesn’t support this operation, algorithm, or required verification. No weaker option was substituted.")
        case .pinRequired: return String(localized: "Enter the FIDO2 PIN for this key. Set one with the manufacturer’s utility if needed.")
        case .pinRejected(let remaining):
            if let remaining { return String(localized: "Incorrect PIN. Attempts remaining on this key — \(remaining).") }
            return String(localized: "Incorrect PIN. Check it before trying again to avoid locking the key.")
        case .blocked: return String(localized: "Verification is blocked. Consult the security key manufacturer before trying again.")
        case .full: return String(localized: "The security key has no free resident credential slots.")
        case .missing: return String(localized: "This credential is unavailable. Use the security key that holds it.")
        case .failed: return String(localized: "Security key communication failed. Check the connection and try again.")
        }
    }
}

#if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE) || os(macOS)

nonisolated struct NativeSecurityKey: Sendable, Identifiable {
    enum Algorithm: String, CaseIterable, Sendable {
        case p384 = "sk-ecdsa-sha2-nistp384@openssh.com"
        case ed25519 = "sk-ssh-ed25519@openssh.com"
        case p256 = "sk-ecdsa-sha2-nistp256@openssh.com"

        #if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
        var cose: COSE.Algorithm {
            switch self {
            case .p256: .es256
            case .ed25519: .edDSA
            case .p384: .es384
            }
        }

        #endif

        var label: String {
            switch self {
            case .p384: "ECDSA-SK P-384"
            case .ed25519: "Ed25519-SK"
            case .p256: "ECDSA-SK P-256"
            }
        }
    }

    #if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
    static var isAvailable: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        NFCReaderSession.readingAvailable
        #endif
    }

    #endif

    let algorithm: Algorithm
    let publicKey: Data
    let handle: Data
    let application: String
    let point: Data
    var id: Data { publicKey }
    var fingerprint: String { Data(SHA256.hash(data: publicKey)).base64EncodedString().replacingOccurrences(of: "=", with: "") }

    init(publicKey: Data, info: NativeFIDO2Info) throws {
        var reader = SSHAgentReader(publicKey)
        guard let algorithm = Algorithm(rawValue: info.algorithm), reader.readString() == info.algorithm,
              (1...1024).contains(info.handle.count) else { throw SecurityKeyFailure.invalid }
        if algorithm != .ed25519 {
            guard reader.readString() == (algorithm == .p384 ? "nistp384" : "nistp256") else { throw SecurityKeyFailure.invalid }
        }
        guard let point = reader.readStringData(), let application = reader.readString(), reader.isAtEnd,
              Self.validApplication(application) else { throw SecurityKeyFailure.invalid }
        switch algorithm {
        case .ed25519: _ = try Curve25519.Signing.PublicKey(rawRepresentation: point)
        case .p256: _ = try P256.Signing.PublicKey(x963Representation: point)
        case .p384: _ = try P384.Signing.PublicKey(x963Representation: point)
        }
        self.publicKey = publicKey
        self.point = point
        self.algorithm = algorithm
        self.handle = info.handle
        self.application = application
    }

    private static func validApplication(_ rp: String) -> Bool {
        rp.hasPrefix("ssh:") && rp.utf8.count <= 253 && rp.utf8.allSatisfy { 32...126 ~= $0 }
    }

    #if os(iOS) && (!targetEnvironment(macCatalyst) || STANDALONE)
    init(application: String, handle: Data, cose: COSE.Key) throws {
        let algorithm: Algorithm
        let point: Data
        switch cose {
        case .ec2(.es256, _, 1, let x, let y) where x.count == 32 && y.count == 32:
            algorithm = .p256
            point = Data([4]) + x + y
        case .ec2(.es384, _, 2, let x, let y) where x.count == 48 && y.count == 48:
            algorithm = .p384
            point = Data([4]) + x + y
        case .okp(.edDSA, _, 6, let x) where x.count == 32:
            algorithm = .ed25519
            point = x
        default: throw SecurityKeyFailure.unsupported
        }
        var writer = SSHAgentWriter()
        writer.writeString(algorithm.rawValue)
        if algorithm != .ed25519 { writer.writeString(algorithm == .p384 ? "nistp384" : "nistp256") }
        writer.writeString(point)
        writer.writeString(application)
        try self.init(publicKey: writer.data, info: NativeFIDO2Info(algorithm: algorithm.rawValue, handle: handle))
    }

    #if targetEnvironment(macCatalyst)
    typealias Device = SecurityKeyUSBConnection.Device
    #else
    // Core NFC selects the physical device when the user taps it.
    struct Device: Sendable {}
    #endif

    enum Interaction: Sendable {
        case working, biometric, touch
    }

    typealias Update = @MainActor @Sendable (Interaction) -> Void

    /// Keep the prompt in step with CTAPHID keep-alives. Both creation and
    /// assertion request user presence, even on keys that send no keep-alives.
    private static func response<R: Sendable>(
        from stream: CTAP2.StatusStream<R>, update: Update
    ) async throws -> R {
        #if targetEnvironment(macCatalyst)
        await update(.touch)
        #endif
        for try await status in stream {
            try Task.checkCancellation()
            switch status {
            case .waitingForUser: await update(.touch)
            case .processing: await update(.working)
            case .finished(let response): return response
            }
        }
        try Task.checkCancellation()
        throw SecurityKeyFailure.failed
    }

    /// Acquire a fresh, operation-scoped token. No implicit retry or PIN cache.
    private static func token(_ session: CTAP2.Session, pin: String, permission: CTAP2.ClientPin.Permission,
                              rp: String? = nil, update: Update) async throws -> CTAP2.Token {
        let info = try await session.getInfo()
        if pin.isEmpty {
            guard info.options.userVerification == true else { throw SecurityKeyFailure.pinRequired }
        } else {
            guard info.options.clientPin == true, info.forcePinChange != true else { throw SecurityKeyFailure.pinRequired }
        }
        do {
            try Task.checkCancellation()
            if pin.isEmpty { await update(.biometric) }
            let result = try await session.getPinUVToken(using: pin.isEmpty ? .uv : .pin(pin), permissions: permission, rpId: rp)
            try Task.checkCancellation()
            if pin.isEmpty { await update(.working) }
            return result
        } catch CTAP2.SessionError.ctapError(.pinInvalid, _) {
            let retries = try? await session.getPinRetries().retries
            throw SecurityKeyFailure.pinRejected(retries)
        }
    }

    static func withSession<T: Sendable>(device: Device, _ run: @Sendable (CTAP2.Session) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard isAvailable else { throw SecurityKeyFailure.unavailable }
        do {
            #if targetEnvironment(macCatalyst)
            let connection = try SecurityKeyUSBConnection(device: device)
            #else
            let connection = try await NFCSmartCardConnection(alertMessage: String(localized: "Hold your security key near the top of your iPhone until finished."))
            #endif
            // Cancellation can arrive while the operation is unwinding. Join
            // one close task so a late NFC stop cannot abort the next scan.
            let closing = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
            @Sendable func closeOnce(_ error: Error?) -> Task<Void, Never> {
                closing.withLock { current in
                    if let current { return current }
                    let task = Task { await connection.close(error: error) }
                    current = task
                    return task
                }
            }
            do {
                let value = try await withTaskCancellationHandler {
                    try Task.checkCancellation()
                    let session = try await CTAP2.Session.makeSession(connection: connection)
                    try Task.checkCancellation()
                    return try await run(session)
                } onCancel: {
                    _ = closeOnce(CancellationError())
                }
                await closeOnce(nil).value
                try Task.checkCancellation()
                return value
            } catch {
                await closeOnce(error).value
                throw error
            }
        } catch _ where Task.isCancelled { throw SecurityKeyFailure.cancelled }
        catch let error as SecurityKeyFailure { throw error }
        catch is CancellationError { throw SecurityKeyFailure.cancelled }
        catch FIDOConnectionError.unsupported { throw SecurityKeyFailure.unsupported }
        catch FIDOConnectionError.cancelled { throw SecurityKeyFailure.cancelled }
        catch FIDOConnectionError.busy { throw SecurityKeyFailure.busy }
        catch FIDOConnectionError.setupFailed(_, let failure as SecurityKeyFailure) { throw failure }
        catch FIDOConnectionError.noDevicesFound { throw SecurityKeyFailure.unavailable }
        catch SmartCardConnectionError.cancelled { throw SecurityKeyFailure.cancelled }
        catch let error as CTAP2.SessionError {
            switch error {
            case .fidoConnectionError(.cancelled, _): throw SecurityKeyFailure.cancelled
            case .fidoConnectionError(.unsupported, _), .featureNotSupported, .extensionNotSupported, .ctapError(.unsupportedAlgorithm, _),
                 .ctapError(.unsupportedOption, _): throw SecurityKeyFailure.unsupported
            case .ctapError(.noCredentials, _): throw SecurityKeyFailure.missing
            case .ctapError(.pinBlocked, _), .ctapError(.uvBlocked, _), .ctapError(.pinAuthBlocked, _): throw SecurityKeyFailure.blocked
            case .ctapError(.keyStoreFull, _): throw SecurityKeyFailure.full
            case .timeout, .ctapError(.userActionTimeout, _): throw SecurityKeyFailure.timeout
            default: throw SecurityKeyFailure.failed
            }
        } catch { throw SecurityKeyFailure.failed }
    }

    static func enroll(_ algorithm: Algorithm, displayName: String, device: Device, pin: String, update: @escaping Update) async throws -> NativeSecurityKey {
        try await withSession(device: device) { session in
            let info = try await session.getInfo()
            guard info.options.residentKey, info.algorithms.isEmpty || info.algorithms.contains(algorithm.cose) else {
                throw SecurityKeyFailure.unsupported
            }
            guard info.remainingDiscoverableCredentials != 0 else { throw SecurityKeyFailure.full }
            let protect = try await CTAP2.Extension.CredProtect(level: .userVerificationRequired, session: session, enforce: true)
            let application = "ssh:rootshell-" + UUID().uuidString
            let token = try await token(session, pin: pin, permission: .makeCredential, rp: application, update: update)
            let random = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            // Match OpenSSH's default user handle. The unique application
            // above keeps distinct resident credentials from overwriting each other.
            let parameters = CTAP2.MakeCredential.Parameters(
                clientDataHash: random, rp: .init(id: application, name: "SSH"),
                user: .init(id: Data(repeating: 0, count: 32), name: "openssh", displayName: displayName),
                pubKeyCredParams: [algorithm.cose], extensions: [protect.input()], rk: true)
            try Task.checkCancellation()
            let response = try await Self.response(from: session.makeCredential(parameters: parameters, token: token), update: update)
            let auth = response.authenticatorData
            guard auth.flags.contains([.userVerified, .userPresent]), auth.rpIdHash == Data(SHA256.hash(data: Data(application.utf8))),
                  protect.output(from: response) == .userVerificationRequired,
                  let credential = auth.attestedCredentialData, credential.credentialPublicKey.algorithm == algorithm.cose else {
                throw SecurityKeyFailure.invalid
            }
            return try NativeSecurityKey(application: application, handle: credential.credentialId, cose: credential.credentialPublicKey)
        }
    }

    static func discover(device: Device, pin: String, update: @escaping Update) async throws -> [NativeSecurityKey] {
        try await withSession(device: device) { session in
            let auth = try await token(session, pin: pin, permission: .credentialManagement, update: update)
            let manager = try await session.credentialManagement(token: auth)
            var result: [NativeSecurityKey] = []
            // Credential enumeration can reset the authenticator's RP cursor.
            // Finish RP enumeration before sending any credential commands.
            // YubiKit's RP iterator maps NO_CREDENTIALS on enumerateRPsBegin
            // to an empty sequence. Later enumeration errors must still surface.
            let relyingParties = try await manager.rps.enumerate()
            for entry in relyingParties {
                try Task.checkCancellation()
                guard validApplication(entry.rp.id),
                      entry.rpIdHash == Data(SHA256.hash(data: Data(entry.rp.id.utf8))) else { continue }
                for try await item in manager.credentials(for: entry.rpIdHash) {
                    try Task.checkCancellation()
                    if let key = try? NativeSecurityKey(application: entry.rp.id, handle: item.credentialId.id, cose: item.publicKey),
                       !result.contains(where: { $0.id == key.id }) { result.append(key) }
                }
            }
            return result
        }
    }

    func sign(_ message: Data, device: Device, pin: String, update: @escaping Update) async throws -> Data {
        try await Self.withSession(device: device) { session in
            let token = try await Self.token(session, pin: pin, permission: .getAssertion, rp: application, update: update)
            let parameters = CTAP2.GetAssertion.Parameters(
                rpId: application, clientDataHash: Data(SHA256.hash(data: message)), allowList: [.init(id: handle)], up: true)
            let response = try await Self.response(from: session.getAssertion(parameters: parameters, token: token), update: update)
            guard response.credential == nil || response.credential?.id == handle else { throw SecurityKeyFailure.invalid }
            return try encodeSignature(response.signature, auth: response.authenticatorData.rawData, message: message)
        }
    }

    #endif

    // Native SK signatures have no extensions field. Verify the exact bytes
    // OpenSSH will reconstruct before returning an agent or NIOSSH response.
    func encodeSignature(_ signature: Data, auth: Data, message: Data) throws -> Data {
        guard auth.count == 37, auth.prefix(32).elementsEqual(SHA256.hash(data: Data(application.utf8))),
              auth[auth.startIndex + 32] & 0xc5 == 5 else { throw SecurityKeyFailure.invalid }
        let signed = auth + Data(SHA256.hash(data: message))
        var inner = Data()
        switch algorithm {
        case .ed25519:
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: point)
            guard key.isValidSignature(signature, for: signed) else { throw SecurityKeyFailure.invalid }
            inner = signature
        case .p256, .p384:
            let raw: Data
            if algorithm == .p256 {
                let key = try P256.Signing.PublicKey(x963Representation: point)
                let sig = try P256.Signing.ECDSASignature(derRepresentation: signature)
                guard key.isValidSignature(sig, for: signed) else { throw SecurityKeyFailure.invalid }
                raw = sig.rawRepresentation
            } else {
                let key = try P384.Signing.PublicKey(x963Representation: point)
                let sig = try P384.Signing.ECDSASignature(derRepresentation: signature)
                guard key.isValidSignature(sig, for: signed) else { throw SecurityKeyFailure.invalid }
                raw = sig.rawRepresentation
            }
            SSHAgentWriter.appendMPInt(raw.prefix(raw.count / 2), to: &inner)
            SSHAgentWriter.appendMPInt(raw.suffix(raw.count / 2), to: &inner)
        }
        var writer = SSHAgentWriter()
        writer.writeString(algorithm.rawValue)
        writer.writeString(inner)
        return writer.data + auth.suffix(5)
    }
}
#endif
