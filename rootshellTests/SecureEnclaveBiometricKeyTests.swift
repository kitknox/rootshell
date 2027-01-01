import XCTest
import CryptoKit
import CryptoTokenKit
import LocalAuthentication
import NIOCore
import NIOSSH
import Security

/// Nothing here prompts: contexts are never evaluated, and a software key
/// stands in for the Secure Enclave.
@MainActor
final class SecureEnclaveBiometricKeyTests: XCTestCase {
    private typealias Key = SecureEnclaveBiometricKey<SecureEnclaveP256PublicKey>

    private let software = P256.Signing.PrivateKey()
    private let message = Data("message".utf8)

    private func makeKey(_ check: SecureEnclaveBiometricCheck, signer: @escaping Key.Signer) -> Key {
        Key(publicKey: SecureEnclaveP256PublicKey(key: software.publicKey), check: check, signer: signer)
    }

    func testOneCheckAllowsOneSignature() throws {
        let context = LAContext()
        let check = SecureEnclaveBiometricCheck(context)
        var used: [LAContext] = []
        let key = makeKey(check) { [software] context, data in
            used.append(context)
            XCTAssertTrue(context.interactionNotAllowed, "Signing must never prompt")
            return SecureEnclaveP256Signature(signature: try software.signature(for: data))
        }

        let signature = try key.signature(for: message)
        XCTAssertTrue(key.publicKey.isValidSignature(signature, for: message))
        XCTAssertThrowsError(try key.signature(for: message)) {
            XCTAssertEqual($0 as? SecureEnclaveBiometricFailure, .checkRequired)
        }
        XCTAssertEqual(used.count, 1)
        XCTAssertTrue(used.first === context)
    }

    /// A rejected certificate probe reads the public key but never signs.
    func testOnlySigningSpendsTheCheck() throws {
        let check = SecureEnclaveBiometricCheck(LAContext())
        let key = makeKey(check) { [software] _, data in
            SecureEnclaveP256Signature(signature: try software.signature(for: data))
        }
        _ = NIOSSHPrivateKey(custom: key).publicKey
        XCTAssertTrue(check.isUnspent)
        _ = try key.signature(for: message)
        XCTAssertFalse(check.isUnspent)
    }

    func testFailedSignatureStillSpendsTheCheck() {
        let check = SecureEnclaveBiometricCheck(LAContext())
        let key = makeKey(check) { _, _ in throw LAError(.biometryLockout) }
        XCTAssertThrowsError(try key.signature(for: message)) {
            XCTAssertEqual($0 as? SecureEnclaveBiometricFailure, .unavailable)
        }
        XCTAssertFalse(check.isUnspent)
    }

    func testKeyLoadedWithoutACheckCannotSign() {
        let check = SecureEnclaveBiometricCheck(nil)
        XCTAssertFalse(check.isUnspent)
        let key = makeKey(check) { _, _ in
            XCTFail("Signed without a check")
            throw CancellationError()
        }
        XCTAssertThrowsError(try key.signature(for: message)) {
            XCTAssertEqual($0 as? SecureEnclaveBiometricFailure, .checkRequired)
        }
    }

    /// NIOSSH must read back the P-256 wire format as its own key and signature.
    func testP256WireFormat() throws {
        let key = NIOSSHPrivateKey(custom: makeKey(SecureEnclaveBiometricCheck(LAContext())) { [software] _, data in
            SecureEnclaveP256Signature(signature: try software.signature(for: data))
        })
        let parsed = try NIOSSHPublicKey(openSSHPublicKey: String(openSSHPublicKey: key.publicKey))
        XCTAssertEqual(parsed, NIOSSHPrivateKey(p256Key: software).publicKey)

        var wire = ByteBuffer()
        wire.writeSSHSignature(try key.signature(for: message))
        XCTAssertTrue(parsed.isValidSignature(sshWireSignature: wire, for: ByteBuffer(bytes: message)))
    }

    func testErrorsFromEveryFramework() {
        let cases: [(String, Int, SecureEnclaveBiometricFailure)] = [
            (LAErrorDomain, LAError.Code.userCancel.rawValue, .cancelled),
            (LAErrorDomain, LAError.Code.invalidContext.rawValue, .cancelled),
            (LAErrorDomain, LAError.Code.biometryLockout.rawValue, .unavailable),
            (LAErrorDomain, LAError.Code.biometryNotEnrolled.rawValue, .unavailable),
            (LAErrorDomain, LAError.Code.notInteractive.rawValue, .rejected),
            (NSOSStatusErrorDomain, Int(errSecUserCanceled), .cancelled),
            (NSOSStatusErrorDomain, Int(errSecAuthFailed), .rejected),
            (TKErrorDomain, TKError.Code.canceledByUser.rawValue, .cancelled),
            (TKErrorDomain, TKError.Code.authenticationFailed.rawValue, .rejected),
        ]
        for (domain, code, expected) in cases {
            // SecKey reports CFErrors, which don't cast to LAError.
            let error = CFErrorCreate(nil, domain as CFString, code, nil)! as Error
            XCTAssertEqual(SecureEnclaveBiometricFailure(error), expected, "\(domain) \(code)")
        }
    }

    func testStoredReferenceKeepsThePolicy() {
        let reference = Data([0, 1, 2, 0xFF])
        for biometricsOnly in [false, true] {
            let stored = SecureEnclaveStoredReference.encode(reference, biometricsOnly: biometricsOnly)
            let decoded = SecureEnclaveStoredReference.decode(stored)
            XCTAssertEqual(decoded.reference, reference)
            XCTAssertEqual(decoded.biometricsOnly, biometricsOnly)
            // Older builds must not find a usable reference in a marked item.
            XCTAssertEqual(stored == reference, !biometricsOnly)
        }
    }
}
