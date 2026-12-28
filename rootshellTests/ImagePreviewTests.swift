import Foundation
import XCTest

final class ImagePreviewTests: XCTestCase {

    private func parse(_ text: String) -> AgentImageLog.Reply? {
        AgentImageLog.parseListing(Data(text.utf8), nonce: "N")
    }

    func testListing() throws {
        // A shell profile can print ahead of the reply.
        let reply = parse("""
            Welcome!
            N S\t100\t5000\t/log.jsonl
            N I\t10\t0\t90\tD\t1200\ttagA\t\t/tmp/a b.png
            N I\t10\t1\t91\tD\t1300\ttagB\t\t
            N I\t20\t0\t95\tP\t1400\ttagC\t/copies/1.jpg\t/tmp/c.png
            N E

            """)
        guard case .listing(let listing) = reply else { return XCTFail("no listing") }
        XCTAssertEqual(listing.log, "/log.jsonl")
        XCTAssertEqual(listing.next, 5000)
        XCTAssertEqual(listing.now, Date(timeIntervalSince1970: 100))
        XCTAssertEqual(listing.images.map(\.offset), [10, 10, 20])
        XCTAssertEqual(listing.images.map(\.index), [0, 1, 0])
        XCTAssertEqual(listing.images.map(\.copy), [nil, nil, "/copies/1.jpg"])
        XCTAssertEqual(listing.images.map(\.path), ["/tmp/a b.png", "", "/tmp/c.png"])
        XCTAssertEqual(listing.images[0].name, "a b.png")
        XCTAssertFalse(listing.images[1].name.isEmpty)
    }

    func testRepliesWithoutAListing() {
        XCTAssertEqual(parse("N X\nN E\n"), .noAgent)
        XCTAssertEqual(parse("N P\nN E\n"), .noPerl)
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("N S\t100\t5000\t/log.jsonl\nN I\t10\t0\t90\tD\t1200\ttagA\t\t/a.png\n"), "cut short")
        XCTAssertNil(parse("X S\t100\t5000\t/log.jsonl\nX E\n"), "another reply's marker")
    }

    func testPhrases() {
        XCTAssertEqual(
            AgentImageLog.phrases(in: [
                "• Committed to main as f828f7f2 — Fix terminal pinch zoom after swiping the keyboard away.",
                "  Worked for 14s • 10:51 AM", "────────", "", "  \"quoted\" then a longer run of plain words here",
            ]),
            ["Fix terminal pinch zoom after swiping the keyboard", "then a longer run of plain words here"])
    }

    func testParts() {
        // The second holds the marker itself, which must not split it.
        let first = Data([0, 10, 255]), second = Data("x\nN D 1\ny".utf8)
        var reply = Data("noise\nN D 3\n".utf8) + first + Data("\nN D 0\n\n".utf8)
        reply += Data("N D \(second.count)\n".utf8) + second + Data("\n".utf8)
        XCTAssertEqual(AgentImageLog.parseParts(reply, nonce: "N"), [first, Data(), second])
        XCTAssertEqual(AgentImageLog.parseParts(reply.dropLast(3), nonce: "N"), [first, Data()], "cut short")
        XCTAssertEqual(AgentImageLog.parseParts(Data("nothing".utf8), nonce: "N"), [])
    }
}
