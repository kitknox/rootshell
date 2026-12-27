import XCTest
import Citadel
import CryptoKit
import CryptoTokenKit
import Security
import Foundation
import YubiKit
import CMLDSA44

// Exercise the production certificate, sealed object and composite signature
// codecs. Only the private-key operation normally performed by PIV is simulated.
@MainActor
final class PIVHybridTests: XCTestCase {
    func testSigningRolesFollowHardwareLayout() {
        typealias Roles = YubiKeyAlgorithm.SigningRoles
        XCTAssertEqual(YubiKeyAlgorithm.hybrid87.signingRoles, Roles(hardware: "ECDSA P-384", software: "ML-DSA-87"))
        XCTAssertEqual(YubiKeyAlgorithm.hybrid44.signingRoles, Roles(hardware: "Ed25519", software: "ML-DSA-44"))
        XCTAssertEqual(YubiKeyAlgorithm.nativeHybrid44.signingRoles, Roles(hardware: "ML-DSA-44", software: "Ed25519"))
        XCTAssertEqual(YubiKeyAlgorithm.hybrid44.sshKeyTypeString, YubiKeyAlgorithm.nativeHybrid44.sshKeyTypeString)
        XCTAssertNotEqual(YubiKeyAlgorithm.hybrid44.selectionLabel, YubiKeyAlgorithm.nativeHybrid44.selectionLabel)
        XCTAssertNil(YubiKeyAlgorithm.mldsa44.signingRoles)
        XCTAssertNil(YubiKeyAlgorithm.ecdsaP384.signingRoles)
    }

    func testFirmwarePlansAndSlotMapping() throws {
        for slot in PIVSlot.allCases {
            XCTAssertEqual(PIVSlot.from(slot.toYubiKitSlot), slot)
        }
        for (version, expected) in [
            ("", [YubiKeyAlgorithm.ecdsaP384]),
            ("4.3.7", [.ecdsaP384]),
            ("5.4.2", [.ecdsaP384]),
            ("5.4.3", [.hybrid87, .ecdsaP384]),
            ("5.6.1", [.hybrid87, .ecdsaP384]),
            ("5.7.0", [.hybrid44, .hybrid87, .ecdsaP384]),
            ("6.0.0", [.nativeHybrid44, .ecdsaP384])
        ] {
            XCTAssertEqual(YubiKeyAlgorithm.recommendedSet(firmware: version).map(\.algorithm), expected)
        }
    }

    func testIrisKeyParsing() throws {
        let field = Data([0xc1, 32]) + Data(0..<32)
        let iris = Data([0xe1, 37, 0xc2, 1, 7]) + field
        let (fields, recovered) = try PIVHybridStorage.irisFields(iris)
        XCTAssertEqual(fields, iris.dropFirst(2))
        let wrappingKey = try XCTUnwrap(recovered)
        XCTAssertEqual(wrappingKey.withUnsafeBytes { Data($0) }, Data(0..<32))
        XCTAssertThrowsError(try PIVHybridStorage.irisFields(Data([0xe1, 68]) + field + field))
        XCTAssertThrowsError(try PIVHybridStorage.irisFields(Data([0xe1, 3, 0xc1, 1, 0])))
        XCTAssertThrowsError(try PIVHybridStorage.irisFields(Data([1, 2, 3])))
    }

    func testSealedStorage() throws {
        let wrappingKey = SymmetricKey(size: .bits256)
        let hardware = Data("slot key".utf8)
        let seed = Data(0..<32)
        let storage = PIVHybridStorage(slot: .retired1, spki: hardware)
        let object = try storage.seal(seed, key: wrappingKey)
        XCTAssertEqual(try storage.open(object, key: wrappingKey), seed)
        let removed = try storage.removingHybrid(from: object)
        XCTAssertTrue(removed.isEmpty)
        let foreign = Data([1, 65, 0, 0, 1, 99])
        let preserved = try storage.removingHybrid(from: object + foreign)
        XCTAssertEqual(preserved, PIVHybridStorage.magic + storage.binding + foreign)
        XCTAssertThrowsError(try storage.open(object.dropLast(), key: wrappingKey))
        let unrelated = PIVHybridStorage(slot: .retired1, spki: Data())
        XCTAssertThrowsError(try unrelated.open(object, key: wrappingKey))
        var corrupt = object
        corrupt[corrupt.count - 1] ^= 1
        XCTAssertThrowsError(try storage.open(corrupt, key: wrappingKey))
        let wrong = PIVHybridStorage(slot: .retired2, spki: hardware)
        XCTAssertThrowsError(try wrong.open(object, key: wrappingKey))
    }

