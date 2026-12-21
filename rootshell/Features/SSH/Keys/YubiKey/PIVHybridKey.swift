import Citadel
import CMLDSA44
import CMLDSA87
import Crypto
import CryptoTokenKit
import Foundation
import YubiKit

/// Based on the hybrid PIV design by Filippo Valsorda in yubikey-agent.
/// https://github.com/FiloSottile/yubikey-agent/tree/v0.2.0
/// A hybrid SSH identity combines a PIV signing key with a PIN-sealed seed.
/// The private component is reconstructed only for the current operation.
nonisolated struct PIVHybridKey {
    let algorithm: YubiKeyAlgorithm
    let hardware: YubiKit.PublicKey
    let stored: Data
    static let invalid = PIVHybridStorage.invalid
    // 1.3.6.1.4.1.64829.3.1
    static let oid = Data([0x2b, 6, 1, 4, 1, 0x83, 0xfa, 0x3d, 3, 1])

    static func tlv(_ tag: TKTLVTag, _ value: Data) -> Data {
        TKBERTLVRecord(tag: tag, value: value).data
    }

    var identifier: Data {
        let oid: Data
        switch algorithm {
        case .nativeHybrid44: oid = Data([6, 3, 0x2b, 0x65, 0x70])
        default: oid = YubiKeyAlgorithm.mldsaOID(algorithm == .hybrid87 ? .mlDSA87 : .mlDSA44)
        }
        return Self.tlv(0x30, oid)
    }

    var storedSPKI: Data {
        Self.tlv(0x30, identifier + Self.tlv(3, Data([0]) + stored))
    }

    func pkcs8(seed: Data) -> Data {
        let inner = Self.tlv(algorithm == .nativeHybrid44 ? 4 : 0x80, seed)
        return Self.tlv(0x30, Data([2, 1, 0]) + identifier + Self.tlv(4, inner))
    }

    func certificate(yubikeyAgent: Bool = false) -> Data {
        PIVSSHCertificate.encode(hardware: hardware, storedSPKI: storedSPKI, yubikeyAgent: yubikeyAgent)
    }

    static func parse(_ certificate: X509Cert) throws -> Self? {
        guard certificate.der.range(of: tlv(6, oid)) != nil else { return nil }
        guard let root = TKBERTLVRecord(from: certificate.der), root.tag == 0x30,
              let certificateFields = TKBERTLVRecord.sequenceOfRecords(from: root.value),
              certificateFields.count == 3, let tbs = certificateFields.first, tbs.tag == 0x30,
              let fields = TKBERTLVRecord.sequenceOfRecords(from: tbs.value),
              let wrapper = fields.last, wrapper.tag == 0xa3,
              let list = TKBERTLVRecord(from: wrapper.value), list.tag == 0x30,
              let extensions = TKBERTLVRecord.sequenceOfRecords(from: list.value),
              fields.count >= 8, fields[0].tag == 0xa0, fields[6].tag == 0x30 else { throw invalid }
        // Security.framework doesn't expose Ed25519 keys on all supported OS
        // versions. Require the exact canonical SPKI for all three algorithms.
        let spki = fields[6].data
        let hardware: YubiKit.PublicKey
        if let ed = Ed25519.PublicKey(keyData: Data(spki.suffix(32))), ed.spki == spki {
            hardware = .ed25519(ed)
        } else if let ec = EC.PublicKey(x963: Data(spki.suffix(97)), curve: .secp384r1), ec.spki == spki {
            hardware = .ec(ec)
        } else if let pq = YubiKit.MLDSA.PublicKey(keyData: Data(spki.suffix(1312)), parameterSet: .mlDSA44),
                  pq.spki == spki {
            hardware = .mlDSA(pq)
        } else { throw invalid }
        var result: Self?
        for ext in extensions {
            guard ext.tag == 0x30, let parts = TKBERTLVRecord.sequenceOfRecords(from: ext.value),
                  let first = parts.first, first.tag == 6 else { throw invalid }
            guard first.value == oid else { continue }
            guard result == nil, parts.count == 3, parts[1].data == Data([1,1,0xff]),
                  parts[2].tag == 4 else { throw invalid }
            let algorithm: YubiKeyAlgorithm
            let length: Int
            switch hardware {
            case .ec(let key) where key.curve == .secp384r1: (algorithm, length) = (.hybrid87, 2592)
            case .ed25519: (algorithm, length) = (.hybrid44, 1312)
            case .mlDSA(let key) where key.parameterSet == .mlDSA44: (algorithm, length) = (.nativeHybrid44, 32)
            default: throw invalid
            }
            let key = Self(algorithm: algorithm, hardware: hardware, stored: Data(parts[2].value.suffix(length)))
            guard key.stored.count == length, key.storedSPKI == parts[2].value else { throw invalid }
            result = key
        }
        guard let result else { throw invalid }
        return result
    }

    func publicBlob() throws -> Data {
        var writer = SSHAgentWriter()
        writer.writeString(algorithm.sshKeyTypeString)
        switch hardware {
        case .ec(let ec) where algorithm == .hybrid87:
            let point = try P384.Signing.PublicKey(x963Representation: ec.x963)
            let key = try MLDSA87P384SSH.PublicKey(mldsaPublicKey: stored, p384PublicKey: point)
            writer.writeString(key.rawRepresentation)
        case .ed25519(let ed) where algorithm == .hybrid44:
            writer.writeString(stored + ed.keyData)
        case .mlDSA(let pq) where algorithm == .nativeHybrid44 && pq.parameterSet == .mlDSA44:
            writer.writeString(pq.keyData + stored)
        default: throw Self.invalid
        }
        return writer.data
    }

    static func derive(_ algorithm: YubiKeyAlgorithm, seed: Data) throws -> Data {
        guard seed.count == 32 else { throw invalid }
        if algorithm == .nativeHybrid44 {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        }
        var bytes = [UInt8](repeating: 0, count: algorithm == .hybrid87 ? 2592 : 1312)
        let derive = algorithm == .hybrid87 ? cmldsa87_public_from_seed : cmldsa44_public_from_seed
        guard derive(&bytes, Array(seed)) == 1 else { throw invalid }
        return Data(bytes)
    }

    static func provision(session: PIVSession, slot: PIV.Slot, hardware: YubiKit.PublicKey,
                          algorithm: YubiKeyAlgorithm, wrappingKey: SymmetricKey,
                          yubikeyAgent: Bool) async throws -> Data {
        let seed = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let key = Self(algorithm: algorithm, hardware: hardware, stored: try derive(algorithm, seed: seed))
        let blob = try key.publicBlob()
        let storage = PIVHybridStorage(slot: slot, spki: hardware.spki)
        let sealed = try storage.seal(key.pkcs8(seed: seed), key: wrappingKey)
        try await storage.storeSealed(sealed, in: slot, session: session)
        try await session.putCertificate(X509Cert(der: key.certificate(yubikeyAgent: yubikeyAgent)),
                                         in: slot, compressed: false)
        guard try parse(await session.getCertificate(in: slot))?.publicBlob() == blob else { throw invalid }
        return blob
    }

    static func message(_ data: Data, algorithm: YubiKeyAlgorithm) -> (Data, Data) {
        if algorithm == .hybrid87 {
            return (MLDSA87P384SSH.compositeMessage(for: data), MLDSA87P384SSH.compositeLabel)
        }
        let label = Data("COMPSIG-MLDSA44-Ed25519-SHA512".utf8)
        let prefix = Data("CompositeAlgorithmSignatures2025".utf8) + label + Data([0])
        return (prefix + Data(SHA512.hash(data: data)), label)
    }

    static func sign(session: PIVSession, slot: PIV.Slot, algorithm: YubiKeyAlgorithm, data: Data) async throws -> Data {
        // With PINAlways the first command after VERIFY must be SIGN.
        let (message, label) = message(data, algorithm: algorithm)
        let signature: Data
        switch algorithm {
        case .hybrid87:
            signature = try await session.sign(message, in: slot, keyType: .ec(.secp384r1), using: .hash(.sha384))
        case .hybrid44:
            signature = try await session.sign(message, in: slot, keyType: .ed25519)
        case .nativeHybrid44:
            signature = try await session.sign(message, in: slot, keyType: .mlDSA(.mlDSA44), context: label)
        default: throw invalid
        }
        guard let key = try parse(await session.getCertificate(in: slot)), key.algorithm == algorithm else { throw invalid }
        let storage = PIVHybridStorage(slot: slot, spki: key.hardware.spki)
        let object = try await session.getObject(objectId: storage.id)
        let iris = try await session.getObject(objectId: PIVHybridStorage.iris)
        guard let wrappingKey = try PIVHybridStorage.irisFields(iris).1 else { throw invalid }
        let der = try storage.open(object, key: wrappingKey)
        return try key.finish(der: der, hardwareSignature: signature, message: message, label: label)
    }

    func finish(der: Data, hardwareSignature: Data, message: Data, label: Data) throws -> Data {
        let seed = Data(der.suffix(32))
        guard pkcs8(seed: seed) == der, try Self.derive(algorithm, seed: seed) == stored else { throw Self.invalid }
        if algorithm == .nativeHybrid44 {
            let ed = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            return try hardwareSignature + ed.signature(for: message)
        }
        let p384 = algorithm == .hybrid87
        var pq = [UInt8](repeating: 0, count: p384 ? 4627 : 2420)
        let sign = p384 ? cmldsa87_sign : cmldsa44_sign
        guard sign(&pq, Array(seed), Array(message), message.count, Array(label), label.count) == 1 else {
            throw Self.invalid
        }
        if p384 {
            let ec = try P384.Signing.ECDSASignature(derRepresentation: hardwareSignature)
            return try MLDSA87P384SSH.Signature(mldsaSignature: Data(pq), ecdsaSignature: ec).rawRepresentation
        }
        return Data(pq) + hardwareSignature
    }
}

