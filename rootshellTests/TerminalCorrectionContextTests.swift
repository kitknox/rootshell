import Foundation
import XCTest

final class TerminalCorrectionContextTests: XCTestCase {
    private typealias Context = TerminalCorrectionContext

    private func bytes(_ replacement: Context.Replacement?) -> [UInt8]? {
        replacement.map { Array($0.payload) }
    }

    private func region(_ context: Context) -> NSRange? { context.dictationRegion }

    // MARK: Session lifecycle

    func testBeganRecordsRegionStartAndRevokesQuickType() {
        var context = Context()
        context.apply(.text("ls ", eligible: true))
        XCTAssertEqual(context.eligibleUTF16Count, 3)
        context.apply(.dictationBegan)
        XCTAssertEqual(context.dictation?.phase, .receiving)
        XCTAssertEqual(context.dictation?.regionStart, 3)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
        XCTAssertEqual(region(context), NSRange(location: 3, length: 0))
    }

    func testDictationTextOpensAndExtends() {
        var context = Context()
        context.apply(.dictationText("git status"))
        let id = context.dictation?.id
        XCTAssertNotNil(id)
        XCTAssertEqual(context.document, "git status")
        XCTAssertEqual(region(context), NSRange(location: 0, length: 10))
        context.apply(.text("x", eligible: true))
        XCTAssertEqual(context.dictation?.id, id)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
        XCTAssertEqual(region(context), NSRange(location: 0, length: 11))
    }

    func testSettlingMultiCharExtendsAndSingleCharCloses() {
        var context = Context()
        context.apply(.dictationText("make"))
        context.apply(.dictationSettling)
        XCTAssertEqual(context.dictation?.phase, .settling)
        XCTAssertFalse(context.plainTextClosesDictation("hello "))
        context.apply(.text("hello ", eligible: true))
        XCTAssertNotNil(context.dictation)
        XCTAssertEqual(region(context), NSRange(location: 0, length: 10))
        XCTAssertTrue(context.plainTextClosesDictation("h"))
        let identity = context.documentGeneration
        context.apply(.text("h", eligible: true))
        XCTAssertNil(context.dictation)
        XCTAssertNotEqual(context.documentGeneration, identity)
        XCTAssertEqual(context.eligibleUTF16Count, 1)
        XCTAssertEqual(context.document, "makehello h")
    }

    func testReceivingSingleCharDoesNotClose() {
        var context = Context()
        context.apply(.dictationBegan)
        XCTAssertFalse(context.plainTextClosesDictation("a"))
        context.apply(.text("a", eligible: true))
        XCTAssertEqual(context.dictation?.phase, .receiving)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
    }

    func testBeganWhileSettlingRearmsAndKeepsRegion() {
        var context = Context()
        context.apply(.text("cd ", eligible: false))
        context.apply(.dictationText("docs"))
        let id = context.dictation?.id
        context.apply(.dictationSettling)
        context.apply(.dictationBegan)
        XCTAssertEqual(context.dictation?.id, id)
        XCTAssertEqual(context.dictation?.phase, .receiving)
        XCTAssertEqual(context.dictation?.regionStart, 3)
    }

    func testEndedBumpsIdentityAndSubsequentBeganMintsNewID() {
        var context = Context()
        context.apply(.dictationText("one"))
        let first = context.dictation?.id
        let identity = context.documentGeneration
        context.apply(.dictationEnded)
        XCTAssertNil(context.dictation)
        XCTAssertNotEqual(context.documentGeneration, identity)
        context.apply(.dictationEnded)
        context.apply(.dictationBegan)
        XCTAssertNotEqual(context.dictation?.id, first)
        XCTAssertEqual(context.dictation?.regionStart, 3)
    }

    // MARK: Replacement