    func testReplacementRejectsOtherRecordsBeforeChangingBinding() throws {
        let storage = PIVHybridStorage(slot: .retired1, spki: Data("old key".utf8))
        let object = try storage.seal(Data(0..<32), key: SymmetricKey(size: .bits256))
        let foreign = Data([1, 65, 0, 0, 1, 99])
        let header = PIVHybridStorage.magic + storage.binding
        XCTAssertNoThrow(try PIVHybridStorage.validateReplacement(object, slot: .retired1))
        XCTAssertThrowsError(try PIVHybridStorage.validateReplacement(header + foreign, slot: .retired1))
        XCTAssertThrowsError(try PIVHybridStorage.validateReplacement(object + foreign, slot: .retired1))
        XCTAssertThrowsError(try PIVHybridStorage.validateReplacement(object.dropLast(), slot: .retired1))
        var unknown = object
        unknown[header.count + 1 + PIVHybridStorage.name.count] = 2
        XCTAssertThrowsError(try PIVHybridStorage.validateReplacement(unknown, slot: .retired1))
        XCTAssertThrowsError(try storage.removingHybrid(from: unknown))
        XCTAssertNoThrow(try PIVHybridStorage.validateReplacement(unsealed(object), slot: .retired1))
    }

    /// The same record marked as plaintext, as written for a PIN policy of Never.
    private func unsealed(_ object: Data) -> Data {
        var object = object
        object[PIVHybridStorage.magic.count + 32 + 1 + PIVHybridStorage.name.count] = 0
        return object
    }

    private func delete(
        _ session: ReplacementSession, expected: X509Cert, cleanupOnly: Bool = false,
        authenticate: () async throws -> Void = {}
    ) async throws -> PIVDeletionResult {
        try await PIVHybridStorage.deleteKey(
            session: session, slot: .retired1, expectedSPKI: PIVHybridStorage.certificateSPKI(expected),
            expectedHybrid: try PIVHybridKey.parse(expected) != nil,
            cleanupOnly: cleanupOnly, authenticate: authenticate
        )
    }

    func testDeletionRejectsReplacementUnderOldOrNewCertificate() async throws {
        let (old, _, oldData) = try replacementFixture()
        let (new, _, newData) = try replacementFixture()
        let replacement = try XCTUnwrap(PIVHybridKey.parse(new)).hardware.spki
        for (cert, data) in [(old, oldData), (new, newData)] {
            let session = ReplacementSession(certificate: cert, data: data, liveSPKI: replacement)
            do {
                _ = try await delete(session, expected: old)
                XCTFail("Stale row must require rediscovery")
            } catch YubiKeyError.keyDeletionFailed {}
            let attempts = await session.deleteAttempts
            let remaining = await session.certificate
            let object = await session.data
            XCTAssertEqual(attempts, 0)
            XCTAssertEqual(remaining?.der, cert.der)
            XCTAssertEqual(object, data)
        }
    }

    func testCleanupRetryNeverDestroysAReimportedKey() async throws {
        let (cert, _, data) = try replacementFixture()
        let session = ReplacementSession(certificate: cert, data: data)
        do {
            _ = try await delete(session, expected: cert, cleanupOnly: true)
            XCTFail("Cleanup must refuse an occupied slot")
        } catch YubiKeyError.keyDeletionFailed {}
        let attempts = await session.deleteAttempts
        XCTAssertEqual(attempts, 0)
    }

    func testConfirmedDestructionWithIncompleteCleanupCanBeRetried() async throws {
        let (certificate, _, data) = try replacementFixture()
        for failure in [ReplacementSession.Failure.removeSeed, .removeCertificate] {
            let session = ReplacementSession(certificate: certificate, data: data, failure: failure)
            let result = try await delete(session, expected: certificate)
            guard case .cleanupRequired = result else { return XCTFail("Expected partial deletion") }
            let live = try await session.privateKeySPKI(in: .retired1)
            let remaining = await session.certificate
            let object = await session.data
            XCTAssertNil(live)
            XCTAssertEqual(remaining?.der, certificate.der)
            XCTAssertEqual(object, failure == .removeSeed ? data : Data())
            let retry = try await delete(session, expected: certificate, cleanupOnly: true)
            let attempts = await session.deleteAttempts
            let after = await session.certificate
            XCTAssertEqual(retry, .complete)
            XCTAssertEqual(attempts, 1)
            XCTAssertNil(after)
        }
    }

    func testDeletionKeepsCertificateUntilKeyAndSeedAreRemoved() async throws {
        let (certificate, storage, data) = try replacementFixture()
        let foreign = Data([1, 65, 0, 0, 1, 99])
        // Without a certificate, this is a retry after an interrupted deletion.
        for cert in [certificate, nil] {
            for (object, expected) in [
                (data, Data()), (unsealed(data), Data()),
                (data + foreign, PIVHybridStorage.magic + storage.binding + foreign)
            ] {
                let session = ReplacementSession(certificate: cert, data: object, liveSPKI: PIVHybridStorage.certificateSPKI(certificate))
                _ = try await delete(session, expected: certificate)
                let after = await session.data
                let remaining = await session.certificate
                let atWrite = await session.certificateAtObjectWrite
                let ids = await session.writtenIDs
                XCTAssertEqual(after, expected)
                XCTAssertEqual(ids, [storage.id])
                XCTAssertNil(remaining)
                XCTAssertEqual(atWrite?.der, cert?.der)
                let deleted = await session.deleteAttempts
                XCTAssertEqual(deleted, 1)
            }
        }
    }

