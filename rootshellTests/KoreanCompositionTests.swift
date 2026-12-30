import XCTest

/// Finals from 3-Set keys are conjoining jamo. Initials and vowels are tested
/// both as compatibility jamo and as the raw characters in Apple's layouts.
final class KoreanCompositionTests: XCTestCase {
    private func type(_ keys: [String], threeSet: Bool) -> (committed: String, preedit: String?) {
        var model = TerminalKoreanCompositionModel()
        var committed = ""
        for key in keys {
            guard let result = model.handleCatalystInsert(key, hasFinalKeys: threeSet) else {
                committed += (model.commitPreedit() ?? "") + key
                continue
            }
            committed += result.committedText
        }
        return (committed, model.preeditText)
    }

    private func assertTyping(
        _ keys: [String], threeSet: Bool, commits: String, preedit: String?,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let result = type(keys, threeSet: threeSet)
        XCTAssertEqual(Array(result.committed.unicodeScalars), Array(commits.unicodeScalars), file: file, line: line)
        XCTAssertEqual(result.preedit, preedit, file: file, line: line)
    }

    func testThreeSetInitialStartsTheNextSyllable() {
        assertTyping(["ㄱ", "ㅏ", "ㄴ"], threeSet: true, commits: "가", preedit: "ㄴ")
        assertTyping(["ㄱ", "ㅏ", "ㄴ", "ㅏ"], threeSet: true, commits: "가", preedit: "나")
    }

    func testThreeSetFinalJoinsTheSyllable() {
        assertTyping(["ㄱ", "ㅏ", "\u{11AB}"], threeSet: true, commits: "", preedit: "간")
        assertTyping(["ㄱ", "ㅏ", "\u{11AB}", " "], threeSet: true, commits: "간 ", preedit: nil)
        assertTyping(["ㅎ", "ㅏ", "\u{11AB}", "ㄱ", "ㅡ", "\u{11AF}"], threeSet: true, commits: "한", preedit: "글")
    }

    func testRawLayoutCharactersCompose() {
        assertTyping(["\u{1100}", "\u{1161}", "\u{1102}"], threeSet: true, commits: "가", preedit: "ㄴ")
        assertTyping(["\u{1100}", "\u{1161}", "\u{11AB}", " "], threeSet: true, commits: "간 ", preedit: nil)
        assertTyping(["\u{1112}", "\u{1175}", "\u{1112}", "\u{1175}"], threeSet: true, commits: "히", preedit: "히")
    }

    func testConjoiningFinalNeverDropsTheSyllableOnOtherLayouts() {
        assertTyping(["ㄱ", "ㅏ", "\u{11AB}"], threeSet: false, commits: "", preedit: "간")
    }

    func testThreeSetFinalsCombine() {
        assertTyping(["ㅇ", "ㅣ", "\u{11AF}", "\u{11A8}"], threeSet: true, commits: "", preedit: "읽")
        assertTyping(["ㅇ", "ㅣ", "\u{11B0}"], threeSet: true, commits: "", preedit: "읽")
    }

    func testThreeSetFinalStaysWhenAVowelFollows() {
        assertTyping(["ㄱ", "ㅏ", "\u{11AB}", "ㅏ"], threeSet: true, commits: "간", preedit: "ㅏ")
        assertTyping(["ㄱ", "ㅗ", "\u{11AB}", "ㅏ"], threeSet: true, commits: "곤", preedit: "ㅏ")
    }

    func testThreeSetFinalThatCannotJoinKeepsTheComposition() {
        assertTyping(["ㄱ", "\u{11AB}", "ㅏ"], threeSet: true, commits: "", preedit: "가")
        assertTyping(["\u{11AB}"], threeSet: true, commits: "\u{11AB}", preedit: nil)
    }

    func testThreeSetDeleteRemovesTheFinal() {
        var model = TerminalKoreanCompositionModel()
        for key in ["ㄱ", "ㅏ", "\u{11AB}"] { _ = model.handleCatalystInsert(key, hasFinalKeys: true) }
        XCTAssertTrue(model.handleCatalystDeleteBackward())
        XCTAssertEqual(model.preeditText, "가")
    }

    func testTwoSetStillMovesTheConsonant() {
        assertTyping(["ㄱ", "ㅏ", "ㄴ"], threeSet: false, commits: "", preedit: "간")
        assertTyping(["ㄱ", "ㅏ", "ㄴ", "ㅏ"], threeSet: false, commits: "가", preedit: "나")
        assertTyping(["ㅇ", "ㅣ", "ㄹ", "ㄱ", "ㅓ"], threeSet: false, commits: "일", preedit: "거")
        assertTyping(["ㄱ", "ㅗ", "ㅏ"], threeSet: false, commits: "", preedit: "과")
    }
}
