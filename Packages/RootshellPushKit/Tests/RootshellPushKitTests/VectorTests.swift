import Foundation
import XCTest
@testable import RootshellPushKit

/// Cross-implementation vectors produced by `go test ./envelope -update`.
struct Vectors: Decodable {
    struct Case: Decodable {
        let name: String
        let eid: String
        let header: PushHeader
        let envelope: PushEnvelope
    }
    let seed: Data
    let public_key: Data
    let info: String
    let cases: [Case]
    let pairing: String

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func load() throws -> Vectors {
        try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: repoRoot.appendingPathComponent("push/envelope/testdata/vectors.json")))
    }
}

final class VectorTests: XCTestCase {
    func testPublicKeyDerivationMatchesGo() throws {
        let v = try Vectors.load()
        let sk = try XWing.PrivateKey(seed: v.seed)
        XCTAssertEqual(sk.publicKey.rawRepresentation, v.public_key)
        XCTAssertEqual(v.info, String(decoding: PushProtocol.info, as: UTF8.self))
    }

    func testOpenGoEnvelopes() throws {
        let v = try Vectors.load()
        let sk = try XWing.PrivateKey(seed: v.seed)
        for c in v.cases {
            XCTAssertEqual(try c.envelope.open(with: sk), c.header, c.name)
        }
    }

    func testOpenRejectsTampering() throws {
        let v = try Vectors.load()
        let sk = try XWing.PrivateKey(seed: v.seed)
        var env = v.cases[0].envelope
        env.eid = "other"
        XCTAssertThrowsError(try env.open(with: sk))
        env = v.cases[0].envelope
        var ct = Data(base64URL: env.ct)!
        ct[0] ^= 1
        env.ct = ct.base64URLEncodedString()
        XCTAssertThrowsError(try env.open(with: sk))
        XCTAssertThrowsError(try v.cases[0].envelope.open(with: try XWing.PrivateKey()))
    }

    func testPairingBundle() throws {
        let v = try Vectors.load()
        let p = try PairingBundle(encoded: v.pairing)
        XCTAssertEqual(p.publicKey, v.public_key)
        XCTAssertEqual(p.senderCred, "rsc1.test")
        XCTAssertEqual(try PairingBundle(encoded: p.encoded()), p)
        XCTAssertThrowsError(try PairingBundle(server: "https://x", label: nil, senderCred: "rss_old", publicKey: p.publicKey).encoded())
    }

    func testAcceptancePolicy() {
        let env = PushEnvelope(v: 1, enc: "", ct: "", eid: "e", sid: "snd_1", did: "dev_1")
        XCTAssertTrue(PushAcceptancePolicy(deviceID: "dev_1").accepts(env))
        XCTAssertTrue(PushAcceptancePolicy(deviceID: nil).accepts(env))
        XCTAssertFalse(PushAcceptancePolicy(deviceID: "dev_2").accepts(env))
        XCTAssertFalse(PushAcceptancePolicy(deviceID: "dev_1", revokedSenderIDs: ["snd_1"]).accepts(env))
        XCTAssertFalse(PushAcceptancePolicy(enabled: false, deviceID: "dev_1").accepts(env))
    }

    func testEventIDValidation() {
        for eid in ["", ".", "..", "abc\n", "abc\r\n", "a/b", String(repeating: "a", count: 65)] {
            XCTAssertFalse(PushProtocol.isValidEventID(eid))
        }
        for eid in ["a", ".event", "a..b_0:-", String(repeating: "a", count: 64)] {
            XCTAssertTrue(PushProtocol.isValidEventID(eid))
        }
    }

    func testInvalidIDsLeaveSharedStateIntact() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = PushSharedState(container: dir)
        let record = PushEventRecord(eid: "valid", status: nil, agent: nil, thread: nil, route: nil)
        XCTAssertTrue(state.claim(record))
        let policy = PushAcceptancePolicy(deviceID: "device", revokedSenderIDs: ["revoked"])
        state.save(policy)

        for eid in [".", "..", "abc\n", "../push-policy.json"] {
            var invalid = record
            invalid.eid = eid
            // Invalid IDs skip bookkeeping without suppressing delivery.
            XCTAssertTrue(state.claim(invalid))
            XCTAssertEqual(state.load(), [record])
            state.release(eid: eid)
            XCTAssertEqual(state.loadPolicy(), policy)
            XCTAssertEqual(state.load(), [record])
            XCTAssertFalse(state.claim(record))
        }