    func testConventionalDeletionDestroysKeyAndLeavesOtherObjectsAlone() async throws {
        let (hybrid, _, data) = try replacementFixture()
        let key = try XCTUnwrap(PIVHybridKey.parse(hybrid))
        let certificate = X509Cert(der: PIVSSHCertificate.encode(hardware: key.hardware, yubikeyAgent: true))
        let session = ReplacementSession(certificate: certificate, data: data)
        _ = try await delete(session, expected: certificate)
        let keyPresent = try await session.privateKeySPKI(in: .retired1) != nil
        let remaining = await session.certificate
        let object = await session.data
        XCTAssertFalse(keyPresent)
        XCTAssertNil(remaining)
        XCTAssertEqual(object, data)
    }

    func testConventionalCleanupAfterLostCertificateReplyIgnoresSlotObjects() async throws {
        let (hybrid, _, sealed) = try replacementFixture()
        let key = try XCTUnwrap(PIVHybridKey.parse(hybrid))
        let certificate = X509Cert(der: PIVSSHCertificate.encode(hardware: key.hardware, yubikeyAgent: true))
        // A matching hybrid record and completely unrelated data are both off limits.
        for data in [sealed, Data("unrelated".utf8)] {
            let session = ReplacementSession(certificate: certificate, data: data, failure: .lostCertificateReply)
            let result = try await delete(session, expected: certificate)
            guard case .cleanupRequired = result else { return XCTFail("Expected a lost reply") }
            let remaining = await session.certificate
            XCTAssertNil(remaining)
            let retry = try await delete(session, expected: certificate, cleanupOnly: true)
            let attempts = await session.deleteAttempts
            let object = await session.data
            let reads = await session.objectReads
            let writes = await session.writtenIDs
            XCTAssertEqual(retry, .complete)
            XCTAssertEqual(attempts, 1)
            XCTAssertEqual(object, data)
            XCTAssertEqual(reads, 0)
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testOnlyUnsupportedFirmwarePermitsCertificateOnlyImport() async throws {
        let (cert, _, _) = try replacementFixture()
        let key = try XCTUnwrap(PIVHybridKey.parse(cert))
        var row = DiscoveredYubiKeyKey(
            yubiKeySerial: 1, slot: .retired1, algorithm: key.algorithm,
            publicKeyData: try key.publicBlob(), fingerprint: "fixture", hardwareSPKI: key.hardware.spki
        )
        await row.verifySlot(supportsMetadata: false, supportsDeletion: false, onFIPSKey: false) { _ in
            XCTFail("Unsupported firmware should not receive a metadata request")
            throw PIVSessionError.featureNotSupported(source: .here())
        }
        XCTAssertNoThrow(try row.validateForImport())
        XCTAssertNil(row.pinPolicy)
        XCTAssertNil(row.touchPolicy)

        let failures: [PIVSessionError] = [
            .connectionError(.connectionLost, source: .here()),
            .responseParseError("Invalid metadata", source: .here()),
            .featureNotSupported(source: .here())
        ]
        for failure in failures {
            row.applyMetadata(liveSPKI: key.hardware.spki, pin: .once, touch: .always)
            await row.verifySlot(supportsMetadata: true, supportsDeletion: true, onFIPSKey: false) { _ in
                throw failure
            }
            XCTAssertEqual(row.state, .unverified)
            XCTAssertNil(row.pinPolicy)
            XCTAssertNil(row.touchPolicy)
            XCTAssertThrowsError(try row.validateForImport())
            XCTAssertFalse(row.canConfirmRemoval(in: [row]))
        }
    }

    func testCleanupConfirmationIsBoundToThePresentedRowAndAction() throws {
        let (cert, _, _) = try replacementFixture()
        let key = try XCTUnwrap(PIVHybridKey.parse(cert))
        func candidate() throws -> DiscoveredYubiKeyKey {
            DiscoveredYubiKeyKey(
                yubiKeySerial: 1, slot: .retired1, algorithm: key.algorithm,
                publicKeyData: try key.publicBlob(), fingerprint: "fixture",
                hardwareSPKI: key.hardware.spki, state: .needsCleanup
            )
        }
        let presented = try candidate()
        XCTAssertThrowsError(try presented.validateForImport())
        XCTAssertTrue(presented.canConfirmRemoval(in: [presented]))
        XCTAssertFalse(presented.canConfirmRemoval(in: []))
        let rescanned = try candidate()
        XCTAssertFalse(presented.canConfirmRemoval(in: [rescanned]))
        var changed = presented
        changed.state = .available
        XCTAssertFalse(presented.canConfirmRemoval(in: [changed]))
        XCTAssertFalse(changed.canConfirmRemoval(in: [presented]))
    }

    func testDiscoveryRejectsReplacementPoliciesAndImportUnderStaleCertificate() throws {
        let (old, _, _) = try replacementFixture()
        let (replacement, _, _) = try replacementFixture()
        let key = try XCTUnwrap(PIVHybridKey.parse(old))
        let live = try XCTUnwrap(PIVHybridKey.parse(replacement)).hardware.spki
        var row = DiscoveredYubiKeyKey(
            yubiKeySerial: 1, slot: .retired1, algorithm: key.algorithm,
            publicKeyData: try key.publicBlob(), fingerprint: "fixture",
            hardwareSPKI: PIVHybridStorage.certificateSPKI(old)
        )
        // Before checking the firmware and live slot, a certificate alone is insufficient.
        XCTAssertThrowsError(try row.validateForImport())
        XCTAssertNil(row.pinPolicy)
        row.applyMetadata(liveSPKI: key.hardware.spki, pin: .always, touch: .always)
        XCTAssertEqual(row.state, .available)
        XCTAssertEqual(row.pinPolicy, .always)
        XCTAssertEqual(row.touchPolicy, .always)
        row.applyMetadata(liveSPKI: live, pin: .once, touch: .never)
        XCTAssertEqual(row.state, .inconsistent)
        XCTAssertNil(row.pinPolicy)
        XCTAssertNil(row.touchPolicy)
        XCTAssertThrowsError(try row.validateForImport())
    }

    func testUnconfirmedDeletionLeavesCertificateAndSeedForRetry() async throws {
        let (certificate, _, data) = try replacementFixture()
        for failure in [ReplacementSession.Failure.unsupported, .delete, .stillPresent, .verification] {
            let session = ReplacementSession(certificate: certificate, data: data, failure: failure)
            do {
                _ = try await delete(session, expected: certificate) {
                    XCTAssertNotEqual(failure, .unsupported)
                }
                XCTFail("Expected deletion to fail for \(failure)")
            } catch YubiKeyError.keyDeletionFailed {}
            let remaining = await session.certificate
            let object = await session.data
            let attempts = await session.deleteAttempts
            XCTAssertEqual(remaining?.der, certificate.der)
            XCTAssertEqual(object, data)
            XCTAssertEqual(attempts, failure == .unsupported ? 0 : 1)

            // A lost reply after destruction must not require a second deletion.
            if failure == .verification {
                _ = try await delete(session, expected: certificate)
                let afterRetry = await session.certificate
                let totalAttempts = await session.deleteAttempts
                XCTAssertNil(afterRetry)
                XCTAssertEqual(totalAttempts, 1)
            }
        }
    }

    func testDeletionValidatesBeforeChangingAnything() async throws {
        let (certificate, _, data) = try replacementFixture()
        let session = ReplacementSession(certificate: certificate, data: data.dropLast())
        do {
            _ = try await delete(session, expected: certificate)
            XCTFail("Expected a malformed object error")
        } catch YubiKeyError.keyConversionFailed {}
        let remaining = await session.certificate
        let ids = await session.writtenIDs
        let attempts = await session.deleteAttempts
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(remaining?.der, certificate.der)
        XCTAssertTrue(ids.isEmpty)
    }

    func testDeletionRetryPreservesOtherEntriesAndStillValidatesObject() throws {
        let storage = PIVHybridStorage(slot: .retired1, spki: Data("slot key".utf8))
        let object = try storage.seal(Data(0..<32), key: SymmetricKey(size: .bits256))
        let foreign = Data([1, 65, 0, 0, 1, 99])
        let remaining = try storage.removingHybrid(from: object + foreign)
        XCTAssertEqual(try storage.removingHybrid(from: remaining), remaining)
        XCTAssertThrowsError(try storage.removingHybrid(from: remaining.dropLast()))
        XCTAssertThrowsError(try storage.removingHybrid(from: remaining + foreign))
        let wrongKey = PIVHybridStorage(slot: .retired1, spki: Data("other key".utf8))
        XCTAssertThrowsError(try wrongKey.removingHybrid(from: remaining))
    }

    func testCardAuthenticationPINPolicyUsesDeviceDefault() {
        let slot = PIVSlot.cardAuthentication
        let policy = YubiKeyPINPolicy.slotDefault
        XCTAssertEqual(policy.resolved(for: slot, onFIPSKey: true), .once)
        XCTAssertTrue(policy.resolved(for: slot, onFIPSKey: true).requiresPIN)
        XCTAssertFalse(policy.resolved(for: slot, onFIPSKey: false).requiresPIN)
        XCTAssertFalse(YubiKeyPINPolicy.never.resolved(for: slot, onFIPSKey: true).requiresPIN)
        XCTAssertEqual(YubiKeyPINPolicy.always.resolved(for: slot, onFIPSKey: true), .always)
    }

    func testUnknownPINPolicyRequiresFreshEntryEvenAfterSessionVerification() {
        let unknown: YubiKeyPINPolicy? = nil
        XCTAssertTrue(unknown.requiresPIN)
        XCTAssertTrue(unknown.verifiesEachUse)
        var memory = PIVPINMemory()
        memory.enter("123456", for: .once)
        memory.dropEnteredPIN()
        XCTAssertNil(memory.pin(for: unknown))
        memory.enter("654321", for: unknown)
        XCTAssertEqual(memory.pin(for: unknown), "654321")
        memory.dropEnteredPIN()
        XCTAssertNil(memory.pin(for: unknown))
        XCTAssertEqual(memory.pin(for: .once), "123456")
    }

    func testSoftwareCleanupFailureAndRetryTargetOnlyOriginalKey() {
        let original = UUID()
        let result = YubiKeyImportSoftwareCopy.delete(keyID: original) { id in
            XCTAssertEqual(id, original)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))
        }
        guard case let .deletionFailed(keyID, message) = result else {
            return XCTFail("Expected a retryable Keychain failure")
        }
        XCTAssertFalse(message.isEmpty)
        var deleted: [UUID] = []
        let retry = YubiKeyImportSoftwareCopy.delete(keyID: keyID) { deleted.append($0) }
        XCTAssertEqual(retry, .deleted)
        XCTAssertEqual(deleted, [original])
    }

