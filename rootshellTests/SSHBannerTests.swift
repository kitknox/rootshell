import XCTest

nonisolated final class SSHBannerTests: XCTestCase {
    func testIdentifierPreservesSignificantSpaces() {
        for name in ["", "   ", "Office", " Office", "Office ", "  Café ☕ 東京  ", "\u{a0}Office\u{a0}"] {
            XCTAssertEqual(SSHBanner.terminalSafeIdentifier(name), name)
        }
    }

    func testIdentifierUsesOneSpacePerTabOrLineBreak() {
        XCTAssertEqual(SSHBanner.terminalSafeIdentifier("\tA\t\tB\t"), " A  B ")
        XCTAssertEqual(SSHBanner.terminalSafeIdentifier(" A\r\nB\rC\nD "), " A B C D ")
    }

    func testIdentifierStripsFormattingAndControlsWithoutTrimming() {
        XCTAssertEqual(SSHBanner.terminalSafeIdentifier(" \u{1b}[32mOffice\u{1b}[0m "), " Office ")
        XCTAssertEqual(SSHBanner.terminalSafeIdentifier("A\u{7f}\u{85}\u{202e}B"), "AB")
    }

    func testSingleLineMessagesStillTrimWhitespace() {
        XCTAssertEqual(SSHBanner.terminalSafe(" \tA\tB\r\nC\t "), "A B C")
    }

    func testMultilineBannersKeepTabs() {
        XCTAssertEqual(SSHBanner.plainText("A\tB\nC"), "A\tB\nC")
        XCTAssertEqual(SSHBanner.renderAuthBanner("A\tB"), "A\tB\r\n")
    }
}
