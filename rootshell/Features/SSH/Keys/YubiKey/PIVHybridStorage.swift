import Crypto
import CryptoTokenKit
import Foundation
import YubiKit

/// PIV operations used to retire a hybrid record. The hardware key write
/// itself is supplied by the generator or importer.
nonisolated protocol PIVHybridSlotSession: Sendable {
    func existingCertificate(in slot: PIV.Slot) async throws -> X509Cert?
    func currentSlotSPKI(in slot: PIV.Slot) async throws -> Data?
    func deleteCertificate(in slot: PIV.Slot) async throws(PIVSessionError)
    func getObject(objectId: Data) async throws(PIVSessionError) -> Data
    func putObject(_ data: Data, objectId: Data) async throws(PIVSessionError)
}

nonisolated enum PIVDeletionResult: Equatable, Sendable {
    case complete
    case cleanupRequired(String)
}

nonisolated protocol PIVDeletionSession: PIVHybridSlotSession {
    var supportsKeyDeletion: Bool { get async }
    func privateKeySPKI(in slot: PIV.Slot) async throws -> Data?
    func deleteKey(in slot: PIV.Slot) async throws
}

extension PIVSession: PIVDeletionSession {
    var supportsKeyDeletion: Bool {
        get async { await supports(.moveDelete) }
    }

    func privateKeySPKI(in slot: PIV.Slot) async throws -> Data? {
        do {
            return try await getMetadata(in: slot).publicKey.spki
        } catch where error.responseStatus?.status == .referencedDataNotFound {
            // Only an explicit empty slot (0x6a88) confirms absence.
            return nil
        }
    }

    func currentSlotSPKI(in slot: PIV.Slot) async throws -> Data? {
        if await supports(.metadata) {
            return try await getMetadata(in: slot).publicKey.spki
        }
        if await supports(.attestation) {
            return try await attestKey(in: slot).publicKey?.spki
        }
        return nil
    }

    func existingCertificate(in slot: PIV.Slot) async throws -> X509Cert? {
        do {
            return try await getCertificate(in: slot)
        } catch where error.responseStatus?.status == .fileNotFound {
            return nil
        }
    }
}