    func testEveryUsePINIsNotKept() {
        for policy in [YubiKeyPINPolicy.always, .matchAlways] {
            var memory = PIVPINMemory()
            memory.enter("123456", for: policy)
            XCTAssertEqual(memory.pin(for: policy), "123456")
            memory.dropEnteredPIN()
            XCTAssertNil(memory.pin(for: policy))
            XCTAssertNil(memory.pin(for: .once))
        }
    }

    func testOncePINIsKeptButNotUsedForEveryUseSlot() {
        var memory = PIVPINMemory()
        memory.enter("123456", for: .once)
        memory.dropEnteredPIN()
        XCTAssertEqual(memory.pin(for: .once), "123456")
        XCTAssertNil(memory.pin(for: .always))

        // Using the every-use slot leaves the other slot's PIN in place.
        memory.enter("123456", for: .always)
        memory.dropEnteredPIN()
        XCTAssertNil(memory.pin(for: .always))
        XCTAssertEqual(memory.pin(for: .once), "123456")

        memory.forget()
        XCTAssertNil(memory.pin(for: .once))
    }

    func testPINTypedUnderStalePolicyIsNotKept() {
        var memory = PIVPINMemory()
        memory.enter("123456", for: .once)
        memory.stopKeepingEnteredPIN()
        XCTAssertEqual(memory.pin(for: .always), "123456")
        memory.dropEnteredPIN()
        XCTAssertNil(memory.pin(for: .once))
        XCTAssertNil(memory.pin(for: .always))
    }

