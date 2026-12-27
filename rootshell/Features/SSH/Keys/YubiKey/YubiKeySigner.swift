//
//  YubiKeySigner.swift
//  rootshell
//
//  Handles signing operations with YubiKey PIV
//  Migrated to yubikit-swift SDK with async/await APIs
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os.log
import YubiKit
import Crypto
import NIOCore

/// Handles signing operations with YubiKey
///
/// Signing operations are serialized to prevent conflicts when multiple tabs
/// attempt to use the YubiKey simultaneously. The PIN is kept between operations
/// unless the slot's policy asks for it on every use.
@MainActor
final class YubiKeySigner {
    private nonisolated static let logger = Logger(
        subsystem: "com.rootshell",
        category: "YubiKeySigner"
    )

    private let connectionManager: YubiKeyConnectionManager

    /// Shared signer instance for serializing operations across all tabs. The
    /// only instance: a second one would have its own PIN cache.
    static let shared = YubiKeySigner(connectionManager: .shared)

    /// Whether PIN has been verified in the current session
    /// For wired connections: reset when connection is lost
    /// For NFC: PIN is re-verified each tap using cached value
    private var pinVerifiedForSession = false

    /// PINs that may be sent without asking. A YubiKey forgets a verified PIN
    /// between NFC taps, so it is kept here when the slot's policy allows.
    private var pinMemory = PIVPINMemory()

    /// The NFC connection the PIN was verified on, if any. The YubiKey holds
    /// that verification only for that connection, so a new tap, even of the
    /// same key, never matches and verifies the cached PIN again.
    private var pinVerifiedNFCConnection: Int?

    /// Serial of the YubiKey the cached PIN and verified flags belong to.
    private var pinStateSerial: UInt32?

    private init(connectionManager: YubiKeyConnectionManager) {
        self.connectionManager = connectionManager

        // Listen for WIRED disconnection to reset PIN state
        // NFC disconnects are expected and handled differently (PIN is cached)
        Task { @MainActor in
            for await notification in NotificationCenter.default.notifications(named: .yubiKeyDidDisconnect) {
                // Extract connection method from notification
                let methodRawValue = notification.userInfo?["method"] as? String
                let method = methodRawValue.flatMap { YubiKeyConnectionMethod(rawValue: $0) }

                // Only reset PIN state for wired disconnects
                // NFC operations handle their own PIN caching
                if method != .nfc {
                    Self.logger.info("Wired YubiKey disconnected - resetting PIN state")
                    self.pinVerifiedForSession = false
                    self.pinMemory.forget()
                }
            }
        }
    }

    /// Acquire exclusive access to the YubiKey for signing. The queue lives in
    /// the connection manager so Settings actions wait in it too.
    private func acquireSigningLock(serial: UInt32) async throws {
        guard await connectionManager.beginExclusiveUse(reusingNFCSessionOf: serial) else {
            // Cancelled before its turn, for example by its SSH request timing out.
            throw CancellationError()
        }
    }

    /// Whether the operation queued next is another signing operation for the
    /// YubiKey this NFC session is connected to, which reuses the session and
    /// ends it. Anything else opens its own.
    private var hasQueuedOperations: Bool {
        connectionManager.nextOperationReusesNFCSession
    }

    /// Release the signing lock and allow next queued operation
    private func releaseSigningLock() {
        pinMemory.dropEnteredPIN()
        connectionManager.endExclusiveUse()
    }

    // MARK: - Device Binding

    /// Drop cached PIN state that belongs to another YubiKey. A serial of 0
    /// means none was reported; that identifies no key to hold a PIN for.
    private func scopePINState(to serial: UInt32) throws {
        guard serial != 0 else {
            clearPINState()
            pinStateSerial = nil
            throw YubiKeyError.unverifiedDevice
        }
        guard pinStateSerial != serial else { return }
        clearPINState()
        pinStateSerial = serial
    }

    private func clearPINState() {
        pinMemory.forget()
        pinVerifiedForSession = false
        pinVerifiedNFCConnection = nil
    }

    /// Stop if the caller has gone away because its request timed out or was
    /// cancelled, so a result nobody is waiting for doesn't prompt for a PIN
    /// or use the key. Checked on getting the queue, before connecting, before
    /// a PIN is sent, and before each sign, decrypt or key agreement. An NFC
    /// session left open is ended when the queue is released.
    private func checkStillWanted() throws {
        try Task.checkCancellation()
    }

    /// End an NFC session inherited from the previous signature before the
    /// app's PIN prompt, which the system NFC sheet would cover. The tap after
    /// entry opens a new session.
    private func endInheritedNFCSession() async {
        #if os(iOS) && !os(visionOS)
        await connectionManager.closeNFCSessionImmediately()
        pinVerifiedNFCConnection = nil
        #endif
    }

    /// Whether to ask for the PIN before an NFC tap. An every-use slot always
    /// asks, whatever was verified before.
    private func needsPIN(for pinUse: YubiKeyPINPolicy?) -> Bool {
        guard pinUse.requiresPIN, pinMemory.pin(for: pinUse) == nil else { return false }
        return pinUse.verifiesEachUse || !pinVerifiedForSession
    }

    /// PIV session on the YubiKey the key reference names. Identity and session
    /// come from one captured connection, so a PIN can't reach another key.
    private func verifiedSession(
        serial: UInt32
    ) async throws -> (session: PIVSession, method: YubiKeyConnectionMethod, connectionID: Int) {
        do {
            return try await connectionManager.verifiedPIVSession(serial: serial)
        } catch {
            // A refusal ends the NFC session.
            pinVerifiedNFCConnection = nil
            throw error
        }
    }

    // MARK: - PIV Signing

