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