    private func replacementFixture() throws -> (X509Cert, PIVHybridStorage, Data) {
        let hardware = try XCTUnwrap(Ed25519.PublicKey(keyData: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
        let seed = Data(0..<32)
        let hybrid = PIVHybridKey(algorithm: .hybrid44, hardware: .ed25519(hardware),
                                  stored: try PIVHybridKey.derive(.hybrid44, seed: seed))
        let storage = PIVHybridStorage(slot: .retired1, spki: hardware.spki)
        let data = try storage.seal(hybrid.pkcs8(seed: seed), key: SymmetricKey(size: .bits256))
        return (X509Cert(der: hybrid.certificate()), storage, data)
    }

    func testConventionalReplacementRetiresOnlyTheOldHybridEntry() async throws {
        let (certificate, storage, data) = try replacementFixture()
        let foreign = Data([1, 65, 0, 0, 1, 99])
        for extra in [Data(), foreign] {
            let session = ReplacementSession(certificate: certificate, data: data + extra)
            let result = try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                let before = await session.data
                let current = await session.certificate
                XCTAssertEqual(before, data + extra)
                XCTAssertNotNil(current)
                return 42
            }
            XCTAssertEqual(result, 42)
            let atWrite = await session.certificateAtObjectWrite
            XCTAssertNil(atWrite)
            let after = await session.data
            let ids = await session.writtenIDs
            XCTAssertEqual(ids, [storage.id])
            XCTAssertEqual(after, extra.isEmpty ? Data() : PIVHybridStorage.magic + storage.binding + extra)
        }
    }

    func testInterruptedProvisioningRecoversWithoutCertificate() async throws {
        let (_, storage, data) = try replacementFixture()
        let foreign = Data([1, 65, 0, 0, 1, 99])
        let unrelated = PIVHybridStorage.magic + storage.binding + foreign
        for (initial, expected) in [(data, Data()), (data + foreign, unrelated), (unrelated, unrelated)] {
            let session = ReplacementSession(certificate: nil, data: initial)
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                let before = await session.data
                XCTAssertEqual(before, initial)
            }
            let after = await session.data
            let ids = await session.writtenIDs
            XCTAssertEqual(after, expected)
            XCTAssertEqual(ids, initial == expected ? [] : [storage.id])
        }
    }

    func testProvisioningClearsOldCertificateBeforePublishingNewSeed() async throws {
        let (old, _, previous) = try replacementFixture()
        let (_, storage, sealed) = try replacementFixture()
        let session = ReplacementSession(certificate: old, data: previous)
        try await storage.storeSealed(sealed, in: .retired1, session: session)
        let certificate = await session.certificateAtObjectWrite
        let data = await session.data
        XCTAssertNil(certificate)
        XCTAssertEqual(data, sealed)
    }