    func testReplacementWithinRegion() {
        var context = Context()
        context.apply(.text("cd ", eligible: false))
        context.apply(.dictationText("docs"))
        let id = context.dictation!.id
        let replacement = context.dictationReplacement(in: NSRange(location: 3, length: 4), with: "Docs", session: id)
        XCTAssertEqual(bytes(replacement), [0x7F, 0x7F, 0x7F, 0x7F] + Array("Docs".utf8))
        XCTAssertEqual(replacement?.dictationID, id)
        XCTAssertTrue(context.apply(.correction(replacement!)))
        XCTAssertEqual(context.document, "cd Docs")
        XCTAssertEqual(context.dictation?.id, id)
        XCTAssertEqual(region(context), NSRange(location: 3, length: 4))
        XCTAssertEqual(context.eligibleUTF16Count, 0)
    }

    func testReplacementConvertsNewlineAndReplaysSuffix() {
        var context = Context()
        context.apply(.dictationText("echo hi there"))
        let id = context.dictation!.id
        let replacement = context.dictationReplacement(in: NSRange(location: 5, length: 2), with: "bye\n", session: id)
        XCTAssertEqual(bytes(replacement), Array(repeating: 0x7F, count: 8) + Array("bye\r there".utf8))
        XCTAssertEqual(replacement?.document, "echo bye\n there")
    }

