import XCTest

@MainActor
final class SSHAgentSignPurposeTests: XCTestCase {
    private let keyBlob = Data(base64Encoded: "AAAAC3NzaC1lZDI1NTE5AAAAIBsUvX5QOeLURHPw6LJQNiTcsOHp+GRsl9ecWGlHhwxK")!
    private let hostKeyBlob = Data(base64Encoded: "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBPuxrOcszYkA9gaWpQEFjyMdAw/NmwgD8qR2IGSgif7TIzKMG3g1yAPfeg8yT6cyAGB1/D06Ip729/K3XAB5g+c=")!

    func testPublicKeyLogin() {
        let data = userAuth(user: "alice", service: "ssh-connection", method: "publickey")
        XCTAssertEqual(decode(data), .login(user: "alice", hostKeyBlob: nil))
    }

    func testHostboundLoginNamesTheHostKey() {
        var data = userAuth(user: "alice", service: "ssh-connection", method: "publickey-hostbound-v00@openssh.com")
        data.string(hostKeyBlob)
        let purpose = decode(data)
        XCTAssertEqual(purpose, .login(user: "alice", hostKeyBlob: hostKeyBlob))
        XCTAssertEqual(purpose.approvalLines { $0 == self.hostKeyBlob ? "freefall.freebsd.org" : nil },
                       ["Log in as “alice” to freefall.freebsd.org"])
        XCTAssertEqual(purpose.approvalLines { _ in nil },
                       ["Log in as “alice” to \(SSHAgentSignPurpose.fingerprint(of: hostKeyBlob))"])
    }

    func testLoginForAnotherKeyIsUnrecognized() {
        var data = Wire()
        data.string(Data(repeating: 7, count: 32))
        data.byte(50)
        data.string("alice")
        data.string("ssh-connection")
        data.string("publickey")
        data.byte(1)
        data.string("ssh-ed25519")
        data.string(hostKeyBlob)
        XCTAssertEqual(decode(data), .unrecognized(byteCount: data.bytes.count))
    }

    func testSSHSIGNamespace() {
        var data = Wire()
        data.raw(Data("SSHSIG".utf8))
        data.string("git")
        data.string(Data())
        data.string("sha512")
        data.string(Data(repeating: 1, count: 64))
        XCTAssertEqual(decode(data), .sshsig(namespace: "git", hashAlgorithm: "sha512"))
    }

    func testPAMRequest() {
        var action = Wire()
        action.uint32(2)
        action.string("sudo")
        action.string("ls -la")
        var sessionID = Wire()
        sessionID.uint32(101)
        sessionID.string(Data(repeating: 9, count: 16))
        sessionID.string("root")
        sessionID.string("kit")
        sessionID.string("sudo")
        sessionID.string("/home/kit")
        sessionID.string(action.bytes)
        sessionID.string("box")
        sessionID.uint64(1_765_000_000)

        var data = Wire()
        data.string(sessionID.bytes)
        data.byte(54)
        data.string("kit")
        data.string("pam_ssh_agent_auth")
        data.string("publickey")
        data.byte(1)
        data.string("ssh-ed25519")
        data.string(keyBlob)

        let expected = SSHAgentPAMRequest(
            user: "root", requestingUser: "kit", service: "sudo", workingDirectory: "/home/kit",
            commandLine: ["sudo", "ls -la"], hostname: "box",
            timestamp: Date(timeIntervalSince1970: 1_765_000_000)
        )
        let purpose = decode(data)
        XCTAssertEqual(purpose, .pam(expected))
        let lines = purpose.approvalLines { _ in nil }
        XCTAssertEqual(Array(lines.prefix(5)), [
            "Authenticate to “sudo”",
            "User: root, requested by kit",
            "Command: sudo 'ls -la'",
            "Directory: /home/kit",
            "Host: box",
        ])
    }

    func testRandomChallengeIsUnrecognized() {
        let data = Data(repeating: 0xA5, count: 32)
        XCTAssertEqual(SSHAgentSignPurpose.decode(data, signingKeyBlob: keyBlob), .unrecognized(byteCount: 32))
        XCTAssertFalse(SSHAgentSignPurpose.unrecognized(byteCount: 32).isRemoteClaim)
    }

    func testRemoteTextCannotAddLines() {
        let data = userAuth(user: "alice\n\nAllow signing with key 'x'?\u{202E}", service: "ssh-connection", method: "publickey")
        let lines = decode(data).approvalLines { _ in nil }
        XCTAssertEqual(lines.count, 1)
        XCTAssertFalse(lines[0].contains("\n"))
        XCTAssertFalse(lines[0].unicodeScalars.contains("\u{202E}"))
    }

    // MARK: - Helpers

    private func decode(_ wire: Wire) -> SSHAgentSignPurpose {
        SSHAgentSignPurpose.decode(wire.bytes, signingKeyBlob: keyBlob)
    }

    private func userAuth(user: String, service: String, method: String) -> Wire {
        var data = Wire()
        data.string(Data(repeating: 7, count: 32))
        data.byte(50)
        data.string(user)
        data.string(service)
        data.string(method)
        data.byte(1)
        data.string("ssh-ed25519")
        data.string(keyBlob)
        return data
    }

    private struct Wire {
        var bytes = Data()
        mutating func raw(_ data: Data) { bytes.append(data) }
        mutating func byte(_ value: UInt8) { bytes.append(value) }
        mutating func uint32(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) } }
        mutating func uint64(_ value: UInt64) { withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) } }
        mutating func string(_ data: Data) { uint32(UInt32(data.count)); bytes.append(data) }
        mutating func string(_ text: String) { string(Data(text.utf8)) }
    }
}