    func testInterruptedProvisioningOverOccupiedSlotPreservesOtherRecords() async throws {
        let (old, _, _) = try replacementFixture()
        let previous = try XCTUnwrap(PIVHybridKey.parse(old))
        let conventional = X509Cert(der: PIVSSHCertificate.encode(hardware: previous.hardware, yubikeyAgent: true))
        let (new, storage, data) = try replacementFixture()
        let live = try XCTUnwrap(PIVHybridKey.parse(new)).hardware.spki
        let foreign = Data([1, 65, 0, 0, 1, 99])
        for certificate in [conventional, old] {
            let session = ReplacementSession(certificate: certificate, data: data + foreign, liveSPKI: live)
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                let before = await session.data
                XCTAssertEqual(before, data + foreign)
            }
            let after = await session.data
            let ids = await session.writtenIDs
            XCTAssertEqual(after, PIVHybridStorage.magic + storage.binding + foreign)
            XCTAssertEqual(ids, [storage.id])
        }
    }

    func testRetryAfterDisconnectDuringStaleCertificateRecovery() async throws {
        let (old, _, _) = try replacementFixture()
        let (new, _, data) = try replacementFixture()
        let live = try XCTUnwrap(PIVHybridKey.parse(new)).hardware.spki
        let session = ReplacementSession(certificate: old, data: data, liveSPKI: live)
        do {
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                throw CancellationError()
            }
            XCTFail("Expected interruption")
        } catch is CancellationError {}
        let certificate = await session.certificate
        let preserved = await session.data
        XCTAssertNil(certificate)
        XCTAssertEqual(preserved, data)
        try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {}
        let recovered = await session.data
        XCTAssertTrue(recovered.isEmpty)
    }

    func testConflictingLiveSlotBindingStopsRecoveryBeforeWrite() async throws {
        let (old, _, _) = try replacementFixture()
        let (_, _, data) = try replacementFixture()
        let live = try XCTUnwrap(PIVHybridKey.parse(old)).hardware.spki
        let session = ReplacementSession(certificate: old, data: data, liveSPKI: live)
        do {
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                XCTFail("The slot key does not match the sealed record")
            }
            XCTFail("Expected a binding error")
        } catch YubiKeyError.keyConversionFailed {}
        let certificate = await session.certificate
        let ids = await session.writtenIDs
        XCTAssertEqual(certificate?.der, old.der)
        XCTAssertTrue(ids.isEmpty)
    }

    func testInterruptedProvisioningRejectsMalformedObject() async throws {
        let (_, _, data) = try replacementFixture()
        let session = ReplacementSession(certificate: nil, data: data.dropLast())
        do {
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                XCTFail("Malformed data must stop replacement before the slot write")
            }
            XCTFail("Expected a malformed object error")
        } catch YubiKeyError.keyConversionFailed {}
        let ids = await session.writtenIDs
        XCTAssertTrue(ids.isEmpty)
    }

    func testFailedConventionalWriteLeavesOldHybridUsable() async throws {
        let (certificate, _, data) = try replacementFixture()
        let session = ReplacementSession(certificate: certificate, data: data)
        do {
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                throw CancellationError()
            }
            XCTFail("Expected the hardware write error")
        } catch is CancellationError {}
        let ids = await session.writtenIDs
        XCTAssertTrue(ids.isEmpty)
        let after = await session.data
        let remaining = await session.certificate
        XCTAssertEqual(after, data)
        XCTAssertEqual(remaining?.der, certificate.der)
    }

    func testConventionalReplacementRejectsWrongBindingBeforeWrite() async throws {
        let (certificate, _, data) = try replacementFixture()
        var mismatched = data
        mismatched[PIVHybridStorage.magic.count] ^= 1
        let session = ReplacementSession(certificate: certificate, data: mismatched)
        do {
            try await PIVHybridStorage.replaceWithConventionalKey(session: session, slot: .retired1) {
                XCTFail("Must validate the binding before writing the hardware slot")
            }
            XCTFail("Expected a binding error")
        } catch YubiKeyError.keyConversionFailed {}
        let ids = await session.writtenIDs
        XCTAssertTrue(ids.isEmpty)
    }

    func testPIVPINCharacterAndUTF8Limits() {
        for pin in ["", "12345", "123456789", "ééééé", "12345😀"] {
            XCTAssertFalse(PIVPIN.isValid(pin))
        }
        for pin in ["123456", "12345678", "1234éé"] {
            XCTAssertTrue(PIVPIN.isValid(pin))
        }
    }

    func testCancellingGenerationFinishesOnlyTheCurrentSlot() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        var finished: [PIVSlot] = []
        let operation = Task { @MainActor in
            defer { signal.finish() }
            return try await YubiKeyWriteTarget.writeEach(
                serial: 42, entries: YubiKeyAlgorithm.recommendedSet(firmware: "5.7.0")
            ) { target, _ in
                XCTAssertEqual(target.serial, 42)
                signal.yield(())
                for await _ in resume { break }
                try Task.checkCancellation()
                finished.append(target.slot)
            }
        }
        for await _ in started { break }
        operation.cancel()
        release.finish()
        do {
            _ = try await operation.value
            XCTFail("Cancelled generation should stop before the second slot")
        } catch is CancellationError {}
        XCTAssertEqual(finished, [.retired1])
    }

    private func issuer(of certificate: Data) throws -> Data {
        let root = try XCTUnwrap(TKBERTLVRecord(from: certificate))
        let tbs = try XCTUnwrap(TKBERTLVRecord.sequenceOfRecords(from: root.value)?.first)
        let fields = try XCTUnwrap(TKBERTLVRecord.sequenceOfRecords(from: tbs.value))
        return try XCTUnwrap(fields.dropFirst(3).first).data
    }

    func testAgentCompatibilityForRetiredSlotsAndClassicalFallback() throws {
        for slot in PIVSlot.allCases {
            let retired = (0x82...0x95).contains(slot.toYubiKitSlot.rawValue)
            XCTAssertEqual(slot.supportsAgentIssuer(for: .hybrid87), retired)
            XCTAssertEqual(slot.supportsAgentIssuer(for: .ecdsaP384), retired)
            XCTAssertEqual(slot.supportsAgentIssuer(for: .ed25519), retired)
            XCTAssertFalse(slot.supportsAgentIssuer(for: .mldsa44))
        }
        let point = P384.Signing.PrivateKey().publicKey.x963Representation
        let hardware = try XCTUnwrap(EC.PublicKey(x963: point, curve: .secp384r1))
        let der = PIVSSHCertificate.encode(hardware: .ec(hardware), yubikeyAgent: true)
        XCTAssertNotNil(try issuer(of: der).range(of: Data("yubikey-agent".utf8)))
        XCTAssertNil(try PIVHybridKey.parse(X509Cert(der: der)))
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        let key = try XCTUnwrap(SecCertificateCopyKey(certificate))
        XCTAssertEqual(SecKeyCopyExternalRepresentation(key, nil) as Data?, point)
    }

    func testCompositeSignaturesAndDiscovery() throws {
        let seed = Data(0..<32)
        let data = Data("SSH user authentication".utf8)
        let p384 = P384.Signing.PrivateKey()
        let ed = Curve25519.Signing.PrivateKey()
        let pqSeed = Data(32..<64)
        let pq = try PIVHybridKey.derive(.hybrid44, seed: pqSeed)
        let ecPublic = try XCTUnwrap(EC.PublicKey(x963: p384.publicKey.x963Representation, curve: .secp384r1))
        let edPublic = try XCTUnwrap(Ed25519.PublicKey(keyData: ed.publicKey.rawRepresentation))
        let pqPublic = try XCTUnwrap(YubiKit.MLDSA.PublicKey(keyData: pq, parameterSet: .mlDSA44))
        let cases: [(YubiKeyAlgorithm, YubiKit.PublicKey)] = [
            (.hybrid87, .ec(ecPublic)),
            (.hybrid44, .ed25519(edPublic)),
            (.nativeHybrid44, .mlDSA(pqPublic))
        ]
        for (algorithm, hardware) in cases {
            let key = PIVHybridKey(algorithm: algorithm, hardware: hardware, stored: try PIVHybridKey.derive(algorithm, seed: seed))
            let cert = X509Cert(der: key.certificate())
            let blob = try key.publicBlob()
            let discovered = try PIVHybridKey.parse(cert)?.publicBlob()
            XCTAssertEqual(discovered, blob)
            let agent = key.certificate(yubikeyAgent: true)
            let organization = Data([6, 3, 0x55, 4, 10, 12, 13]) + Data("yubikey-agent".utf8)
            XCTAssertNil(try issuer(of: cert.der).range(of: organization))
            XCTAssertNotNil(try issuer(of: agent).range(of: organization))
            XCTAssertEqual(try PIVHybridKey.parse(X509Cert(der: agent))?.publicBlob(), blob)
            XCTAssertLessThan(agent.count, 3049)
            XCTAssertLessThan(cert.der.count, 3049)
            // Only hybrid87 crosses the pre-5.4.3 crash threshold it is gated on.
            XCTAssertEqual(min(agent.count, cert.der.count) > 2805, algorithm == .hybrid87)
            var noncritical = cert.der
            let marker = PIVHybridKey.oid + Data([1, 1, 0xff])
            let range = try XCTUnwrap(noncritical.range(of: marker))
            noncritical[range.upperBound - 1] = 0
            XCTAssertThrowsError(try PIVHybridKey.parse(X509Cert(der: noncritical)))
            let der = key.pkcs8(seed: seed)
            let (message, label) = PIVHybridKey.message(data, algorithm: algorithm)
            let signature: Data
            if algorithm == .hybrid87 {
                signature = try p384.signature(for: message).derRepresentation
            } else if algorithm == .hybrid44 {
                signature = try ed.signature(for: message)
            } else {
                var bytes = [UInt8](repeating: 0, count: 2420)
                XCTAssertEqual(cmldsa44_sign(&bytes, Array(pqSeed), Array(message), message.count, Array(label), label.count), 1)
                signature = Data(bytes)
            }
            let raw = try key.finish(der: der, hardwareSignature: signature, message: message, label: label)
            let wrongSeed = key.pkcs8(seed: Data(repeating: 9, count: 32))
            XCTAssertThrowsError(try key.finish(der: wrongSeed, hardwareSignature: signature, message: message, label: label))
            try verifySignature(raw, blob: blob, algorithm: algorithm, data: data)
        }
    }

    // Synthetic slots generated with yubikey-agent v0.2.0's newUnsignedCertificate,
    // pivhybrid.SetStoredKey and composite encoding, using Go software signers
    // and an in-memory PIV object store. All fixture secrets are test-only.
    func testYubiKeyAgentV02ProvisionedSlots() throws {
        struct Fixture: Decodable {
            let certificate, iris, object, slotSignature: Data
            let fingerprint: String
        }
        let url = try XCTUnwrap(Bundle(for: PIVHybridTests.self).url(forResource: "YubiKeyAgentV02", withExtension: "json"))
        let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: url))
        let layouts: [(PIV.Slot, YubiKeyAlgorithm)] = [
            (.retired1, .hybrid87), (.retired2, .hybrid44), (.retired3, .nativeHybrid44)
        ]
        XCTAssertEqual(fixtures.count, layouts.count)
        let data = Data("rootshell interoperability test".utf8)
        for (fixture, (slot, algorithm)) in zip(fixtures, layouts) {
            let key = try XCTUnwrap(PIVHybridKey.parse(X509Cert(der: fixture.certificate)))
            XCTAssertEqual(key.algorithm, algorithm)
            let blob = try key.publicBlob()
            XCTAssertEqual(SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined(), fixture.fingerprint)
            let storage = PIVHybridStorage(slot: slot, spki: key.hardware.spki)
            let wrappingKey = try XCTUnwrap(PIVHybridStorage.irisFields(fixture.iris).1)
            let der = try storage.open(fixture.object, key: wrappingKey)
            let (message, label) = PIVHybridKey.message(data, algorithm: algorithm)
            let raw = try key.finish(der: der, hardwareSignature: fixture.slotSignature, message: message, label: label)
            try verifySignature(raw, blob: blob, algorithm: algorithm, data: data)
        }
    }

    private func verifySignature(_ raw: Data, blob: Data, algorithm: YubiKeyAlgorithm, data: Data) throws {
        let pk = Data(blob.dropFirst(8 + algorithm.sshKeyTypeString.utf8.count))
        if algorithm == .hybrid87 {
            let publicKey = try MLDSA87P384SSH.PublicKey(rawRepresentation: pk)
            let sig = try MLDSA87P384SSH.Signature(rawRepresentation: raw)
            XCTAssertTrue(publicKey.isValidSignature(sig, for: data))
            XCTAssertFalse(publicKey.isValidSignature(sig, for: data + Data([0])))
        } else {
            let publicKey = try MLDSA44Ed25519SSH.PublicKey(rawRepresentation: pk)
            let sig = try MLDSA44Ed25519SSH.Signature(rawRepresentation: raw)
            XCTAssertTrue(publicKey.isValidSignature(sig, for: data))
            XCTAssertFalse(publicKey.isValidSignature(sig, for: data + Data([0])))
        }
    }
}

