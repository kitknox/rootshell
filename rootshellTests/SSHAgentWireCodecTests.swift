import XCTest

final class SSHAgentWireCodecTests: XCTestCase {
    func testUnreadableSessionBindIsNotIgnored() {
        let hostKey = string("host key"), signature = string("signature")
        let good = string("session-bind@openssh.com") + hostKey + string("id") + signature + Data([1])
        XCTAssertEqual(
            parse(27, good),
            .sessionBind(hostKeyBlob: Data("host key".utf8), sessionID: Data("id".utf8), signature: Data("signature".utf8), isForwarding: true)
        )
        XCTAssertEqual(parse(27, Data(good.dropLast())), .invalidSessionBind)
        let longID = string(Data(count: SSHAgentWireCodec.maxSessionIDLength + 1))
        XCTAssertEqual(parse(27, string("session-bind@openssh.com") + hostKey + longID + signature + Data([1])), .invalidSessionBind)
        XCTAssertEqual(parse(27, string("other@example.com")), .unsupported(27))
    }

    func testUserauthRequestNamesItsSessionAndHost() {
        let key = string("ssh-ed25519") + string("public key")
        func request(
            _ method: String, service: String = "ssh-connection", signed: UInt8 = 1,
            algorithm: String = "ssh-ed25519", key blob: Data? = nil
        ) -> Data {
            string("sid") + Data([50]) + string("user") + string(service) + string(method)
                + Data([signed]) + string(algorithm) + string(blob ?? key)
        }
        func parse(_ data: Data, signedBy signer: Data? = nil) -> SSHAgentWireCodec.UserauthRequest? {
            SSHAgentWireCodec.parseUserauthRequest(data, signingKeyBlob: signer ?? key)
        }
        let hostbound = "publickey-hostbound-v00@openssh.com"
        XCTAssertEqual(
            parse(request("publickey")),
            .init(sessionID: Data("sid".utf8), hostKeyBlob: nil)
        )
        XCTAssertEqual(
            parse(request(hostbound) + string("host key")),
            .init(sessionID: Data("sid".utf8), hostKeyBlob: Data("host key".utf8))
        )
        // Nothing here proves a destination.
        XCTAssertNil(parse(request(hostbound)))
        XCTAssertNil(parse(request("publickey") + string("extra")))
        XCTAssertNil(parse(request("publickey", signed: 0)))
        XCTAssertNil(parse(request("publickey", service: "other")))
        XCTAssertNil(parse(request("password")))
        XCTAssertNil(parse(Data("SSHSIG".utf8) + string("git") + string("")))
        XCTAssertNil(parse(request("publickey"), signedBy: string("ssh-ed25519") + string("another key")))
        XCTAssertNil(parse(request("publickey", algorithm: "rsa-sha2-512")))
        for (type, algorithm) in [
            ("ssh-rsa", "rsa-sha2-512"),
            ("ssh-rsa-cert-v01@openssh.com", "rsa-sha2-256-cert-v01@openssh.com"),
            ("sk-ecdsa-sha2-nistp256@openssh.com", "webauthn-sk-ecdsa-sha2-nistp256@openssh.com"),
        ] {
            let key = string(type) + string("public key")
            XCTAssertNotNil(parse(request("publickey", algorithm: algorithm, key: key), signedBy: key))
            XCTAssertNil(parse(request("publickey", algorithm: "ssh-ed25519", key: key), signedBy: key))
        }
    }

    func testConstraintsAreNeverDropped() {
        XCTAssertEqual(constraints(Data([1, 0, 0, 0, 60, 2])), [.lifetime(60), .confirm])
        let restrict = "restrict-destination-v00@openssh.com"
        XCTAssertEqual(
            constraints(Data([255]) + string(restrict) + string("hops")),
            [.extensionConstraint(restrict, Data("hops".utf8))]
        )
        // Truncated ones stay visible, so the agent refuses the key.
        XCTAssertEqual(constraints(Data([2, 1, 0, 0])), [.confirm, .unknown(1, Data())])
        XCTAssertEqual(constraints(Data([255]) + string(restrict)), [.unknown(255, Data())])
        XCTAssertEqual(constraints(Data([9, 7])), [.unknown(9, Data([7]))])
    }

    func testRefusesConstraintsWeCannotEnforce() {
        XCTAssertTrue(SSHAgentWireCodec.canEnforce([]))
        XCTAssertTrue(SSHAgentWireCodec.canEnforce([.lifetime(60), .confirm]))
        XCTAssertFalse(SSHAgentWireCodec.canEnforce([.lifetime(60), .lifetime(5)]))
        XCTAssertFalse(SSHAgentWireCodec.canEnforce([.confirm, .confirm]))
        XCTAssertFalse(SSHAgentWireCodec.canEnforce([.confirm, .extensionConstraint("x", Data())]))
        XCTAssertFalse(SSHAgentWireCodec.canEnforce([.unknown(9, Data())]))
    }

    private func constraints(_ data: Data) -> [SSHAgentWireCodec.Constraint]? {
        let key = string("ssh-ed25519") + string(Data(count: 32)) + string(Data(count: 64)) + string("comment")
        guard case .addIdentity(_, let constraints) = parse(25, key + data) else { return nil }
        return constraints
    }

    private func parse(_ type: UInt8, _ body: Data) -> SSHAgentWireCodec.Request {
        SSHAgentWireCodec.parse(frame: Data([type]) + body)
    }

    private func string(_ text: String) -> Data { string(Data(text.utf8)) }

    private func string(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian
        return Data(bytes: &length, count: 4) + data
    }
}
