import CryptoKit
import Foundation
import Security
import XCTest

nonisolated final class BrowserClientIdentityTests: XCTestCase {
    private func space(_ host: String = "example.com", port: Int = 8443, scheme: String = "https",
                       method: String = NSURLAuthenticationMethodClientCertificate) -> URLProtectionSpace {
        URLProtectionSpace(host: host, port: port, protocol: scheme, realm: nil, authenticationMethod: method)
    }

    func testOnlyFirstHTTPSClientChallengeCanPrompt() {
        XCTAssertEqual(BrowserCertificateRequest(space(), failures: 0)?.endpoint, "example.com:8443")
        XCTAssertEqual(BrowserCertificateRequest(space("::1"), failures: 0)?.endpoint, "[::1]:8443")
        XCTAssertNil(BrowserCertificateRequest(space(), failures: 1))
        XCTAssertNil(BrowserCertificateRequest(space(scheme: "http"), failures: 0))
        XCTAssertNil(BrowserCertificateRequest(space(method: NSURLAuthenticationMethodServerTrust), failures: 0))
        XCTAssertNil(BrowserCertificateRequest(space(port: 0), failures: 0))
        XCTAssertNil(BrowserCertificateRequest(space("example.com\nother"), failures: 0))
        let proxy = URLProtectionSpace(proxyHost: "proxy", port: 443, type: NSURLProtectionSpaceHTTPSProxy,
                                       realm: nil, authenticationMethod: NSURLAuthenticationMethodClientCertificate)
        XCTAssertNil(BrowserCertificateRequest(proxy, failures: 0))
    }

    func testMalformedArchiveDoesNotExposePassword() {
        let password = UUID().uuidString
        XCTAssertThrowsError(try BrowserClientIdentity.decode(Data([1, 2, 3]), password: password)) { error in
            XCTAssertEqual(error as? BrowserCertificateError, .archive)
            XCTAssertFalse(error.localizedDescription.contains(password))
        }
    }

    func testUnreadableStoreDoesNotLookEmpty() throws {
        XCTAssertTrue(try BrowserClientIdentity.restore(accounts: []) { _ in nil }.isEmpty)
        XCTAssertThrowsError(try BrowserClientIdentity.restore(accounts: ["unavailable"]) { _ in nil })
    }

    #if !CHINA_BUILD
    func testCredentialRequiresMatchingKeyAndOmitsLeafAndRoot() throws {
        let rootKey = P256.Signing.PrivateKey()
        let rootDER = try CaptureCertificateBuilder.makeCA(subject: .init(commonName: "Test Root"), key: rootKey)
        let leafKey = P256.Signing.PrivateKey()
        let leafDER = try CaptureCertificateBuilder.makeLeaf(dnsName: "example.test", leafKey: leafKey.publicKey,
                                                             caCertificate: rootDER, signer: .p256(rootKey))
        let root = try XCTUnwrap(SecCertificateCreateWithData(nil, rootDER as CFData))
        let leaf = try XCTUnwrap(SecCertificateCreateWithData(nil, leafDER as CFData))
        let item = try BrowserClientIdentity(leaf: leaf, chain: [leaf, root])
        XCTAssertEqual(item.id.count, 64)
        XCTAssertEqual(item.chain.count, 1)
        XCTAssertEqual(item.issuer, "Test Root")
        func key(_ privateKey: P256.Signing.PrivateKey) throws -> SecKey {
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
            return try XCTUnwrap(SecKeyCreateWithData(privateKey.x963Representation as CFData, attributes as CFDictionary, nil))
        }
        XCTAssertThrowsError(try item.credential(key: key(rootKey)))
        let credential = try item.credential(key: key(leafKey))
        XCTAssertNotNil(credential.identity)
        XCTAssertNil(credential.password)
    }

    func testUnorderedChainSkipsUnrelatedCertificatesAndKeepsIntermediate() throws {
        let rootKey = P256.Signing.PrivateKey()
        let rootDER = try CaptureCertificateBuilder.makeCA(subject: .init(commonName: "Root"), key: rootKey)
        let otherDER = try CaptureCertificateBuilder.makeCA(subject: .init(commonName: "Other"), key: .init())
        // These fixtures exercise name chaining only, independent of TLS purpose.
        let middleKey = P256.Signing.PrivateKey()
        let middleDER = try CaptureCertificateBuilder.makeLeaf(dnsName: "issuer.test", leafKey: middleKey.publicKey,
                                                               caCertificate: rootDER, signer: .p256(rootKey))
        let leafDER = try CaptureCertificateBuilder.makeLeaf(dnsName: "client.test", leafKey: P256.Signing.PrivateKey().publicKey,
                                                             caCertificate: middleDER, signer: .p256(middleKey))
        func cert(_ data: Data) throws -> SecCertificate {
            try XCTUnwrap(SecCertificateCreateWithData(nil, data as CFData))
        }
        let leaf = try cert(leafDER)
        let other = try cert(otherDER)
        let middle = try cert(middleDER)
        let item = try BrowserClientIdentity(leaf: leaf, chain: [other, try cert(rootDER), leaf, middle, middle])
        XCTAssertEqual(Array(item.chain), [leaf, middle])
        XCTAssertEqual(item.issuer, "issuer.test")
        XCTAssertNil(try BrowserClientIdentity(leaf: leaf, chain: [other]).issuer)
    }

    func testBadRecordsDoNotHideReadableIdentities() throws {
        let der = try CaptureCertificateBuilder.makeCA(subject: .init(commonName: "Example"), key: .init())
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
        let item = try BrowserClientIdentity(leaf: cert, chain: [])
        let valid = try item.encodedPath()
        let records = ["malformed": Data([1]), "mismatch": valid, item.id: valid]
        let restored = try BrowserClientIdentity.restore(accounts: ["missing"] + records.keys) { records[$0] }
        XCTAssertEqual(restored.map(\.id), [item.id])
    }
    #endif
}