    func testReplacementOutsideRegionRefused() {
        var context = Context()
        context.apply(.text("cd ", eligible: false))
        context.apply(.dictationText("docs"))
        let id = context.dictation!.id
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 0, length: 7), with: "x", session: id))
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 2, length: 5), with: "x", session: id))
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 3, length: 5), with: "x", session: id))
        XCTAssertNotNil(context.dictationReplacement(in: NSRange(location: 3, length: 0), with: "x", session: id))
        XCTAssertNotNil(context.dictationReplacement(in: NSRange(location: 7, length: 0), with: "!", session: id))
    }

    func testStaleSessionRefused() {
        var context = Context()
        context.apply(.dictationText("docs"))
        let old = context.dictation!.id
        context.apply(.dictationEnded)
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 0, length: 4), with: "x", session: old))
        context.apply(.dictationBegan)
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 0, length: 4), with: "x", session: old))
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 0, length: 4), with: "x", session: context.dictation!.id))
    }

    func testReplacementBuiltBeforeBackspaceFailsCommit() {
        var context = Context()
        context.apply(.dictationText("docs"))
        let id = context.dictation!.id
        let replacement = context.dictationReplacement(in: NSRange(location: 0, length: 4), with: "Docs", session: id)!
        context.apply(.backspace(eligible: false))
        XCTAssertFalse(context.apply(.correction(replacement)))
        XCTAssertEqual(context.document, "doc")
    }

    func testReplacementBuiltBeforeEndFailsCommit() {
        var context = Context()
        context.apply(.dictationText("docs"))
        let id = context.dictation!.id
        let replacement = context.dictationReplacement(in: NSRange(location: 0, length: 4), with: "Docs", session: id)!
        context.apply(.dictationEnded)
        XCTAssertFalse(context.apply(.correction(replacement)))
    }

    func testQuickTypeReplacementUnaffectedWithoutSession() {
        var context = Context()
        context.apply(.text("teh ", eligible: true))
        let replacement = context.replacement(in: NSRange(location: 0, length: 3), with: "the", generation: context.generation)
        XCTAssertEqual(bytes(replacement), [0x7F, 0x7F, 0x7F, 0x7F] + Array("the ".utf8))
        XCTAssertNil(replacement?.dictationID)
        XCTAssertTrue(context.apply(.correction(replacement!)))
        XCTAssertEqual(context.document, "the ")
        XCTAssertEqual(context.eligibleUTF16Count, 4)
    }

    func testQuickTypeReplacementRefusedWhileSessionOpen() {
        var context = Context()
        context.apply(.text("teh ", eligible: true))
        let generation = context.generation
        context.apply(.dictationBegan)
        XCTAssertNil(context.replacement(in: NSRange(location: 0, length: 3), with: "the", generation: generation))
    }

    // MARK: Boundaries

    func testNewlineResetAndLegacyClose() {
        for mutation in [Context.Mutation.text("\r", eligible: false), .text("\n", eligible: false),
                         .dictationText("\n"), .reset, .legacyDocument("x")] {
            var context = Context()
            context.apply(.dictationText("make"))
            context.apply(mutation)
            XCTAssertNil(context.dictation)
        }
        var context = Context()
        context.apply(.dictationText("make"))
        context.apply(.invalidate)
        XCTAssertNotNil(context.dictation)
        context.apply(.text("\r", eligible: false))
        XCTAssertEqual(context.document, "")
    }

    func testNonPrintableCloses() {
        var context = Context()
        context.apply(.dictationText("make"))
        XCTAssertTrue(context.plainTextClosesDictation("\t"))
        context.apply(.text("\t", eligible: false))
        XCTAssertNil(context.dictation)
        XCTAssertEqual(context.document, "make\t")
    }

    func testBackspaceShrinksRegionAndClosesWhenCrossingStart() {
        var context = Context()
        context.apply(.text("ab", eligible: false))
        context.apply(.dictationBegan)
        context.apply(.dictationText("cd"))
        context.apply(.backspace(eligible: false))
        XCTAssertEqual(region(context), NSRange(location: 2, length: 1))
        context.apply(.backspace(eligible: false))
        XCTAssertEqual(region(context), NSRange(location: 2, length: 0))
        XCTAssertNotNil(context.dictation)
        context.apply(.backspace(eligible: false))
        XCTAssertNil(context.dictation)
        XCTAssertEqual(context.document, "a")
    }

    func testKoreanCommitBeforeOpenLiesOutsideRegion() {
        var context = Context()
        context.apply(.text("한", eligible: false))
        context.apply(.dictationBegan)
        let id = context.dictation!.id
        XCTAssertEqual(context.dictation?.regionStart, 1)
        XCTAssertNil(context.dictationReplacement(in: NSRange(location: 0, length: 1), with: "x", session: id))
        XCTAssertNotNil(context.dictationReplacement(in: NSRange(location: 1, length: 0), with: "x", session: id))
    }

    // MARK: Signal-free adoption (iPadOS live dictation)

    func testAdoptionOpensSessionAtRecentInsert() {
        var context = Context()
        context.apply(.text(" ddd d ", eligible: false))
        context.apply(.text("h", eligible: true))
        XCTAssertEqual(context.recentEditRange, NSRange(location: 7, length: 1))
        XCTAssertTrue(context.canAdoptDictation(in: NSRange(location: 7, length: 1)))
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 6, length: 2)))
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 7, length: 2)))
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 7, length: 0)))
        XCTAssertTrue(context.apply(.dictationAdopt(NSRange(location: 7, length: 1))))
        XCTAssertEqual(context.dictation?.regionStart, 7)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
        let id = context.dictation!.id
        let replacement = context.dictationReplacement(in: NSRange(location: 7, length: 1), with: "hel", session: id)
        XCTAssertEqual(bytes(replacement), [0x7F] + Array("hel".utf8))
        XCTAssertTrue(context.apply(.correction(replacement!)))
        XCTAssertEqual(context.document, " ddd d hel")
        XCTAssertEqual(context.recentEditRange, NSRange(location: 7, length: 3))
    }

    func testAdoptionChainsThroughCorrectionsAndInserts() {
        var context = Context()
        context.apply(.text("h", eligible: true))
        context.apply(.dictationAdopt(NSRange(location: 0, length: 1)))
        let id = context.dictation!.id
        context.apply(.correction(context.dictationReplacement(in: NSRange(location: 0, length: 1), with: "hel", session: id)!))
        context.apply(.dictationSettling)
        context.apply(.text(" h", eligible: true))
        XCTAssertEqual(context.dictation?.id, id)
        XCTAssertEqual(context.recentEditRange, NSRange(location: 3, length: 2))
        XCTAssertNotNil(context.dictationReplacement(in: NSRange(location: 3, length: 2), with: " hel", session: id))
    }

    func testAdoptionRefusedAfterOtherEditsOrWithOpenSession() {
        var context = Context()
        context.apply(.text("h", eligible: true))
        context.apply(.backspace(eligible: true))
        XCTAssertNil(context.recentEditRange)
        XCTAssertFalse(context.apply(.dictationAdopt(NSRange(location: 0, length: 0))))
        context.apply(.text("hi", eligible: true))
        context.apply(.invalidate)
        XCTAssertEqual(context.recentEditRange, NSRange(location: 0, length: 2))
        context.apply(.dictationBegan)
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 0, length: 2)))
        context.apply(.dictationEnded)
        XCTAssertNil(context.recentEditRange)
    }

    func testEndedWithoutSessionRevokesAdoptionCandidate() {
        var context = Context()
        context.apply(.text("i", eligible: true))
        XCTAssertTrue(context.canAdoptDictation(in: NSRange(location: 0, length: 1)))
        let identity = context.documentGeneration
        context.apply(.dictationEnded)
        XCTAssertNil(context.recentEditRange)
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 0, length: 1)))
        XCTAssertEqual(context.documentGeneration, identity)
    }

    func testAdoptionRefusesMultiScalarOrNonPrintableErase() {
        var context = Context()
        context.apply(.text("👨‍👩‍👧", eligible: false))
        XCTAssertFalse(context.canAdoptDictation(in: NSRange(location: 0, length: context.document.utf16.count)))
        var tab = Context()
        tab.apply(.text("a\t", eligible: false))
        XCTAssertNil(tab.recentEditRange)
        var long = Context()
        long.apply(.text(String(repeating: "word ", count: 20), eligible: false))
        XCTAssertTrue(long.canAdoptDictation(in: NSRange(location: 0, length: 100)))
    }

    func testQuickTypeCorrectionAlsoRecordsRecentEdit() {
        var context = Context()
        context.apply(.text("teh ", eligible: true))
        let replacement = context.replacement(in: NSRange(location: 0, length: 3), with: "the", generation: context.generation)!
        XCTAssertEqual(replacement.replayRange, NSRange(location: 0, length: 4))
        context.apply(.correction(replacement))
        XCTAssertEqual(context.recentEditRange, NSRange(location: 0, length: 4))
    }

    func testTruncationCloses() {
        var context = Context()
        context.apply(.dictationText(String(repeating: "a", count: 4097)))
        XCTAssertNil(context.dictation)
        XCTAssertEqual(context.document.utf16.count, 2048)
    }

    func testCaretFollowsTypingAtEnd() {
        var context = Context()
        context.apply(.text("ls", eligible: true))
        XCTAssertEqual(context.caret, 2)
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)
        XCTAssertEqual(context.textBeforeCaret, "ls")
    }

    func testCaretStepsCountCharactersNotUTF16() {
        var context = Context()
        context.apply(.text("a👍b", eligible: true))
        XCTAssertEqual(context.caretSteps(to: 1), -2)
        context.apply(.moveCaret(to: 1))
        XCTAssertEqual(context.textBeforeCaret, "a")
        XCTAssertEqual(context.textAfterCaretUTF16Count, 3)
    }

    func testCaretRoundsPartialGraphemeAwayFromCaret() {
        var context = Context()
        context.apply(.text("a👍", eligible: true))
        XCTAssertEqual(context.caretSteps(to: 2), -1)
        context.apply(.moveCaret(to: 2))
        XCTAssertEqual(context.caret, 1)
        XCTAssertEqual(context.caretSteps(to: 2), 1)
        context.apply(.moveCaret(to: 2))
        XCTAssertEqual(context.caret, 3)
    }

    func testOvershootForgetsKnownText() {
        var context = Context()
        context.apply(.text("ab", eligible: true))
        let identity = context.documentGeneration
        XCTAssertEqual(context.caretSteps(to: -3), -5)
        context.apply(.moveCaret(to: -3))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.caret, 0)
        XCTAssertNotEqual(context.documentGeneration, identity)

        context.apply(.text("ab", eligible: true))
        context.apply(.moveCaret(to: 0))
        XCTAssertEqual(context.caretSteps(to: 5), 5)
        context.apply(.moveCaret(to: 5))
        XCTAssertEqual(context.document, "")
    }

    func testOvershootThenReverseStaysEmpty() {
        var context = Context()
        context.apply(.text("git ab", eligible: true))
        context.apply(.moveCaret(to: -4))
        XCTAssertEqual(context.caretSteps(to: 1), 1)
        context.apply(.moveCaret(to: 1))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.caret, 0)
    }

    func testOvershootOnEmptyDocumentKeepsIdentity() {
        var context = Context()
        let identity = context.documentGeneration
        let generation = context.generation
        XCTAssertEqual(context.caretSteps(to: -1), -1)
        XCTAssertEqual(context.caretSteps(to: 1), 1)
        context.apply(.moveCaret(to: -1))
        context.apply(.moveCaret(to: 1))
        XCTAssertEqual(context.documentGeneration, identity)
        XCTAssertEqual(context.generation, generation)
    }

    func testOvershootIsBounded() {
        var context = Context()
        context.apply(.text("ab", eligible: true))
        XCTAssertEqual(context.caretSteps(to: -10_000), -(2 + Context.caretSlack))
        XCTAssertEqual(context.caretSteps(to: Int.min), -(2 + Context.caretSlack))
        XCTAssertEqual(context.caretSteps(to: Int.max), Context.caretSlack)
    }

    func testInputOffsetsOnlyAllowSlackForExtensionMoves() {
        XCTAssertEqual(Context.inputOffsets(documentLength: 4, allowsCaretMoves: false), 0...4)
        XCTAssertEqual(Context.inputOffsets(documentLength: 4, allowsCaretMoves: true), -256...260)
    }

    func testMoveToCaretIsNoOp() {
        var context = Context()
        context.apply(.text("ls", eligible: true))
        let identity = context.documentGeneration
        let generation = context.generation
        let caret = context.caret
        XCTAssertEqual(context.caretSteps(to: caret), 0)
        XCTAssertFalse(context.apply(.moveCaret(to: caret)))
        XCTAssertEqual(context.documentGeneration, identity)
        XCTAssertEqual(context.generation, generation)
    }

    func testMoveRevokesCorrectionAuthority() {
        var context = Context()
        context.apply(.text("ls", eligible: true))
        context.apply(.moveCaret(to: 1))
        let range = NSRange(location: 0, length: 2)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
        XCTAssertNil(context.replacement(in: range, with: "cd", generation: context.generation))
        XCTAssertFalse(context.canAdoptDictation(in: range))

        var dictation = Context()
        dictation.apply(.dictationText("hi"))
        dictation.apply(.moveCaret(to: 1))
        XCTAssertNil(dictation.dictation)
    }

    func testMoveRequeriesOnlyWhenDocumentIdentityChanges() {
        let move = Context.Mutation.moveCaret(to: 1)
        for dictating in [false, true] {
            var context = Context()
            context.apply(dictating ? .dictationText("ab") : .text("ab", eligible: true))
            if dictating { context.apply(.dictationSettling) }
            let generation = context.generation
            let documentGeneration = context.documentGeneration
            context.apply(move)
            XCTAssertEqual(context.needsRequery(after: move, generation: generation,
                                               documentGeneration: documentGeneration, clearedSelection: false), dictating)
        }
    }

    func testTypingAtCaretKeepsTextAfterCaret() {
        var context = Context()
        context.apply(.text("abc", eligible: true))
        context.apply(.moveCaret(to: 1))
        let identity = context.documentGeneration
        context.apply(.text("X", eligible: true))
        XCTAssertEqual(context.document, "aXbc")
        XCTAssertEqual(context.caret, 2)
        XCTAssertEqual(context.textAfterCaretUTF16Count, 2)
        XCTAssertEqual(context.eligibleUTF16Count, 0)
        // A position cached past the caret would now point one character early.
        XCTAssertNotEqual(context.documentGeneration, identity)
    }

    func testControlTextAtCaretResets() {
        var context = Context()
        context.apply(.text("abc", eligible: true))
        context.apply(.moveCaret(to: 1))
        context.apply(.text("\t", eligible: false))
        XCTAssertEqual(context.document, "")
    }

    func testCaretWalkAcrossUncertainCharactersForgetsDocument() {
        for character in ["👍🏽", "🇺🇸", "\t"] {
            var context = Context()
            context.apply(.legacyDocument("a" + character + "b"))
            XCTAssertEqual(context.caretSteps(to: 1), -2)
            context.apply(.moveCaret(to: 1))
            XCTAssertEqual(context.document, "", character)
        }
    }

    func testBackspaceAtCaretKeepsTextAfterCaret() {
        var context = Context()
        context.apply(.text("abc", eligible: true))
        context.apply(.moveCaret(to: 2))
        context.apply(.backspace(eligible: true))
        XCTAssertEqual(context.document, "ac")
        XCTAssertEqual(context.caret, 1)
        context.apply(.moveCaret(to: 0))
        context.apply(.backspace(eligible: true))
        XCTAssertEqual(context.document, "ac")
        XCTAssertEqual(context.caret, 0)
    }

    func testBackspaceOverUncertainCharactersForgetsDocument() {
        for character in ["👍🏽", "\t"] {
            for after in ["", "b"] {
                var context = Context()
                let before = "a" + character
                context.apply(.legacyDocument(before + after))
                context.apply(.moveCaret(to: before.utf16.count))
                context.apply(.backspace(eligible: false))
                XCTAssertEqual(context.document, "")
                XCTAssertEqual(context.caret, 0)
            }
        }
    }

    func testMergedGraphemeAtCaretResets() {
        var context = Context()
        context.apply(.text("🇦", eligible: false))
        context.apply(.moveCaret(to: 0))
        context.apply(.text("🇺", eligible: false))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)

        context.apply(.text("🇺x🇦", eligible: false))
        context.apply(.moveCaret(to: 3))
        context.apply(.backspace(eligible: false))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)
    }

    func testSuffixOwnersDropTextAfterCaret() {
        var context = Context()
        context.apply(.text("abc", eligible: true))
        context.apply(.moveCaret(to: 1))
        context.apply(.text("\r", eligible: false))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)

        context.apply(.text("abc", eligible: true))
        context.apply(.moveCaret(to: 1))
        context.apply(.legacyDocument("a"))
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)

        context.apply(.legacyDocument("abc"))
        context.apply(.moveCaret(to: 1))
        context.apply(.dictationBegan)
        XCTAssertEqual(context.document, "a")
        XCTAssertEqual(context.textAfterCaretUTF16Count, 0)
        XCTAssertEqual(context.dictation?.regionStart, 1)
    }

    func testBoundDocumentKeepsCaret() {
        var context = Context()
        context.apply(.text(String(repeating: "a", count: 4000), eligible: true))
        context.apply(.moveCaret(to: 3990))
        context.apply(.text(String(repeating: "b", count: 200), eligible: true))
        XCTAssertEqual(context.document.utf16.count, 2048)
        XCTAssertEqual(context.textAfterCaretUTF16Count, 10)
        XCTAssertTrue(context.textBeforeCaret.hasSuffix("b"))
    }

    func testBoundDocumentResetsWhenCaretFallsOutsideSuffix() {
        var context = Context()
        context.apply(.text(String(repeating: "a", count: 4000), eligible: true))
        context.apply(.moveCaret(to: 100))
        context.apply(.text(String(repeating: "b", count: 200), eligible: false))
        XCTAssertEqual(context.document, "")
        XCTAssertEqual(context.caret, 0)
    }

    func testKeyboardExtensionInsertsLiteralText() throws {
        for (before, insert, after) in [("ls -", "--all", ""), ("cd /tmp/x", "/tmp/xyz", "!")] {
            var context = Context()
            context.apply(.text(before + after, eligible: false))
            context.apply(.moveCaret(to: before.utf16.count))
            let input = try XCTUnwrap(Context.keyboardExtensionInput(insert, allowsText: true))
            XCTAssertEqual(input.data, Data(insert.utf8))
            context.apply(input.mutation)
            XCTAssertEqual(context.document, before + insert + after)
            XCTAssertEqual(context.textBeforeCaret, before + insert)
        }
    }

    func testKeyboardExtensionNormalizesText() throws {
        let input = try XCTUnwrap(Context.keyboardExtensionInput("cafe\u{301}", allowsText: true))
        let expected = Array("café".utf8)
        XCTAssertEqual(Array(input.data), expected)

        var context = Context()
        context.apply(input.mutation)
        XCTAssertEqual(Array(context.document.utf8), expected)
    }

    func testKeyboardExtensionControlInputKeepsBytesAndResetsDocument() throws {
        let keys: [(String, [UInt8])] = [
            ("\u{1B}", [0x1B]), ("\t", [0x09]), ("\u{03}", [0x03]),
            ("\u{00}", [0x00]), ("\u{7F}", [0x7F]),
            ("\u{1B}[A", [0x1B, 0x5B, 0x41]), ("\u{1B}OB", [0x1B, 0x4F, 0x42]),
            ("\u{1B}[A\n", [0x1B, 0x5B, 0x41, 0x0A]),
            ("\u{1B}e\u{301}", [0x1B, 0x65, 0xCC, 0x81]),
        ]
        for (key, bytes) in keys {
            let input = try XCTUnwrap(Context.keyboardExtensionInput(key, allowsText: false))
            XCTAssertEqual(input.data, Data(bytes))
            for offset in [2, 4] {
                var context = Context()
                context.apply(.text("echo", eligible: false))
                context.apply(.moveCaret(to: offset))
                context.apply(input.mutation)
                XCTAssertEqual(context.document, "")
                XCTAssertEqual(context.caret, 0)
                XCTAssertEqual(context.textAfterCaretUTF16Count, 0)
            }
        }
    }

    func testKeyboardExtensionReplacesWholeDocumentFromMidLine() throws {
        for moveToEnd in [false, true] {
            var context = Context()
            context.apply(.text("echo hello", eligible: false))
            context.apply(.moveCaret(to: 5))
            let beforeCount = context.textBeforeCaret.count
            let afterCount = context.textAfterCaretUTF16Count
            XCTAssertEqual(beforeCount, 5)
            XCTAssertEqual(afterCount, 5)

            if moveToEnd {
                XCTAssertEqual(context.caretSteps(to: context.caret + afterCount), afterCount)
                context.apply(.moveCaret(to: context.caret + afterCount))
                for _ in 0..<(beforeCount + afterCount) { context.apply(.backspace(eligible: false)) }
            } else {
                for _ in 0..<beforeCount { context.apply(.backspace(eligible: false)) }
                XCTAssertEqual(context.document, "hello")
                XCTAssertEqual(context.caret, 0)
                for _ in 0..<afterCount {
                    context.apply(.moveCaret(to: context.caret + 1))
                    context.apply(.backspace(eligible: false))
                }
            }
            XCTAssertEqual(context.document, "")
            XCTAssertEqual(context.caret, 0)

            let replacement = try XCTUnwrap(Context.keyboardExtensionInput("echo HELLO", allowsText: true))
            XCTAssertEqual(replacement.data, Data("echo HELLO".utf8))
            context.apply(replacement.mutation)
            XCTAssertEqual(context.textBeforeCaret, "echo HELLO")
            XCTAssertEqual(context.textAfterCaretUTF16Count, 0)
        }
    }
}
