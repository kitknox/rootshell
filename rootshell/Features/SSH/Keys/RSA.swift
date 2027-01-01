import Foundation
import NIOCore
import NIOFoundationCompat
import Crypto      // Must import for Insecure namespace
import Citadel     // Import AFTER Crypto so extensions take precedence
import CCryptoBoringSSL

/// RSA key implementation for SSH authentication using Citadel
/// Wraps Citadel's Insecure.RSA.PrivateKey for use in our SSH key management

/// Pure crypto wrapper with no UI access. Marked `nonisolated` so it can be
/// built and read from the off-main SSH key parse path (e.g.
/// `SSHKeyManager.materializeParsedKey`, which is `nonisolated`) — without it
/// the type re-acquires MainActor isolation because the build sets
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`.
public nonisolated struct RSAPrivateKey {
    internal let citadelKey: Insecure.RSA.PrivateKey
    private let _publicKeyData: Data

    /// Initialize RSA private key from raw components (n, e, d)
    /// - Parameters:
    ///   - n: Modulus (public)
    ///   - e: Public exponent (typically 65537)
    ///   - d: Private exponent
    ///   - crt: Normalized CRT values; with them BoringSSL signs on its CRT path (~2.5x faster).
    init(n: Data, e: Data, d: Data, crt: SSHKeyParser.RSACRTParameters?) throws {
        if let crt {
            self.citadelKey = try Insecure.RSA.PrivateKey(
                modulus: n,
                publicExponent: e,
                privateExponent: d,
                prime1: crt.p,
                prime2: crt.q,
                exponent1: crt.dP,
                exponent2: crt.dQ,
                coefficient: crt.qInv
            )
        } else {
            self.citadelKey = try Self.plainCitadelKey(n: n, e: e, d: d)
        }
        self._publicKeyData = Self.publicKeyData(n: n, e: e)
    }

    public init(n: Data, e: Data, d: Data) throws {
        try self.init(n: n, e: e, d: d, crt: nil)
    }

    private static func plainCitadelKey(n: Data, e: Data, d: Data) throws -> Insecure.RSA.PrivateKey {
        // Citadel's RSA.PrivateKey takes raw BIGNUM pointers
        // We need to convert our Data to BIGNUMs using BoringSSL
        // Note: Parameter order in Citadel is (privateExponent, publicExponent, modulus) = (d, e, n)
        let d_bytes = Array(d)
        let e_bytes = Array(e)
        let n_bytes = Array(n)

        // Convert bytes to BIGNUMs with proper error handling
        guard let d_bn = CCryptoBoringSSL_BN_bin2bn(d_bytes, d_bytes.count, nil) else {
            throw RSAError(message: "Failed to convert private exponent to BIGNUM")
        }
        guard let e_bn = CCryptoBoringSSL_BN_bin2bn(e_bytes, e_bytes.count, nil) else {
            throw RSAError(message: "Failed to convert public exponent to BIGNUM")
        }
        guard let n_bn = CCryptoBoringSSL_BN_bin2bn(n_bytes, n_bytes.count, nil) else {
            throw RSAError(message: "Failed to convert modulus to BIGNUM")
        }

        // Create Citadel's RSA private key (parameters: d, e, n)
        return Insecure.RSA.PrivateKey(
            privateExponent: d_bn,
            publicExponent: e_bn,
            modulus: n_bn
        )
    }

    /// Public key data for fingerprinting.
    /// SSH public key format: "ssh-rsa" + e (mpint) + n (mpint)
    /// MPInt format: 4-byte length + data (with leading 0x00 if high bit set)
    private static func publicKeyData(n: Data, e: Data) -> Data {
        var buffer = ByteBuffer()
        buffer.writeSSHString("ssh-rsa")
        buffer.writeSSHMPInt(Data(e))
        buffer.writeSSHMPInt(Data(n))
        return buffer.readData(length: buffer.readableBytes) ?? Data()
    }

    /// Generate RSA signature for SSH authentication
    /// Currently uses SHA-1 for compatibility (TODO: upgrade to SHA-256)
    /// - Parameter message: Data to sign
    /// - Returns: Signature bytes
    public func signature<D: DataProtocol>(for message: D) throws -> Data {
        let signature: Insecure.RSA.Signature = try citadelKey.signature(for: message)
        return Data(signature.rawRepresentation)
    }

    /// Get the public key data for fingerprinting
    public func publicKeyData() -> Data {
        return _publicKeyData
    }
}

/// RSA Error types
public struct RSAError: Error, LocalizedError {
    let message: String

    public var errorDescription: String? {
        message
    }
}