private actor ReplacementSession: PIVDeletionSession {
    enum Failure { case unsupported, delete, stillPresent, verification, removeSeed, removeCertificate, lostCertificateReply }
    private var failure: Failure?
    private var keyPresent = true
    private(set) var deleteAttempts = 0

    var supportsKeyDeletion: Bool { failure != .unsupported }

    func privateKeySPKI(in slot: PIV.Slot) throws -> Data? {
        if failure == .verification && !keyPresent {
            failure = nil
            throw YubiKeyError.keyDeletionFailed("Disconnected")
        }
        guard keyPresent else { return nil }
        return liveSPKI ?? certificate.flatMap(PIVHybridStorage.certificateSPKI)
    }

    func deleteKey(in slot: PIV.Slot) throws {
        deleteAttempts += 1
        if failure == .delete { throw YubiKeyError.keyDeletionFailed("Refused") }
        keyPresent = failure == .stillPresent
    }

    private(set) var certificate: X509Cert?
    let liveSPKI: Data?
    private(set) var certificateAtObjectWrite: X509Cert?
    private(set) var data: Data
    private(set) var writtenIDs: [Data] = []

    init(certificate: X509Cert?, data: Data, liveSPKI: Data? = nil, failure: Failure? = nil) {
        self.failure = failure
        self.liveSPKI = liveSPKI
        self.certificate = certificate
        self.data = data
    }

    func currentSlotSPKI(in slot: PIV.Slot) -> Data? { liveSPKI }
    func deleteCertificate(in slot: PIV.Slot) throws(PIVSessionError) {
        if failure == .removeCertificate {
            failure = nil
            throw .dataProcessingError("Certificate deletion failed", source: .here())
        }
        certificate = nil
        if failure == .lostCertificateReply {
            failure = nil
            throw .connectionError(.connectionLost, source: .here())
        }
    }
    func existingCertificate(in slot: PIV.Slot) -> X509Cert? { certificate }
    private(set) var objectReads = 0
    func getObject(objectId: Data) -> Data {
        objectReads += 1
        return data
    }
    func putObject(_ data: Data, objectId: Data) throws(PIVSessionError) {
        if failure == .removeSeed {
            failure = nil
            throw .dataProcessingError("Seed deletion failed", source: .here())
        }
        certificateAtObjectWrite = certificate
        writtenIDs.append(objectId)
        self.data = data
    }
}