        let directory = try XCTUnwrap(state.claimsURL).appendingPathComponent("unexpected")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        state.release(eid: "unexpected")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
    }

    func testClaimRejectsDuplicateEventIDs() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = PushSharedState(container: dir)
        let record = PushEventRecord(eid: "e1", status: "done", agent: "codex", thread: "first", route: nil)
        XCTAssertTrue(state.claim(record))
        let redelivery = PushEventRecord(eid: "e1", status: "failed", agent: "claude-code", thread: "retry", route: nil)
        XCTAssertFalse(state.claim(redelivery))
        // A repeated delivery is bookkeeping-only: it must not replace the
        // original event record used for notification arbitration.
        XCTAssertEqual(state.load(), [record])
        XCTAssertTrue(state.claim(PushEventRecord(eid: "e2", status: nil, agent: nil, thread: nil, route: nil)))
        XCTAssertEqual(state.load().map(\.eid), ["e1", "e2"])
        state.release(eid: "e1")
        XCTAssertTrue(state.claim(record))
        // A marker left by another process counts even without an events record.
        FileManager.default.createFile(atPath: dir.appendingPathComponent("push-claims/e3").path, contents: nil)
        XCTAssertFalse(state.claim(PushEventRecord(eid: "e3", status: nil, agent: nil, thread: nil, route: nil)))
        // No container at all: never suppresses.
        XCTAssertTrue(PushSharedState(container: nil).claim(record))
    }

    func testPolicyDecodesOlderFiles() throws {
        let old = Data(#"{"deviceID":"dev_1","revokedSenderIDs":["snd_9"]}"#.utf8)
        let policy = try JSONDecoder().decode(PushAcceptancePolicy.self, from: old)
        XCTAssertTrue(policy.enabled)
        XCTAssertEqual(policy.deviceID, "dev_1")
        XCTAssertEqual(policy.revokedSenderIDs, ["snd_9"])
        XCTAssertTrue(policy.showsAgentLogos)
        XCTAssertEqual(policy.notificationSound, .systemDefault)
    }

    func testPolicyPersistsDisabledAgentLogos() throws {
        let original = PushAcceptancePolicy(deviceID: "dev_1", showsAgentLogos: false)
        let decoded = try JSONDecoder().decode(PushAcceptancePolicy.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(decoded.showsAgentLogos)
    }

    func testPolicyPersistsNotificationSound() throws {
        for sound in [PushNotificationSound.systemDefault, .none, .named("notif_cascade.wav")] {
            let original = PushAcceptancePolicy(deviceID: "dev_1", notificationSound: sound)
            let decoded = try JSONDecoder().decode(PushAcceptancePolicy.self, from: JSONEncoder().encode(original))
            XCTAssertEqual(decoded, original)
            XCTAssertEqual(decoded.notificationSound, sound)
        }
        XCTAssertEqual(PushNotificationSound.systemDefault.unNotificationSound, .default)
        XCTAssertNil(PushNotificationSound.none.unNotificationSound)
        XCTAssertNotNil(PushNotificationSound.named("notif_cascade.wav").unNotificationSound)
    }

    func testSwiftSealRoundTrip() throws {
        let sk = try XWing.PrivateKey()
        let header = PushHeader(kind: "agent", agent: "codex", status: "blocked", title: "Codex · app", body: "Needs approval",
                                route: PushRoute(pane: UUID().uuidString, tmuxPane: "%4",
                                                 tmuxServer: "dev:/tmp/tmux-1000/default,42,1700000000"))
        let env = try PushEnvelope.seal(header, eid: "evt-swift-1", to: sk.publicKey)
        try env.validate()
        XCTAssertEqual(try env.open(with: sk), header)
        XCTAssertLessThan(try JSONEncoder().encode(env).count, 4096 - 300)
    }

    /// Writes Swift-produced envelopes for the Go side (`go test ./envelope -run TestSwiftVectors`).
    /// Set PUSH_WRITE_SWIFT_VECTORS=1.
    func testWriteSwiftVectorsForGo() throws {
        guard ProcessInfo.processInfo.environment["PUSH_WRITE_SWIFT_VECTORS"] == "1" else { return }
        let v = try Vectors.load()
        let pk = try XWing.PublicKey(rawRepresentation: v.public_key)
        var out: [[String: Any]] = []
        for c in v.cases {
            let env = try PushEnvelope.seal(c.header, eid: c.eid, to: pk)
            out.append(["name": c.name, "eid": c.eid, "envelope": ["v": env.v, "enc": env.enc, "ct": env.ct, "eid": env.eid]])
        }
        try JSONSerialization.data(withJSONObject: ["cases": out], options: [.prettyPrinted, .sortedKeys])
            .write(to: Vectors.repoRoot.appendingPathComponent("push/envelope/testdata/swift-vectors.json"))
    }
}