/// c2sp.org/piv-data, restricted to PIN-sealed c2sp.org/piv-hybrid entries.
/// The token-wide wrapping key must survive replacement of any individual slot.
nonisolated struct PIVHybridStorage {
    static let iris = Data([0x5f, 0xc1, 0x21])
    static let magic = Data("c2sp.org/piv-data".utf8)
    static let name = Data("c2sp.org/piv-hybrid".utf8)
    static let invalid = YubiKeyError.keyConversionFailed("Invalid or incompatible hybrid PIV data")

    let id: Data
    let binding: Data

    init(slot: PIV.Slot, spki: Data) {
        id = Self.objectID(slot)
        binding = Data(SHA256.hash(data: spki))
    }

    private init(object: Data, id: Data) throws {
        guard object.starts(with: Self.magic), object.count > Self.magic.count + 32 else { throw Self.invalid }
        self.id = id
        binding = Data(object.dropFirst(Self.magic.count).prefix(32))
    }

    static func objectID(_ slot: PIV.Slot) -> Data { Data([0x5f, 0xa1, slot.rawValue]) }

    static func read(_ id: Data, session: any PIVHybridSlotSession) async throws -> Data? {
        do {
            return try await session.getObject(objectId: id)
        } catch where error.responseStatus?.status == .fileNotFound {
            return nil
        }
    }

    /// Called only after hardware generation has replaced the old key. Clear
    /// its now-stale certificate before publishing a differently bound object.
    /// A disconnect cannot leave the new seed under the previous certificate.
    func storeSealed(_ sealed: Data, in slot: PIV.Slot, session: any PIVHybridSlotSession) async throws {
        guard id == Self.objectID(slot), sealed.starts(with: Self.magic + binding) else { throw Self.invalid }
        if try await session.existingCertificate(in: slot) != nil {
            try await session.deleteCertificate(in: slot)
        }
        try await session.putObject(sealed, objectId: id)
        guard try await session.getObject(objectId: id) == sealed else { throw Self.invalid }
    }

    /// Use the certificate the user saw, independently of live metadata.
    /// Security.framework cannot extract Ed25519 on every supported OS.
    static func certificateSPKI(_ certificate: X509Cert) -> Data? {
        if let key = certificate.publicKey { return key.spki }
        guard let root = TKBERTLVRecord(from: certificate.der), root.tag == 0x30,
              let tbs = TKBERTLVRecord.sequenceOfRecords(from: root.value)?.first, tbs.tag == 0x30,
              let fields = TKBERTLVRecord.sequenceOfRecords(from: tbs.value) else { return nil }
        let index = fields.first?.tag == 0xa0 ? 6 : 5
        guard fields.indices.contains(index), fields[index].tag == 0x30 else { return nil }
        return fields[index].data
    }

    /// Keep the certificate discoverable until destruction and cleanup are
    /// confirmed, so an interrupted deletion can be retried on the same slot.
    @MainActor
    static func deleteKey(
        session: any PIVDeletionSession, slot: PIV.Slot, expectedSPKI: Data?,
        expectedHybrid: Bool, cleanupOnly: Bool, authenticate: () async throws -> Void
    ) async throws -> PIVDeletionResult {
        guard await session.supportsKeyDeletion else {
            throw YubiKeyError.keyDeletionFailed(
                "Deleting a private key requires YubiKey firmware 5.7 or later. Nothing was deleted."
            )
        }
        let changed = YubiKeyError.keyDeletionFailed(
            "The slot changed or its key could not be verified. Scan the YubiKey again before continuing."
        )
        guard let expectedSPKI, !expectedSPKI.isEmpty else { throw changed }
        try await authenticate()
        let certificate = try await session.existingCertificate(in: slot)
        if let certificate {
            guard certificateSPKI(certificate) == expectedSPKI,
                  (try PIVHybridKey.parse(certificate) != nil) == expectedHybrid else { throw changed }
        }
        // An NFC disconnect can lose the reply after certificate removal.
        // Only the original hybrid key authorizes touching the slot object.
        var storage: Self?
        if expectedHybrid,
           let data = try await read(objectID(slot), session: session), !data.isEmpty {
            let found = Self(slot: slot, spki: expectedSPKI)
            _ = try found.removingHybrid(from: data)
            storage = found
        }

        // Check live metadata immediately before destruction. A replacement
        // can occupy the same serial and slot under the original certificate.
        if let live = try await session.privateKeySPKI(in: slot) {
            guard !cleanupOnly, live == expectedSPKI else { throw changed }
            try await session.deleteKey(in: slot)
            guard try await session.privateKeySPKI(in: slot) == nil else {
                throw YubiKeyError.keyDeletionFailed("The slot still contains a key. Scan the YubiKey again.")
            }
        }

        // All firmware supporting deletion is new enough to change the object
        // before the certificate. Keep the certificate for retries until last.
        do {
            try await storage?.removeHybrid(session: session)
            if certificate != nil {
                try await session.deleteCertificate(in: slot)
            }
            return .complete
        } catch {
            return .cleanupRequired(error.localizedDescription)
        }
    }

    /// The certificate goes first: firmware before 5.4.3 crashes when an object
    /// stored ahead of a large certificate changes.
    private static func retire(_ storage: Self?, certificate: X509Cert?, in slot: PIV.Slot,
                               session: any PIVHybridSlotSession) async throws {
        if certificate != nil {
            try await session.deleteCertificate(in: slot)
        }
        // Re-reads the object to preserve other entries that may have changed.
        try await storage?.removeHybrid(session: session)
    }

    /// Retire the certificate and seed only after the replacement key write succeeds.
    @MainActor
    static func replaceWithConventionalKey<Result>(
        session: any PIVHybridSlotSession, slot: PIV.Slot,
        write: () async throws -> Result
    ) async throws -> Result {
        let id = objectID(slot)
        guard let data = try await read(id, session: session) else { return try await write() }
        // Missing and conventional certificates cannot identify a hybrid entry.
        // Validate the object itself and pin its binding across the key write.
        let storage = try Self(object: data, id: id)
        let remaining = try storage.removingHybrid(from: data)
        var certificate = try await session.existingCertificate(in: slot)
        if let current = certificate, let hybrid = try PIVHybridKey.parse(current),
           Self(slot: slot, spki: hybrid.hardware.spki).binding != storage.binding {
            // Older provisioning could leave the previous hybrid certificate.
            // Only the live hardware key can corroborate a conflicting binding.
            guard remaining != data, let spki = try await session.currentSlotSPKI(in: slot),
                  Self(slot: slot, spki: spki).binding == storage.binding else { throw invalid }
            // The certificate is provably stale. Clear it while we still have
            // that evidence so cleanup can be retried after another disconnect.
            try await session.deleteCertificate(in: slot)
            certificate = nil
        }
        let result = try await write()
        if remaining != data {
            try await retire(storage, certificate: certificate, in: slot, session: session)
        }
        return result
    }

    func removeHybrid(session: any PIVHybridSlotSession) async throws {
        guard let data = try await Self.read(id, session: session) else { return }
        let remaining = try removingHybrid(from: data)
        if remaining != data {
            try await session.putObject(remaining, objectId: id)
        }
    }

    static func irisFields(_ data: Data) throws -> (Data, SymmetricKey?) {
        guard let outer = TKBERTLVRecord(from: data), outer.tag == 0xe1, outer.data == data,
              let fields = TKBERTLVRecord.sequenceOfRecords(from: outer.value) else { throw invalid }
        let keys = fields.filter { $0.tag == 0xc1 }
        guard let key = keys.first else { return (outer.value, nil) }
        guard keys.count == 1, key.value.count == 32 else { throw invalid }
        return (outer.value, SymmetricKey(data: key.value))
    }

    /// Other tools store the seed unsealed (type 0) when the PIN policy is
    /// Never. We can't sign with those, but they can be deleted or replaced.
    private static func isRemovable(_ type: UInt8) -> Bool { type <= 1 }

    /// A new slot key changes the binding for the entire object. Only the
    /// hybrid record can be discarded when the user replaces a hybrid key.
    static func validateReplacement(_ data: Data, slot: PIV.Slot) throws {
        let records = try entries(data)
        guard records.count == 1, let entry = records[name], isRemovable(entry.type) else {
            throw YubiKeyError.keyGenerationFailed(
                "PIV slot \(String(slot.rawValue, radix: 16)) contains other data. Choose a different slot."
            )
        }
    }

    static func checkReplacement(session: PIVSession, slot: PIV.Slot) async throws {
        if let old = try await read(objectID(slot), session: session) {
            try validateReplacement(old, slot: slot)
        }
    }

    static func prepare(session: PIVSession, slot: PIV.Slot) async throws -> SymmetricKey {
        try await checkReplacement(session: session, slot: slot)
        var fields = Data()
        if let data = try await read(iris, session: session) {
            let (existing, key) = try irisFields(data)
            if let key { return key }
            fields = existing
        }
        let key = SymmetricKey(size: .bits256)
        fields += TKBERTLVRecord(tag: 0xc1, value: key.withUnsafeBytes { Data($0) }).data
        let data = TKBERTLVRecord(tag: 0xe1, value: fields).data
        try await session.putObject(data, objectId: iris)
        guard try await session.getObject(objectId: iris) == data else { throw invalid }
        return key
    }

    static func entries(_ data: Data) throws -> [Data: (type: UInt8, value: Data, range: Range<Int>)] {
        guard data.starts(with: magic), data.count > magic.count + 32 else { throw invalid }
        var bytes = data.dropFirst(magic.count + 32)
        var result: [Data: (UInt8, Data, Range<Int>)] = [:]
        while let size = bytes.popFirst() {
            let start = bytes.startIndex - 1
            let name = Data(bytes.prefix(Int(size)))
            guard size > 0, name.count == Int(size), name.allSatisfy({ (33...126).contains($0) }),
                  result[name] == nil else { throw invalid }
            bytes = bytes.dropFirst(name.count)
            guard let type = bytes.popFirst(), let high = bytes.popFirst(),
                  let low = bytes.popFirst() else { throw invalid }
            let length = Int(high) * 256 + Int(low)
            guard bytes.count >= length else { throw invalid }
            result[name] = (type, Data(bytes.prefix(length)), start..<(bytes.startIndex + length))
            bytes = bytes.dropFirst(length)
        }
        return result
    }

    /// Removing a hybrid must not remove the shared Iris key or another
    /// application's entries. Preserve the original encoding of other records.
    func removingHybrid(from data: Data) throws -> Data {
        guard data.starts(with: Self.magic + binding) else { throw Self.invalid }
        // A previous attempt may have committed the object but lost the NFC
        // connection before deleting the certificate. Validate before skipping.
        guard let entry = try Self.entries(data)[Self.name] else { return data }
        guard Self.isRemovable(entry.type) else { throw Self.invalid }
        var result = data
        result.removeSubrange(entry.range)
        return result.count == Self.magic.count + binding.count ? Data() : result
    }

    private static func record(_ value: Data) -> Data {
        let header = Data([UInt8(name.count)]) + name
        let length = Data([1, UInt8(value.count >> 8), UInt8(truncatingIfNeeded: value.count)])
        return header + length + value
    }

    // Only called after generating a fresh slot key. Old entries belong to
    // the previous SPKI and can't be transferred to the new binding.
    func seal(_ der: Data, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(der, using: key, authenticating: id + binding + Self.name)
        guard let value = box.combined, value.count <= 65535 else { throw Self.invalid }
        return Self.magic + binding + Self.record(value)
    }

    func open(_ data: Data, key: SymmetricKey) throws -> Data {
        guard data.starts(with: Self.magic + binding),
              let (type, value, _) = try Self.entries(data)[Self.name], type == 1 else { throw Self.invalid }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: value), using: key,
                                authenticating: id + binding + Self.name)
    }
}