    /// Sign data using a PIV slot
    func signWithPIV(
        serialNumber: UInt32,
        slot: PIVSlot,
        algorithm: YubiKeyAlgorithm,
        pinPolicy: YubiKeyPINPolicy?,
        data: Data,
        flags: UInt32
    ) async throws -> ByteBuffer {
        // Serialize operations
        try await acquireSigningLock(serial: serialNumber)
        defer { releaseSigningLock() }
        try checkStillWanted()

        // Surface the hardware-key overlay for this SSH/agent signing op. The
        // overlay only becomes visible if we end up waiting on the key (insert
        // or touch); a present key signs fast enough to never show it. Settings
        // / management ops don't go through the signer, so they never trigger
        // it.
        HardwareKeyActivityCoordinator.shared.beginActivity(
            algorithm: algorithm, formFactor: connectionManager.formFactor(ofSerial: serialNumber)
        )
        defer { HardwareKeyActivityCoordinator.shared.finishActivity() }

        // For NFC: collect PIN BEFORE starting NFC session
        let willUseNFC = await connectionManager.willUseNFC()

        // Determine if we need to prompt for PIN
        try scopePINState(to: serialNumber)
        let expectedPINUse = pinPolicy?.resolved(for: slot, onFIPSKey: isStrictFIPSKey(serialNumber))
        let needsPINPrompt = needsPIN(for: expectedPINUse)

        if willUseNFC && needsPINPrompt {
            await endInheritedNFCSession()
            Self.logger.info("NFC mode: collecting PIN before starting NFC session")
            pinMemory.enter(
                try await connectionManager.requestPIN(serial: serialNumber, slot: slot), for: expectedPINUse
            )
        }

        // Fresh PIV session on the referenced YubiKey; any other key is refused
        // before a PIN is submitted to it.
        let opened = try await openSlot(serial: serialNumber, slot: slot, expected: expectedPINUse)
        // Connecting may be what told us which kind of YubiKey this is.
        HardwareKeyActivityCoordinator.shared.update(formFactor: connectionManager.formFactor(ofSerial: serialNumber))
        let session = opened.session
        let connectionID = opened.connectionID
        let connectionMethod: YubiKeyConnectionMethod? = opened.method
        let pivSlot = slot.toYubiKitSlot
        let slotMetadata = opened.metadata
        let pinUse = opened.pinUse

        // Verify PIN if required
        if pinUse.requiresPIN {
            do {
                if connectionMethod == .nfc {
                    // NFC: verify once per NFC session
                    if pinVerifiedNFCConnection != connectionID || pinUse.verifiesEachUse {
                        if let pin = pinMemory.pin(for: pinUse) {
                            Self.logger.info("NFC mode: verifying PIN with YubiKey using cached value")
                            try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                            pinVerifiedNFCConnection = connectionID
                        } else {
                            Self.logger.error("NFC mode: no cached PIN available")
                            throw YubiKeyError.pinRequired
                        }
                    } else {
                        Self.logger.info("NFC mode: PIN already verified in this session, skipping")
                    }
                } else if !pinVerifiedForSession || pinUse.verifiesEachUse {
                    // Wired: verify once, then YubiKey caches, unless it
                    // wants the PIN for every use
                    if let pin = pinMemory.pin(for: pinUse) {
                        try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                    } else {
                        try await verifyPIN(session: session, serial: serialNumber, slot: slot, pinUse: pinUse)
                    }
                    pinVerifiedForSession = true
                }
            } catch {
                // Clear cached PIN on verification failure
                if (error as? YubiKeyError)?.isSecurityError == true {
                    Self.logger.warning("PIN verification failed - clearing cached PIN")
                    pinMemory.forget()
                    pinVerifiedForSession = false
                    pinVerifiedNFCConnection = nil
                }
                // Close NFC session if needed
                #if os(iOS) && !os(visionOS)
                if connectionMethod == .nfc {
                    await connectionManager.closeNFCSession(withError: "PIN verification failed")
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                } else if let method = connectionMethod {
                    // Wired: restore .connected so the next attempt reuses this
                    // still-open connection instead of opening a second SDK
                    // connection, which fails with "another connection in progress".
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #else
                if let method = connectionMethod {
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #endif
                throw error
            }
        }

        // Update state
        connectionManager.updateState(.signing)

        // Wired signs show "Touch your YubiKey now" according to the slot's touch
        // policy, read fresh each time so a regenerated key can't leave it stale.
        // A slow no-touch RSA-4096 sign must not trip it. NFC keeps the system sheet.
        let touchPromptDelay: Duration? = connectionMethod == .nfc
            ? nil
            : Self.touchEscalationDelay(for: slotMetadata?.touchPolicy)

        // Perform signing using new type-specific APIs
        // If signing fails with security error, retry once after re-verifying PIN
        let signature: Data
        do {
            signature = try await performSigningWithRetry(
                session: session,
                slot: slot,
                pinUse: pinUse,
                policyReported: opened.metadata != nil,
                serial: serialNumber,
                pivSlot: pivSlot,
                algorithm: algorithm,
                data: data,
                flags: flags,
                connectionMethod: connectionMethod,
                connectionID: connectionID,
                touchPromptDelay: touchPromptDelay
            )
            Self.logger.info("PIV signing successful for slot \(slot.rawValue)")
        } catch {
            Self.logger.error("PIV signing failed: \(error.localizedDescription)")
            // Handle post-error state
            if let method = connectionMethod {
                #if os(iOS) && !os(visionOS)
                if method == .nfc {
                    await connectionManager.closeNFCSession(withError: "Signing failed")
                    connectionManager.updateState(.disconnected)
                } else {
                    restoreConnectedState(method: method)
                }
                #else
                restoreConnectedState(method: method)
                #endif
            }
            throw error
        }

        // Handle post-signing state
        if let method = connectionMethod {
            #if os(iOS) && !os(visionOS)
            if method == .nfc {
                if hasQueuedOperations {
                    Self.logger.info("NFC signing complete, keeping session open for the next signing operation")
                    restoreConnectedState(method: method)
                } else {
                    Self.logger.info("NFC signing complete, no more operations - closing session")
                    await connectionManager.closeNFCSessionImmediately()
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                }
            } else {
                restoreConnectedState(method: method)
            }
            #else
            restoreConnectedState(method: method)
            #endif
        }

        // Format signature for SSH
        return try formatSSHSignature(signature, algorithm: algorithm, flags: flags)
    }

    // MARK: - PIV Prehashed Signing (for GPG agent forwarding)

    /// Sign a precomputed digest using a PIV slot. Unlike
    /// ``signWithPIV(slot:algorithm:data:flags:)``, this does not wrap
    /// the output in SSH wire format and does not hash the input —
    /// the digest must already be the SHA-1/224/256/384/512 output the
    /// remote `gpg-agent` set via `SETHASH`. Returns the raw signature
    /// bytes: 64 bytes (r||s) for Ed25519, an ASN.1 DER `SEQUENCE
    /// { r, s }` for ECDSA, and the modulus-width RSA signature for
    /// RSA.
    ///
    /// Same PIN / NFC / connection plumbing as ``signWithPIV`` —
    /// duplicated rather than refactored to avoid risk to the
    /// established SSH-agent path. If a bug surfaces in one, fix it
    /// in both.
    func signWithPIVPrehashed(
        serialNumber: UInt32,
        slot: PIVSlot,
        algorithm: YubiKeyAlgorithm,
        pinPolicy: YubiKeyPINPolicy?,
        digest: Data,
        hashAlgorithm: GPGHashAlgorithm
    ) async throws -> Data {
        try await acquireSigningLock(serial: serialNumber)
        defer { releaseSigningLock() }
        try checkStillWanted()

        let willUseNFC = await connectionManager.willUseNFC()
        try scopePINState(to: serialNumber)
        let expectedPINUse = pinPolicy?.resolved(for: slot, onFIPSKey: isStrictFIPSKey(serialNumber))
        let needsPINPrompt = needsPIN(for: expectedPINUse)
        if willUseNFC && needsPINPrompt {
            await endInheritedNFCSession()
            pinMemory.enter(
                try await connectionManager.requestPIN(serial: serialNumber, slot: slot), for: expectedPINUse
            )
        }

        let opened = try await openSlot(serial: serialNumber, slot: slot, expected: expectedPINUse)
        let session = opened.session
        let connectionID = opened.connectionID
        let connectionMethod: YubiKeyConnectionMethod? = opened.method
        let pivSlot = slot.toYubiKitSlot
        let pinUse = opened.pinUse

        if pinUse.requiresPIN {
            do {
                if connectionMethod == .nfc {
                    if pinVerifiedNFCConnection != connectionID || pinUse.verifiesEachUse {
                        if let pin = pinMemory.pin(for: pinUse) {
                            try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                            pinVerifiedNFCConnection = connectionID
                        } else {
                            throw YubiKeyError.pinRequired
                        }
                    }
                } else if !pinVerifiedForSession || pinUse.verifiesEachUse {
                    if let pin = pinMemory.pin(for: pinUse) {
                        try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                    } else {
                        try await verifyPIN(session: session, serial: serialNumber, slot: slot, pinUse: pinUse)
                    }
                    pinVerifiedForSession = true
                }
            } catch {
                if (error as? YubiKeyError)?.isSecurityError == true {
                    pinMemory.forget()
                    pinVerifiedForSession = false
                    pinVerifiedNFCConnection = nil
                }
                #if os(iOS) && !os(visionOS)
                if connectionMethod == .nfc {
                    await connectionManager.closeNFCSession(withError: "PIN verification failed")
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                } else if let method = connectionMethod {
                    // Wired: restore .connected so the next attempt reuses this
                    // still-open connection instead of opening a second SDK
                    // connection, which fails with "another connection in progress".
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #else
                if let method = connectionMethod {
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #endif
                throw error
            }
        }

        connectionManager.updateState(.signing)

        let signature: Data
        do {
            signature = try await performPrehashedSigningWithRetry(
                session: session,
                slot: slot,
                pinUse: pinUse,
                policyReported: opened.metadata != nil,
                serial: serialNumber,
                pivSlot: pivSlot,
                algorithm: algorithm,
                digest: digest,
                hashAlgorithm: hashAlgorithm,
                connectionMethod: connectionMethod,
                connectionID: connectionID
            )
        } catch {
            if let method = connectionMethod {
                #if os(iOS) && !os(visionOS)
                if method == .nfc {
                    await connectionManager.closeNFCSession(withError: "Signing failed")
                    connectionManager.updateState(.disconnected)
                } else {
                    restoreConnectedState(method: method)
                }
                #else
                restoreConnectedState(method: method)
                #endif
            }
            throw error
        }

        if let method = connectionMethod {
            #if os(iOS) && !os(visionOS)
            if method == .nfc {
                if hasQueuedOperations {
                    restoreConnectedState(method: method)
                } else {
                    await connectionManager.closeNFCSessionImmediately()
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                }
            } else {
                restoreConnectedState(method: method)
            }
            #else
            restoreConnectedState(method: method)
            #endif
        }

        return signature
    }

    // MARK: - PIV Decrypt (for GPG agent forwarding)

    /// Run the YubiKey's PIV decrypt instruction against an RSA slot.
    /// Mirrors ``signWithPIVPrehashed`` for connection / PIN / NFC
    /// plumbing — the only difference is the YubiKit primitive at the
    /// core. The card performs `c^d mod n` internally and strips
    /// PKCS#1 v1.5 EME padding; the returned bytes are the OpenPGP
    /// session-key wrapping that gpg consumes on the client side.
    func decryptWithPIV(
        serialNumber: UInt32,
        slot: PIVSlot,
        algorithm: YubiKeyAlgorithm,
        pinPolicy: YubiKeyPINPolicy?,
        ciphertext: Data
    ) async throws -> Data {
        try await acquireSigningLock(serial: serialNumber)
        defer { releaseSigningLock() }
        try checkStillWanted()

        let willUseNFC = await connectionManager.willUseNFC()
        try scopePINState(to: serialNumber)
        let expectedPINUse = pinPolicy?.resolved(for: slot, onFIPSKey: isStrictFIPSKey(serialNumber))
        let needsPINPrompt = needsPIN(for: expectedPINUse)
        if willUseNFC && needsPINPrompt {
            await endInheritedNFCSession()
            pinMemory.enter(
                try await connectionManager.requestPIN(serial: serialNumber, slot: slot), for: expectedPINUse
            )
        }

        let opened = try await openSlot(serial: serialNumber, slot: slot, expected: expectedPINUse)
        let session = opened.session
        let connectionID = opened.connectionID
        let connectionMethod: YubiKeyConnectionMethod? = opened.method
        let pivSlot = slot.toYubiKitSlot
        let pinUse = opened.pinUse

        if pinUse.requiresPIN {
            do {
                if connectionMethod == .nfc {
                    if pinVerifiedNFCConnection != connectionID || pinUse.verifiesEachUse {
                        if let pin = pinMemory.pin(for: pinUse) {
                            try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                            pinVerifiedNFCConnection = connectionID
                        } else {
                            throw YubiKeyError.pinRequired
                        }
                    }
                } else if !pinVerifiedForSession || pinUse.verifiesEachUse {
                    if let pin = pinMemory.pin(for: pinUse) {
                        try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                    } else {
                        try await verifyPIN(session: session, serial: serialNumber, slot: slot, pinUse: pinUse)
                    }
                    pinVerifiedForSession = true
                }
            } catch {
                if (error as? YubiKeyError)?.isSecurityError == true {
                    pinMemory.forget()
                    pinVerifiedForSession = false
                    pinVerifiedNFCConnection = nil
                }
                #if os(iOS) && !os(visionOS)
                if connectionMethod == .nfc {
                    await connectionManager.closeNFCSession(withError: "PIN verification failed")
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                } else if let method = connectionMethod {
                    // Wired: restore .connected so the next attempt reuses this
                    // still-open connection instead of opening a second SDK
                    // connection, which fails with "another connection in progress".
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #else
                if let method = connectionMethod {
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #endif
                throw error
            }
        }

        connectionManager.updateState(.signing)

        let plaintext: Data
        do {
            try checkStillWanted()
            switch algorithm {
            case .rsa2048, .rsa4096:
                plaintext = try await session.decrypt(
                    ciphertext,
                    in: pivSlot,
                    using: .pkcs1v15
                )
            case .ecdsaP256, .ecdsaP384, .ed25519, .mldsa44, .mldsa65, .mldsa87, .hybrid87, .hybrid44, .nativeHybrid44:
                throw YubiKeyError.signingFailed("Slot algorithm \(algorithm.rawValue) doesn't support PIV decrypt")
            }
        } catch {
            if let method = connectionMethod {
                #if os(iOS) && !os(visionOS)
                if method == .nfc {
                    await connectionManager.closeNFCSession(withError: "Decrypt failed")
                    connectionManager.updateState(.disconnected)
                } else {
                    restoreConnectedState(method: method)
                }
                #else
                restoreConnectedState(method: method)
                #endif
            }
            throw error
        }

        if let method = connectionMethod {
            #if os(iOS) && !os(visionOS)
            if method == .nfc {
                if hasQueuedOperations {
                    restoreConnectedState(method: method)
                } else {
                    await connectionManager.closeNFCSessionImmediately()
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                }
            } else {
                restoreConnectedState(method: method)
            }
            #else
            restoreConnectedState(method: method)
            #endif
        }

        return plaintext
    }

    /// Run the YubiKey's PIV ECDH (DERIVE) instruction against an EC
    /// slot. The card computes the shared secret `d·E` and returns
    /// its X coordinate. Caller applies the OpenPGP ECDH KDF + AES
    /// Key Unwrap to recover the session key.
    func deriveSharedSecretWithPIV(
        serialNumber: UInt32,
        slot: PIVSlot,
        algorithm: YubiKeyAlgorithm,
        pinPolicy: YubiKeyPINPolicy?,
        peerPublicKey: Data
    ) async throws -> Data {
        try await acquireSigningLock(serial: serialNumber)
        defer { releaseSigningLock() }
        try checkStillWanted()

        let willUseNFC = await connectionManager.willUseNFC()
        try scopePINState(to: serialNumber)
        let expectedPINUse = pinPolicy?.resolved(for: slot, onFIPSKey: isStrictFIPSKey(serialNumber))
        let needsPINPrompt = needsPIN(for: expectedPINUse)
        if willUseNFC && needsPINPrompt {
            await endInheritedNFCSession()
            pinMemory.enter(
                try await connectionManager.requestPIN(serial: serialNumber, slot: slot), for: expectedPINUse
            )
        }

        let opened = try await openSlot(serial: serialNumber, slot: slot, expected: expectedPINUse)
        let session = opened.session
        let connectionID = opened.connectionID
        let connectionMethod: YubiKeyConnectionMethod? = opened.method
        let pivSlot = slot.toYubiKitSlot
        let pinUse = opened.pinUse

        if pinUse.requiresPIN {
            do {
                if connectionMethod == .nfc {
                    if pinVerifiedNFCConnection != connectionID || pinUse.verifiesEachUse {
                        if let pin = pinMemory.pin(for: pinUse) {
                            try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                            pinVerifiedNFCConnection = connectionID
                        } else {
                            throw YubiKeyError.pinRequired
                        }
                    }
                } else if !pinVerifiedForSession || pinUse.verifiesEachUse {
                    if let pin = pinMemory.pin(for: pinUse) {
                        try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
                    } else {
                        try await verifyPIN(session: session, serial: serialNumber, slot: slot, pinUse: pinUse)
                    }
                    pinVerifiedForSession = true
                }
            } catch {
                if (error as? YubiKeyError)?.isSecurityError == true {
                    pinMemory.forget()
                    pinVerifiedForSession = false
                    pinVerifiedNFCConnection = nil
                }
                #if os(iOS) && !os(visionOS)
                if connectionMethod == .nfc {
                    await connectionManager.closeNFCSession(withError: "PIN verification failed")
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                } else if let method = connectionMethod {
                    // Wired: restore .connected so the next attempt reuses this
                    // still-open connection instead of opening a second SDK
                    // connection, which fails with "another connection in progress".
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #else
                if let method = connectionMethod {
                    restoreConnectedState(method: method)
                } else {
                    connectionManager.disconnect()
                }
                #endif
                throw error
            }
        }

        connectionManager.updateState(.signing)

        let shared: Data
        do {
            try checkStillWanted()
            switch algorithm {
            case .ecdsaP256:
                guard let pub = EC.PublicKey(x963: peerPublicKey, curve: .secp256r1) else {
                    throw YubiKeyError.signingFailed("Failed to parse P-256 peer public key")
                }
                shared = try await session.deriveSharedSecret(in: pivSlot, with: pub)
            case .ecdsaP384:
                guard let pub = EC.PublicKey(x963: peerPublicKey, curve: .secp384r1) else {
                    throw YubiKeyError.signingFailed("Failed to parse P-384 peer public key")
                }
                shared = try await session.deriveSharedSecret(in: pivSlot, with: pub)
            case .rsa2048, .rsa4096, .ed25519, .mldsa44, .mldsa65, .mldsa87, .hybrid87, .hybrid44, .nativeHybrid44:
                throw YubiKeyError.signingFailed("ECDH not applicable for \(algorithm.rawValue)")
            }
        } catch {
            if let method = connectionMethod {
                #if os(iOS) && !os(visionOS)
                if method == .nfc {
                    await connectionManager.closeNFCSession(withError: "ECDH failed")
                    connectionManager.updateState(.disconnected)
                } else {
                    restoreConnectedState(method: method)
                }
                #else
                restoreConnectedState(method: method)
                #endif
            }
            throw error
        }

        if let method = connectionMethod {
            #if os(iOS) && !os(visionOS)
            if method == .nfc {
                if hasQueuedOperations {
                    restoreConnectedState(method: method)
                } else {
                    await connectionManager.closeNFCSessionImmediately()
                    connectionManager.updateState(.disconnected)
                    pinVerifiedNFCConnection = nil
                }
            } else {
                restoreConnectedState(method: method)
            }
            #else
            restoreConnectedState(method: method)
            #endif
        }

        return shared
    }

    private func performPrehashedSigningWithRetry(
        session: PIVSession,
        slot: PIVSlot,
        pinUse: YubiKeyPINPolicy?,
        policyReported: Bool,
        serial: UInt32,
        pivSlot: PIV.Slot,
        algorithm: YubiKeyAlgorithm,
        digest: Data,
        hashAlgorithm: GPGHashAlgorithm,
        connectionMethod: YubiKeyConnectionMethod?,
        connectionID: Int
    ) async throws -> Data {
        do {
            return try await performPrehashedSigning(
                session: session, slot: pivSlot, algorithm: algorithm,
                digest: digest, hashAlgorithm: hashAlgorithm
            )
        } catch let error as YubiKeyError where error.isSecurityError {
            pinVerifiedForSession = false
            pinVerifiedNFCConnection = nil
            let retrySession = try await reverifyForRetry(
                session: session, slot: slot, serial: serial, pinUse: pinUse,
                policyReported: policyReported, method: connectionMethod, connectionID: connectionID
            )
            return try await performPrehashedSigning(
                session: retrySession, slot: pivSlot, algorithm: algorithm,
                digest: digest, hashAlgorithm: hashAlgorithm
            )
        }
    }

    /// Dispatch a precomputed-digest sign through the right YubiKit
    /// primitive per key algorithm:
    /// * RSA: pre-build the PKCS#1 v1.5 EMSA block (`0x00 0x01 PS 0x00
    ///   DigestInfo digest`) sized to the modulus byte length, then
    ///   feed it through ``.raw`` so the YubiKey performs only the
    ///   modular exponentiation. This is what we'd get if we asked
    ///   YubiKit's `.pkcs1v15` path to skip its internal hashing —
    ///   but that's not a configurable option, so we do the encoding
    ///   ourselves.
    /// * ECDSA: ``.prehashed(...)`` is YubiKit's native
    ///   precomputed-digest path. The returned bytes are the DER
    ///   `SEQUENCE { r, s }` — gpg expects raw r/s pairs in the
    ///   `sig-val` S-expression, so the caller parses the DER.
    /// * Ed25519: pass the digest as the "message"; Ed25519 hashes it
    ///   internally with SHA-512 as part of the EdDSA spec, exactly
    ///   what gpg-agent does.
    private func performPrehashedSigning(
        session: PIVSession,
        slot: PIV.Slot,
        algorithm: YubiKeyAlgorithm,
        digest: Data,
        hashAlgorithm: GPGHashAlgorithm
    ) async throws -> Data {
        // Covers the first attempt and the retry.
        try checkStillWanted()

        // Build any pre-padded data outside the typed-throws block so
        // the catch only sees PIVSessionError (the only error
        // YubiKeyError.from can downcast).
        let prepared: Data
        let pivKeyType: PIV.KeyType
        let pivAlgorithm: PIVAlgorithmDispatch
        switch algorithm {
        case .rsa2048, .rsa4096:
            let keysize: RSA.KeySize = (algorithm == .rsa2048) ? .bits2048 : .bits4096
            do {
                prepared = try Self.buildPKCS1v15Block(
                    digest: digest,
                    hashAlgorithm: hashAlgorithm,
                    modulusByteLength: keysize.byteCount
                )
            } catch {
                throw YubiKeyError.signingFailed(error.localizedDescription)
            }
            pivKeyType = .rsa(keysize)
            pivAlgorithm = .rsaRaw
        case .ecdsaP256:
            prepared = digest
            pivKeyType = .ec(.secp256r1)
            pivAlgorithm = .ecPrehashedSHA256
        case .ecdsaP384:
            prepared = digest
            pivKeyType = .ec(.secp384r1)
            pivAlgorithm = .ecPrehashedSHA384
        case .ed25519:
            prepared = digest
            pivKeyType = .ed25519
            pivAlgorithm = .ed25519
        case .mldsa44, .mldsa65, .mldsa87, .hybrid87, .hybrid44, .nativeHybrid44:
            // Pure ML-DSA signs the message itself; there is no prehashed form.
            throw YubiKeyError.unsupportedFeature("ML-DSA keys cannot sign OpenPGP digests")
        }

        do {
            switch pivAlgorithm {
            case .rsaRaw:
                guard case .rsa(let keysize) = pivKeyType else { fatalError("dispatch mismatch") }
                return try await session.sign(prepared, in: slot, keyType: .rsa(keysize), using: .raw)
            case .ecPrehashedSHA256:
                return try await session.sign(prepared, in: slot, keyType: .ec(.secp256r1), using: .prehashed(.sha256))
            case .ecPrehashedSHA384:
                return try await session.sign(prepared, in: slot, keyType: .ec(.secp384r1), using: .prehashed(.sha384))
            case .ed25519:
                return try await session.sign(prepared, in: slot, keyType: .ed25519)
            }
        } catch {
            throw YubiKeyError.from(error)
        }
    }

    /// Compact dispatch tag for ``performPrehashedSigning``. The set
    /// of YubiKit primitives we route to is small enough that the
    /// switch-on-enum is clearer than nested key-type checks.
    private enum PIVAlgorithmDispatch {
        case rsaRaw
        case ecPrehashedSHA256
        case ecPrehashedSHA384
        case ed25519
    }

    /// Build the EMSA-PKCS1-v1_5 encoded message for a signing op:
    ///   `0x00 || 0x01 || PS(0xFF, ≥8 bytes) || 0x00 || T`
    /// where `T` is the DER DigestInfo for the requested hash followed
    /// by the digest bytes. Throws if there isn't room for a valid
    /// minimum-length PS (i.e., modulus too small for the hash).
    static func buildPKCS1v15Block(
        digest: Data,
        hashAlgorithm: GPGHashAlgorithm,
        modulusByteLength: Int
    ) throws -> Data {
        let digestInfoPrefix: [UInt8]
        let expectedLen: Int
        switch hashAlgorithm {
        case .sha1:
            digestInfoPrefix = [0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x05, 0x00, 0x04, 0x14]
            expectedLen = 20
        case .sha224:
            digestInfoPrefix = [0x30, 0x2D, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x04, 0x05, 0x00, 0x04, 0x1C]
            expectedLen = 28
        case .sha256:
            digestInfoPrefix = [0x30, 0x31, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]
            expectedLen = 32
        case .sha384:
            digestInfoPrefix = [0x30, 0x41, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02, 0x05, 0x00, 0x04, 0x30]
            expectedLen = 48
        case .sha512:
            digestInfoPrefix = [0x30, 0x51, 0x30, 0x0D, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03, 0x05, 0x00, 0x04, 0x40]
            expectedLen = 64
        case .unknown(let id):
            throw NSError(domain: "YubiKeySigner", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unsupported PKCS#1 hash id \(id)"])
        }
        guard digest.count == expectedLen else {
            throw NSError(domain: "YubiKeySigner", code: -1, userInfo: [NSLocalizedDescriptionKey: "PKCS#1 digest length mismatch"])
        }

        let t = digestInfoPrefix + Array(digest)
        // PS length = modulusByteLength - 3 - t.count; must be ≥ 8.
        let psLength = modulusByteLength - 3 - t.count
        guard psLength >= 8 else {
            throw NSError(domain: "YubiKeySigner", code: -1, userInfo: [NSLocalizedDescriptionKey: "RSA modulus too small for PKCS#1 v1.5 padding with this hash"])
        }

        var em = Data()
        em.append(0x00)
        em.append(0x01)
        em.append(contentsOf: Array(repeating: UInt8(0xFF), count: psLength))
        em.append(0x00)
        em.append(contentsOf: t)
        return em
    }

    /// Perform signing with automatic retry on security errors
    ///
    /// PIV sessions are transient - each session requires its own PIN verification.
    /// If signing fails with 0x6982 (security condition not satisfied), this method
    /// will re-verify PIN and retry once.
    private func performSigningWithRetry(
        session: PIVSession,
        slot: PIVSlot,
        pinUse: YubiKeyPINPolicy?,
        policyReported: Bool,
        serial: UInt32,
        pivSlot: PIV.Slot,
        algorithm: YubiKeyAlgorithm,
        data: Data,
        flags: UInt32,
        connectionMethod: YubiKeyConnectionMethod?,
        connectionID: Int,
        touchPromptDelay: Duration?
    ) async throws -> Data {
        do {
            return try await withTouchPrompt(after: touchPromptDelay) {
                try await performSigning(session: session, slot: pivSlot, algorithm: algorithm, data: data, flags: flags)
            }
        } catch let error as YubiKeyError where error.isSecurityError {
            // Security error on first attempt - PIN verification may have expired
            // This happens when PIV session is recreated (new SSH connection)
            Self.logger.info("Signing failed with security error - re-verifying PIN and retrying")

            // Reset PIN state
            pinVerifiedForSession = false
            pinVerifiedNFCConnection = nil

            // Re-verify PIN
            let retrySession = try await reverifyForRetry(
                session: session, slot: slot, serial: serial, pinUse: pinUse,
                policyReported: policyReported, method: connectionMethod, connectionID: connectionID
            )
            // Retry signing once
            Self.logger.info("Retrying signing after PIN re-verification")
            // PIN re-verification hid the prompt; the retry arms its own.
            return try await withTouchPrompt(after: touchPromptDelay) {
                try await performSigning(session: retrySession, slot: pivSlot, algorithm: algorithm, data: data, flags: flags)
            }
        }
    }

    /// Run one signing attempt, showing the touch prompt once `delay` passes
    /// while it is still waiting. A nil delay never shows it.
    private func withTouchPrompt(
        after delay: Duration?,
        _ attempt: () async throws -> Data
    ) async throws -> Data {
        guard let delay else { return try await attempt() }
        let prompt = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            HardwareKeyActivityCoordinator.shared.update(phase: .touchRequired)
        }
        defer { prompt.cancel() }
        return try await attempt()
    }

    /// Perform the actual signing operation using new SDK APIs
    private func performSigning(
        session: PIVSession,
        slot: PIV.Slot,
        algorithm: YubiKeyAlgorithm,
        data: Data,
        flags: UInt32
    ) async throws -> Data {
        // Covers the first attempt and the retry. Kept outside the typed-throws block.
        try checkStillWanted()
        do {
            switch algorithm {
            case .rsa2048:
                let hashAlg: PIV.HashAlgorithm = (flags & 4 != 0) ? .sha512 : .sha256
                return try await session.sign(data, in: slot, keyType: .rsa(.bits2048), using: .pkcs1v15(hashAlg))
            case .rsa4096:
                let hashAlg: PIV.HashAlgorithm = (flags & 4 != 0) ? .sha512 : .sha256
                return try await session.sign(data, in: slot, keyType: .rsa(.bits4096), using: .pkcs1v15(hashAlg))
            case .ecdsaP256:
                return try await session.sign(data, in: slot, keyType: .ec(.secp256r1), using: .hash(.sha256))
            case .ecdsaP384:
                return try await session.sign(data, in: slot, keyType: .ec(.secp384r1), using: .hash(.sha384))
            case .ed25519:
                return try await session.sign(data, in: slot, keyType: .ed25519)
            case .hybrid44, .hybrid87, .nativeHybrid44:
                return try await PIVHybridKey.sign(session: session, slot: slot, algorithm: algorithm, data: data)
            // Pure ML-DSA with an empty context, as SSH specifies.
            case .mldsa44:
                return try await session.sign(data, in: slot, keyType: .mlDSA(.mlDSA44))
            case .mldsa65:
                return try await session.sign(data, in: slot, keyType: .mlDSA(.mlDSA65))
            case .mldsa87:
                return try await session.sign(data, in: slot, keyType: .mlDSA(.mlDSA87))
            }
        } catch let error as PIVSessionError {
            throw YubiKeyError.from(error)
        }
    }

    /// The YubiKey last read is this one and a FIPS key that defaults 9e to a PIN.
    private func isStrictFIPSKey(_ serial: UInt32) -> Bool {
        guard let device = connectionManager.lastReadDevice, device.serial == serial else { return false }
        return device.requiresPIVPIN
    }

    /// A verified session on the referenced YubiKey with the slot's policy read.
    private struct OpenedSlot {
        let session: PIVSession
        let connectionID: Int
        let method: YubiKeyConnectionMethod
        /// Nil on firmware before 5.3, which can't report it.
        let metadata: PIV.SlotMetadata?
        let pinUse: YubiKeyPINPolicy?
    }

    /// Connect, verify the YubiKey, and read the slot's PIN policy. If an NFC
    /// tap finds a PIN the saved policy didn't ask for, end the tap, ask for the
    /// PIN (the system sheet would cover the prompt), and connect once more.
    private func openSlot(
        serial: UInt32,
        slot: PIVSlot,
        expected saved: YubiKeyPINPolicy?,
        preferredMethod: YubiKeyConnectionMethod? = nil
    ) async throws -> OpenedSlot {
        var expected = saved
        var askedForPIN = false
        while true {
            try checkStillWanted()
            try await connectionManager.connect(preferredMethod: preferredMethod)
            let verified = try await verifiedSession(serial: serial)
            try checkStillWanted()
            let metadata = try? await verified.session.getMetadata(in: slot.toYubiKitSlot)
            let pinUse = recordedPINPolicy(metadata, expected: expected, serial: serial, slot: slot)
            if pinUse.verifiesEachUse, !expected.verifiesEachUse {
                pinMemory.stopKeepingEnteredPIN()
            }
            if verified.method == .nfc, pinUse.requiresPIN, pinMemory.pin(for: pinUse) == nil, !askedForPIN {
                askedForPIN = true
                // Stands if the next tap can't read the policy.
                expected = pinUse
                Self.logger.info("NFC: slot \(slot.rawValue) needs a PIN the saved policy didn't; asking before the next tap")
                await endInheritedNFCSession()
                connectionManager.updateState(.disconnected)
                pinMemory.enter(try await connectionManager.requestPIN(serial: serial, slot: slot), for: pinUse)
                continue
            }
            return OpenedSlot(
                session: verified.session,
                connectionID: verified.connectionID,
                method: verified.method,
                metadata: metadata,
                pinUse: pinUse
            )
        }
    }

    /// The PIN policy the slot reports (5.3+), which wins over the saved one: the
    /// slot may have been rewritten since. A mismatch is saved to every reference
    /// to the slot, so the next NFC sign asks for the PIN up front. Older
    /// firmware can't report it, so the saved policy stands.
    private func recordedPINPolicy(
        _ metadata: PIV.SlotMetadata?,
        expected: YubiKeyPINPolicy?,
        serial: UInt32,
        slot: PIVSlot
    ) -> YubiKeyPINPolicy? {
        guard let metadata else { return expected }
        let actual = YubiKeyPINPolicy(metadata.pinPolicy).resolved(for: slot, onFIPSKey: isStrictFIPSKey(serial))
        SSHKeyManager.shared.updateYubiKeyPolicies(
            serial: serial,
            slot: slot,
            pinPolicy: actual,
            touchPolicy: YubiKeyTouchPolicy(metadata.touchPolicy).resolved
        )
        if actual != expected {
            Self.logger.info("Slot \(slot.rawValue) reports PIN policy \(actual.rawValue), not the saved \(expected?.rawValue ?? "unknown")")
        }
        return actual
    }

    /// How long a wired sign waits before showing the touch prompt; nil never
    /// shows it. Cached touch and unknown policy (firmware before 5.3) fall
    /// back to treating a stalled sign as one waiting on a finger.
    private static func touchEscalationDelay(for policy: PIV.TouchPolicy?) -> Duration? {
        switch policy {
        case .never, .defaultPolicy: return nil
        case .always: return .zero
        case .cached, nil: return .milliseconds(900)
        }
    }

    private func restoreConnectedState(method: YubiKeyConnectionMethod) {
        connectionManager.restoreConnectedState(for: method)
    }

    // MARK: - PIN Handling

    private func reverifyForRetry(
        session: PIVSession, slot: PIVSlot, serial: UInt32, pinUse: YubiKeyPINPolicy?,
        policyReported: Bool, method: YubiKeyConnectionMethod?, connectionID: Int
    ) async throws -> PIVSession {
        var policy = pinUse
        if !policy.requiresPIN {
            guard !policyReported else { return session }
            // A refusal contradicts a saved "never" but can't establish "once".
            SSHKeyManager.shared.clearYubiKeyPINPolicy(serial: serial, slot: slot)
            policy = nil
        }
        if let pin = pinMemory.pin(for: policy) {
            try await verifyPINWithValue(session: session, pin: pin, pinUse: policy)
        } else if method == .nfc {
            // The NFC sheet covers the prompt. End the tap and bind both PIN
            // verification and the single signing retry to the new session.
            try checkStillWanted()
            await endInheritedNFCSession()
            connectionManager.updateState(.disconnected)
            try checkStillWanted()
            let pin = try await connectionManager.requestPIN(serial: serial, slot: slot)
            pinMemory.enter(pin, for: policy)
            let reopened = try await openSlot(
                serial: serial, slot: slot, expected: policy, preferredMethod: .nfc
            )
            if reopened.pinUse.requiresPIN {
                try await verifyPINWithValue(session: reopened.session, pin: pin, pinUse: reopened.pinUse)
                pinVerifiedNFCConnection = reopened.connectionID
            }
            connectionManager.updateState(.signing)
            return reopened.session
        } else {
            try await verifyPIN(session: session, serial: serial, slot: slot, pinUse: policy)
        }
        if method == .nfc {
            pinVerifiedNFCConnection = connectionID
        } else {
            pinVerifiedForSession = true
        }
        connectionManager.updateState(.signing)
        return session
    }

    /// Wired only: ask for the PIN, and again while a wrong one leaves attempts.
    private func verifyPIN(
        session: PIVSession, serial: UInt32, slot: PIVSlot, pinUse: YubiKeyPINPolicy?
    ) async throws {
        var attemptsRemaining: Int?
        while true {
            connectionManager.updateState(.authenticating)

            let pin = try await connectionManager.requestPIN(
                serial: serial, slot: slot, attemptsRemaining: attemptsRemaining
            )
            try checkStillWanted()

            pinMemory.enter(pin, for: pinUse)

            do {
                return try await verifyPINWithValue(session: session, pin: pin, pinUse: pinUse)
            } catch YubiKeyError.pinIncorrect(let remaining) where remaining > 0 {
                pinMemory.forget()
                attemptsRemaining = remaining
            }
        }
    }

    private func verifyPINWithValue(session: PIVSession, pin: String, pinUse: YubiKeyPINPolicy?) async throws {
        // Last point before the PIN leaves the app.
        try checkStillWanted()
        connectionManager.updateState(.authenticating)

        // PIV PINs are 1-8 bytes; the SDK traps on longer values. Clear the
        // cache so the next attempt re-prompts instead of re-failing.
        guard (1...8).contains(pin.utf8.count) else {
            pinMemory.forget()
            pinVerifiedForSession = false
            pinVerifiedNFCConnection = nil
            throw YubiKeyError.yubiKitError("PIN must be 6-8 characters")
        }

        do {
            let result = try await session.verifyPin(pin)
            switch result {
            case .success:
                // The YubiKey has it now; don't hold it through a touch.
                if pinUse.verifiesEachUse { pinMemory.dropEnteredPIN() }
                return
            case .fail(let retries):
                throw YubiKeyError.pinIncorrect(attemptsRemaining: retries)
            case .pinLocked:
                throw YubiKeyError.pinBlocked
            }
        } catch let error as PIVSessionError {
            throw YubiKeyError.from(error)
        }
    }

    // MARK: - PIN Management

    /// Change the YubiKey PIV PIN
    func changePIN(oldPIN: String, newPIN: String, expectedSerial: UInt32) async throws {
        // Queued with signing: both drive the same connection and PIN cache, and
        // a sign in flight must not have its connection taken or PIN state reset.
        // Like other Settings actions, a sign still waiting for a key gives way.
        guard await connectionManager.beginExclusiveUse(preemptingPendingConnect: true) else {
            throw CancellationError()
        }
        defer { releaseSigningLock() }
        try checkStillWanted()

        Self.logger.info("Initiating PIN change operation")

        // Connect to YubiKey
        try await connectionManager.connect()

        // The old PIN must only go to the YubiKey the user was shown.
        let (session, connectionMethod, _) = try await connectionManager.verifiedPIVSession(serial: expectedSerial)

        do {
            try await session.changePin(from: oldPIN, to: newPIN)

            Self.logger.info("PIN changed successfully")

            // Clear cached PIN since it changed
            pinMemory.forget()
            pinVerifiedForSession = false
            pinVerifiedNFCConnection = nil

            // Handle NFC session closure with success message
            #if os(iOS) && !os(visionOS)
            if connectionMethod == .nfc {
                await connectionManager.closeNFCSession(withMessage: "PIN changed successfully")
                connectionManager.updateState(.disconnected)
            }
            #endif

        } catch {
            // SDK uses typed throws(PIVSessionError)
            Self.logger.error("PIN change failed: \(error)")

            // Clear cached PIN on failure
            pinMemory.forget()
            pinVerifiedForSession = false
            pinVerifiedNFCConnection = nil

            // Handle NFC session closure with error
            #if os(iOS) && !os(visionOS)
            if connectionMethod == .nfc {
                await connectionManager.closeNFCSession(withError: "PIN change failed")
                connectionManager.updateState(.disconnected)
            }
            #endif
            throw YubiKeyError.from(error)
        }
    }

    // MARK: - Signature Formatting

    private func formatSSHSignature(
        _ rawSignature: Data,
        algorithm: YubiKeyAlgorithm,
        flags: UInt32
    ) throws -> ByteBuffer {
        var writer = SSHAgentWriter()
        switch algorithm {
        case .rsa2048, .rsa4096:
            writer.writeString((flags & 4 != 0) ? "rsa-sha2-512" : "rsa-sha2-256")
        default:
            writer.writeString(algorithm.sshKeyTypeString)
        }

        switch algorithm {
        case .ecdsaP256, .ecdsaP384:
            // Let Crypto validate the DER sequence and both integers for this curve.
            let raw: Data
            do {
                if algorithm == .ecdsaP256 {
                    raw = try P256.Signing.ECDSASignature(derRepresentation: rawSignature).rawRepresentation
                } else {
                    raw = try P384.Signing.ECDSASignature(derRepresentation: rawSignature).rawRepresentation
                }
            } catch {
                throw YubiKeyError.signingFailed("Invalid ECDSA signature")
            }

            writer.writeString(SSHAgentWriter.ecdsaSignature(fromRaw: raw))
        default:
            writer.writeString(rawSignature)
        }
        return ByteBuffer(bytes: writer.data)
    }
}
