import XCTest

@MainActor
final class MoshPacketValidationTests: XCTestCase {
    func testEachEndpointRejectsItsOwnPackets() throws {
        let key = try MoshBase64Key(keyData: Data(repeating: 1, count: 16))
        let client = MoshCryptoSession(key: key, isClient: true)
        let server = MoshCryptoSession(key: key, isClient: false)
        let request = try client.encrypt(Data("request".utf8))
        let reply = try server.encrypt(Data("reply".utf8))

        XCTAssertThrowsError(try client.decrypt(request)) { error in
            XCTAssertEqual(error as? MoshError, .invalidNonceDirection)
        }
        XCTAssertThrowsError(try server.decrypt(reply)) { error in
            XCTAssertEqual(error as? MoshError, .invalidNonceDirection)
        }
        XCTAssertEqual(client.currentExpectedIncoming, 0)
        XCTAssertEqual(server.currentExpectedIncoming, 0)
        XCTAssertEqual(try server.decrypt(request).nonce.direction, .toServer)
        XCTAssertEqual(try client.decrypt(reply).nonce.direction, .toClient)
    }

    func testReflectionCannotAdvanceResumedReceiveWindow() throws {
        let key = try MoshBase64Key(keyData: Data(repeating: 2, count: 16))
        // The two counters can diverge beyond the reorder window.
        let client = MoshCryptoSession(key: key, isClient: true, outgoingSequence: 500, expectedIncoming: 7)
        let server = MoshCryptoSession(key: key, isClient: false, outgoingSequence: 7, expectedIncoming: 500)
        let request = try client.encrypt(Data("request".utf8))
        XCTAssertThrowsError(try client.decrypt(request)) { error in
            XCTAssertEqual(error as? MoshError, .invalidNonceDirection)
        }
        XCTAssertEqual(client.currentExpectedIncoming, 7)

        let reply = try server.encrypt(Data("reply".utf8))
        XCTAssertTrue(try client.decrypt(reply).isInOrder)
        XCTAssertEqual(client.currentExpectedIncoming, 8)
    }

    func testBadTagIsRecoverableAndDoesNotConsumeSequence() throws {
        let key = try MoshBase64Key(keyData: Data(repeating: 3, count: 16))
        let client = MoshCryptoSession(key: key, isClient: true)
        let server = MoshCryptoSession(key: key, isClient: false)
        let payload = Data("reply".utf8)
        let reply = try server.encrypt(payload)
        var corrupted = reply
        corrupted[corrupted.count - 1] ^= 1

        XCTAssertThrowsError(try client.decrypt(corrupted)) { error in
            guard let error = error as? MoshError, case .decryptionFailed = error else {
                return XCTFail("Expected a decryption failure, got \(error)")
            }
            XCTAssertTrue(error.isRecoverable)
        }
        XCTAssertEqual(client.currentExpectedIncoming, 0)
        let received = try client.decrypt(reply)
        XCTAssertTrue(received.isInOrder)
        XCTAssertEqual(received.plaintext, payload)
        XCTAssertEqual(client.currentExpectedIncoming, 1)
        XCTAssertFalse(MoshError.invalidSessionKey(reason: "Invalid key").isRecoverable)
    }
}