/// Compact SSH public-key containers. The issuer organization is also an
/// ownership marker for yubikey-agent, so only add it on explicit opt-in.
nonisolated enum PIVSSHCertificate {
    static func encode(hardware: YubiKit.PublicKey, storedSPKI: Data? = nil, yubikeyAgent: Bool) -> Data {
        let tlv = PIVHybridKey.tlv
        let cn = tlv(0x31, tlv(0x30, Data([6, 3, 0x55, 4, 3]) + tlv(12, Data("SSH".utf8))))
        let subject = tlv(0x30, cn)
        let issuer: Data
        let algorithm: Data
        let signature: Data
        if yubikeyAgent {
            let org = Data([6, 3, 0x55, 4, 10]) + tlv(12, Data("yubikey-agent".utf8))
            issuer = tlv(0x30, tlv(0x31, tlv(0x30, org)) + cn)
            // RFC 9925 id-alg-unsigned. No signing operation is needed.
            algorithm = tlv(0x30, Data([6, 8, 0x2b, 6, 1, 5, 5, 7, 6, 36]))
            signature = tlv(3, Data([0]))
        } else {
            issuer = subject
            algorithm = tlv(0x30, Data([6, 3, 0x2b, 0x65, 0x70]))
            signature = tlv(3, Data(repeating: 0, count: 65))
        }
        let dates = tlv(0x17, Data("200101000000Z".utf8)) + tlv(0x17, Data("491231235959Z".utf8))
        var tbs = Data([0xa0, 3, 2, 1, 2, 2, 1, 1]) + algorithm + issuer
        tbs += tlv(0x30, dates) + subject + hardware.spki
        if let storedSPKI {
            let ext = tlv(6, PIVHybridKey.oid) + Data([1, 1, 0xff]) + tlv(4, storedSPKI)
            tbs += tlv(0xa3, tlv(0x30, tlv(0x30, ext)))
        }
        return tlv(0x30, tlv(0x30, tbs) + algorithm + signature)
    }
}
