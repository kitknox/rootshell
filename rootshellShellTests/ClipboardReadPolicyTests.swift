import XCTest
@testable import rootshell

final class ClipboardReadPolicyTests: XCTestCase {
    private let host = ClipboardReadSource.host("kit@example.com:22")
    private let other = ClipboardReadSource.host("kit@other.example.com:22")
    private let none = ClipboardReadPolicy(allowAllHosts: false, approvedHosts: [])

    func testPasteIsAlwaysAllowed() {
        for source in [host, .local, .unidentified] {
            XCTAssertEqual(none.decision(for: .paste, from: source), .allow)
        }
    }

    func testOtherRequestsAreDenied() {
        let all = ClipboardReadPolicy(allowAllHosts: true, approvedHosts: ["kit@example.com:22"])
        XCTAssertEqual(all.decision(for: .other, from: host), .deny)
    }

    func testProgramReadAsksByDefault() {
        XCTAssertEqual(none.decision(for: .programRead, from: host), .ask(canRemember: true))
        XCTAssertEqual(none.decision(for: .programRead, from: .local), .ask(canRemember: false))
        XCTAssertEqual(none.decision(for: .programRead, from: .unidentified), .ask(canRemember: false))
    }

    func testApprovedHostOnly() {
        var policy = none
        XCTAssertTrue(policy.apply(.alwaysAllowThisHost, for: host))
        XCTAssertEqual(policy.decision(for: .programRead, from: host), .allow)
        XCTAssertEqual(policy.decision(for: .programRead, from: other), .ask(canRemember: true))
        XCTAssertEqual(policy.decision(for: .programRead, from: .local), .ask(canRemember: false))
    }

    /// A server's display name can change or repeat; only its key is approved.
    func testApprovalIgnoresDisplayName() {
        var policy = none
        XCTAssertTrue(policy.apply(.alwaysAllowThisHost, for: .host("tailnet:a", name: "box")))
        XCTAssertEqual(policy.approvedHosts, ["tailnet:a"])
        XCTAssertEqual(policy.decision(for: .programRead, from: .host("tailnet:a", name: "renamed")), .allow)
        XCTAssertEqual(policy.decision(for: .programRead, from: .host("tailnet:b", name: "box")), .ask(canRemember: true))
    }

    func testAllowAllHosts() {
        var policy = none
        XCTAssertTrue(policy.apply(.alwaysAllowAllHosts, for: host))
        XCTAssertTrue(policy.allowAllHosts)
        for source in [host, other, .local, .unidentified] {
            XCTAssertEqual(policy.decision(for: .programRead, from: source), .allow)
        }
    }

    func testOnceAndDenyRememberNothing() {
        var policy = none
        XCTAssertTrue(policy.apply(.allowOnce, for: host))
        XCTAssertFalse(policy.apply(.deny, for: host))
        XCTAssertEqual(policy, none)
    }

    /// The local shell may be running ssh or another client the app cannot see,
    /// so no approval made from it is remembered.
    func testLocalAndUnidentifiedNeverRemember() {
        for source in [ClipboardReadSource.local, .unidentified] {
            var policy = none
            XCTAssertTrue(policy.apply(.alwaysAllowThisHost, for: source))
            XCTAssertTrue(policy.apply(.alwaysAllowAllHosts, for: source))
            XCTAssertEqual(policy, none)
            XCTAssertEqual(policy.decision(for: .programRead, from: source), .ask(canRemember: false))
        }
    }

    func testProgramReadsAskBeforeReading() {
        XCTAssertTrue(ClipboardReadPolicy.asksBeforeReading(
            duringTick: true, requestsContents: true, sincePasteEvent: nil))
        XCTAssertTrue(ClipboardReadPolicy.asksBeforeReading(
            duringTick: true, requestsContents: true, sincePasteEvent: ClipboardReadPolicy.pasteEventWindow + 1))
    }

    func testPastesAndListingsDoNotAskBeforeReading() {
        XCTAssertFalse(ClipboardReadPolicy.asksBeforeReading(
            duringTick: false, requestsContents: true, sincePasteEvent: nil))
        XCTAssertFalse(ClipboardReadPolicy.asksBeforeReading(
            duringTick: true, requestsContents: false, sincePasteEvent: nil))
    }

    /// The read may carry the paste's one-time password, so Ghostty decides.
    func testReadAfterPasteEventIsLeftToGhostty() {
        XCTAssertFalse(ClipboardReadPolicy.asksBeforeReading(
            duringTick: true, requestsContents: true, sincePasteEvent: 1))
    }

    func testHostKeyIncludesUserAndPort() {
        var policy = none
        _ = policy.apply(.alwaysAllowThisHost, for: host)
        XCTAssertEqual(policy.decision(for: .programRead, from: .host("root@example.com:22")), .ask(canRemember: true))
        XCTAssertEqual(policy.decision(for: .programRead, from: .host("kit@example.com:2222")), .ask(canRemember: true))
    }
}
