import Foundation
import XCTest

final class TerminalCorrectionContextTests: XCTestCase {
    private typealias Context = TerminalCorrectionContext

    private func bytes(_ replacement: Context.Replacement?) -> [UInt8]? {
        replacement.map { Array($0.payload) }
    }

    private func region(_ context: Context) -> NSRange? { context.dictationRegion }

    func testToolbarChordRequiresSingleCommittedASCIILetterOutsideDictation() {
        var context = Context()
        func accepts(_ text: String, modified: Bool = true, depth: Int = 0) -> Bool {
            context.isToolbarChordCommit(text, hasShortcutModifier: modified, dictationDeliveryDepth: depth)
        }
        XCTAssertTrue(accepts("c"))
        XCTAssertTrue(accepts("C"))
        XCTAssertFalse(accepts("c", modified: false))
        for text in ["", "ci", "c ", "ni hao", "词", "ç", "c\u{301}", "1", " ", "\n"] {
            XCTAssertFalse(accepts(text), text)
        }
        XCTAssertFalse(accepts("c", depth: 1))
        context.apply(.dictationBegan)
        XCTAssertFalse(accepts("c"))
    }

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

    // MARK: Keyboard extension corrections

    private struct ExtensionKeyboard {
        var context = Context()
        var bytes: [UInt8] = []
        var selection: NSRange?
        var selectedRanges: [NSRange] = []

        mutating func type(_ text: String) {
            for character in text {
                let key = String(character)
                context.apply(.text(key, eligible: false))
                bytes.append(contentsOf: key.utf8)
            }
        }

        func position(_ from: Int, _ delta: Int) -> Int? {
            Context.inputOffset(from: from, by: delta, documentLength: context.document.utf16.count,
                                caret: context.caret, allowsCaretMoves: true)
        }

        func read(_ lo: Int, _ hi: Int) -> String {
            let length = context.document.utf16.count
            let lower = min(max(lo, 0), length)
            let upper = min(max(hi, 0), length)
            let range = NSRange(location: lower, length: upper - lower)
            guard let indices = Context.range(range, in: context.document) else {
                XCTFail("Keyboard read split a character: \(range)")
                return ""
            }
            return String(context.document[indices])
        }

        mutating func select(_ location: Int, _ length: Int) {
            XCTAssertGreaterThanOrEqual(location, 0)
            let range = NSRange(location: location, length: length)
            selectedRanges.append(range)
            selection = context.keyboardExtensionDeletionCount(range) != nil ? range : nil
        }

        mutating func deleteBackward() {
            let count = selection.flatMap(context.keyboardExtensionDeletionCount) ?? 1
            selection = nil
            backspace(count)
        }

        mutating func insert(_ text: String) {
            let count = selection.flatMap(context.keyboardExtensionDeletionCount)
            selection = nil
            if let count { backspace(count) }
            if text == "\n" || text == "\r" {
                bytes.append(0x0D)
                context.apply(.reset)
            } else if let input = Context.keyboardExtensionInput(text, allowsText: true) {
                bytes.append(contentsOf: input.data)
                context.apply(input.mutation)
            } else {
                bytes.append(contentsOf: text.utf8)
                context.apply(.text(text, eligible: false))
            }
        }

        private mutating func backspace(_ count: Int) {
            for _ in 0..<count {
                bytes.append(0x7F)
                context.apply(.backspace(eligible: false))
            }
        }

        mutating func efkeyCorrect(to replacement: String) {
            for _ in 0..<512 {
                guard let p1 = position(context.caret, -1) else {
                    XCTFail("EFKey could not step back from the caret")
                    return
                }
                guard let p2 = position(p1, -1) else {
                    select(p1, 1)
                    deleteBackward()
                    insert(replacement)
                    return
                }
                let character = read(p2, p1)
                select(p2, 2)
                deleteBackward()
                insert(character)
            }
            XCTFail("EFKey never reached the start of the document")
        }
    }

    private func shellLine(_ bytes: [UInt8]) -> (line: String, cursor: Int) {
        var line: [Character] = []
        var cursor = 0
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 0x7F:
                if cursor > 0 {
                    cursor -= 1
                    line.remove(at: cursor)
                }
                index += 1
            case 0x0D:
                line.removeAll()
                cursor = 0
                index += 1
            case 0x1B:
                guard bytes.count - index >= 3, bytes[index + 1] == 0x5B else {
                    XCTFail("Expected a cursor escape at byte \(index)")
                    return (String(line), cursor)
                }
                switch bytes[index + 2] {
                case 0x44: cursor = max(cursor - 1, 0)
                case 0x43: cursor = min(cursor + 1, line.count)
                default:
                    XCTFail("Unexpected cursor escape at byte \(index)")
                    return (String(line), cursor)
                }
                index += 3
            case 0x20...0x7E, 0x80...0xFF:
                let start = index
                while index < bytes.count, bytes[index] >= 0x20, bytes[index] != 0x7F { index += 1 }
                guard let text = String(bytes: bytes[start..<index], encoding: .utf8) else {
                    XCTFail("Invalid UTF-8 at byte \(start)")
                    return (String(line), cursor)
                }
                line.insert(contentsOf: text, at: cursor)
                cursor += text.count
            default:
                XCTFail("Unexpected control byte at \(index)")
                return (String(line), cursor)
            }
        }
        return (String(line), cursor)
    }

    private func walkBytes(typed: String, replacement: String) -> [UInt8] {
        let characters = Array(typed)
        var bytes: [UInt8] = []
        for index in stride(from: characters.count - 2, through: 0, by: -1) {
            bytes.append(contentsOf: [0x7F, 0x7F])
            bytes.append(contentsOf: String(characters[index]).utf8)
        }
        bytes.append(0x7F)
        bytes.append(contentsOf: replacement.utf8)
        return bytes
    }

    func testKeyboardExtensionDeletionCountsCharactersEndingAtCaret() {
        var context = Context()
        let cases: [(String, Int, [(Int, Int, Int?)])] = [
            ("Workinf ", 8, [(6, 2, 2), (7, 1, 1), (5, 2, nil), (8, 0, nil), (-1, 2, nil), (0, 9, nil),
                             (1, Int.max, nil)]),
            ("ok 👍", 5, [(3, 2, 1)]),
            ("ok 👍🏽", 7, [(3, 4, 1), (2, 5, 2), (4, 2, nil), (4, 3, nil), (5, 2, nil)]),
            ("echo hello", 5, [(3, 2, 2), (3, 3, nil)]),
        ]
        for (text, caret, ranges) in cases {
            context.apply(.legacyDocument(text))
            if context.caret != caret { context.apply(.moveCaret(to: caret)) }
            for (location, length, expected) in ranges {
                let range = NSRange(location: location, length: length)
                XCTAssertEqual(context.keyboardExtensionDeletionCount(range), expected, "\(text) \(range)")
            }
        }
    }

    func testKeyboardExtensionPositionsStopAtDocumentStartExceptFromCaret() {
        let moves: [(from: Int, delta: Int, length: Int, caret: Int, allowed: Bool, expected: Int?)] = [
            (0, -1, 1, 1, true, nil),
            (1, -1, 1, 1, true, 0),
            (0, -1, 0, 0, true, -1),
            (0, -1, 3, 0, true, -1),
            (-1, -1, 0, 0, true, nil),
            (-1, 1, 0, 0, true, 0),
            (0, -300, 0, 0, true, nil),
            (3, 5, 3, 3, true, 8),
            (Int.max, 1, 3, 3, true, nil),
            (0, -1, 0, 0, false, nil),
        ]
        for move in moves {
            let offset = Context.inputOffset(from: move.from, by: move.delta, documentLength: move.length,
                                             caret: move.caret, allowsCaretMoves: move.allowed)
            XCTAssertEqual(offset, move.expected, "\(move)")
        }
    }

    func testEFKeyCorrectionWalkReplacesWord() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf ")
        keyboard.efkeyCorrect(to: "Working ")

        let expected: [UInt8] = [
            0x7F, 0x7F, 0x66, 0x7F, 0x7F, 0x6E, 0x7F, 0x7F, 0x69, 0x7F, 0x7F, 0x6B,
            0x7F, 0x7F, 0x72, 0x7F, 0x7F, 0x6F, 0x7F, 0x7F, 0x57, 0x7F,
        ]
        XCTAssertEqual(keyboard.bytes, Array("Workinf ".utf8) + expected + Array("Working ".utf8))
        XCTAssertEqual(keyboard.bytes, Array("Workinf ".utf8) + walkBytes(typed: "Workinf ", replacement: "Working "))
        let ranges = (0...6).reversed().map { NSRange(location: $0, length: 2) }
        XCTAssertEqual(keyboard.selectedRanges, ranges + [NSRange(location: 0, length: 1)])
        XCTAssertEqual(keyboard.context.document, "Working ")
        XCTAssertEqual(keyboard.context.caret, 8)
        XCTAssertEqual(keyboard.context.textAfterCaretUTF16Count, 0)
        let shell = shellLine(keyboard.bytes)
        XCTAssertEqual(shell.line, "Working ")
        XCTAssertEqual(shell.cursor, 8)
    }

    func testEFKeyCorrectsContractionWithCurlyApostrophe() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Dont")
        keyboard.efkeyCorrect(to: "Don’t ")

        XCTAssertEqual(keyboard.bytes, [
            0x44, 0x6F, 0x6E, 0x74, 0x7F, 0x7F, 0x6E, 0x7F, 0x7F, 0x6F, 0x7F, 0x7F, 0x44, 0x7F,
            0x44, 0x6F, 0x6E, 0xE2, 0x80, 0x99, 0x74, 0x20,
        ])
        XCTAssertEqual(keyboard.context.document, "Don’t ")
        XCTAssertEqual(shellLine(keyboard.bytes).line, "Don’t ")

        var selectionAtEnd = keyboard
        selectionAtEnd.select(4, 2)
        selectionAtEnd.deleteBackward()
        XCTAssertEqual(Array(selectionAtEnd.bytes.dropFirst(keyboard.bytes.count)), [0x7F, 0x7F])
        XCTAssertEqual(selectionAtEnd.context.document, "Don’")

        keyboard.deleteBackward()
        let beforeSelection = keyboard.bytes.count
        keyboard.select(3, 2)
        keyboard.deleteBackward()
        XCTAssertEqual(Array(keyboard.bytes.dropFirst(beforeSelection)), [0x7F, 0x7F])
        XCTAssertEqual(keyboard.context.document, "Don")
    }

    func testEFKeyCorrectionRewritesEarlierWords() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Lets letss ")
        keyboard.efkeyCorrect(to: "Let’s let’s ")

        XCTAssertEqual(keyboard.bytes.filter { $0 == 0x7F }.count, 21)
        XCTAssertEqual(keyboard.bytes, Array("Lets letss ".utf8) + walkBytes(typed: "Lets letss ", replacement: "Let’s let’s "))
        XCTAssertEqual(keyboard.context.document, "Let’s let’s ")
        XCTAssertEqual(shellLine(keyboard.bytes).line, "Let’s let’s ")
    }

    func testEFKeyCorrectionNeverLeavesExtraLetters() {
        var contraction = ExtensionKeyboard()
        contraction.type("lets letss ")
        contraction.efkeyCorrect(to: "let’s less ")
        XCTAssertEqual(shellLine(contraction.bytes).line, "let’s less ")

        var word = ExtensionKeyboard()
        word.type("juss ")
        word.efkeyCorrect(to: "just ")
        let expected: [UInt8] = [0x7F, 0x7F, 0x73, 0x7F, 0x7F, 0x73, 0x7F, 0x7F, 0x75, 0x7F, 0x7F, 0x6A, 0x7F]
        XCTAssertEqual(word.bytes, Array("juss ".utf8) + expected + Array("just ".utf8))
        XCTAssertEqual(shellLine(word.bytes).line, "just ")
        for length in 0...word.bytes.count {
            XCTAssertNotEqual(shellLine(Array(word.bytes.prefix(length))).line, "jusss")
        }
    }

    func testEFKeyUndoRestoresTypedWord() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf ")
        keyboard.efkeyCorrect(to: "Working ")
        let beforeUndo = keyboard.bytes.count

        keyboard.efkeyCorrect(to: "Workinf")

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(beforeUndo)), walkBytes(typed: "Working ", replacement: "Workinf"))
        XCTAssertEqual(keyboard.context.document, "Workinf")
        XCTAssertEqual(keyboard.context.caret, 7)
        let shell = shellLine(keyboard.bytes)
        XCTAssertEqual(shell.line, "Workinf")
        XCTAssertEqual(shell.cursor, 7)
    }

    func testKeyboardExtensionSingleCharacterSelectionIsPlainBackspace() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf ")
        keyboard.select(7, 1)
        XCTAssertEqual(keyboard.selection, NSRange(location: 7, length: 1))
        keyboard.deleteBackward()

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(8)), [0x7F])
        XCTAssertEqual(keyboard.context.document, "Workinf")
    }

    func testEFKeyCorrectsBeforeReturn() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf")
        keyboard.efkeyCorrect(to: "Working")
        XCTAssertEqual(keyboard.selectedRanges.first, NSRange(location: 5, length: 2))
        XCTAssertEqual(shellLine(keyboard.bytes).line, "Working")

        keyboard.insert("\n")

        XCTAssertEqual(keyboard.bytes, Array("Workinf".utf8) + walkBytes(typed: "Workinf", replacement: "Working") + [0x0D])
        XCTAssertEqual(shellLine(keyboard.bytes).line, "")
        XCTAssertEqual(keyboard.context.document, "")
        XCTAssertEqual(keyboard.context.caret, 0)
    }

    func testKeyboardExtensionSuggestionSuffixIsLiteral() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workin")
        keyboard.insert("fworking ")

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(6)), Array("fworking ".utf8))
        XCTAssertEqual(keyboard.context.document, "Workinfworking ")
    }

    func testKeyboardExtensionCorrectionMidLineKeepsTextAfterCaret() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("echo hellp world")
        keyboard.context.apply(.moveCaret(to: 10))
        for _ in 0..<6 { keyboard.bytes.append(contentsOf: [0x1B, 0x5B, 0x44]) }
        let beforeCorrection = keyboard.bytes.count

        keyboard.efkeyCorrect(to: "echo hello")

        XCTAssertEqual(keyboard.context.document, "echo hello world")
        XCTAssertEqual(keyboard.context.textAfterCaretUTF16Count, 6)
        XCTAssertEqual(Array(keyboard.bytes.dropFirst(beforeCorrection)), walkBytes(typed: "echo hellp", replacement: "echo hello"))
        let shell = shellLine(keyboard.bytes)
        XCTAssertEqual(shell.line, "echo hello world")
        XCTAssertEqual(shell.cursor, 10)
    }

    func testKeyboardExtensionSelectionAwayFromCaretIsOneBackspace() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf ")
        keyboard.select(5, 2)
        XCTAssertNil(keyboard.selection)
        keyboard.deleteBackward()

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(8)), [0x7F])
        XCTAssertEqual(keyboard.context.document, "Workinf")
    }

    func testKeyboardExtensionTypingOverSelectionReplacesIt() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("cd /tmp ")
        keyboard.select(4, 4)
        keyboard.insert("var ")

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(8)), [0x7F, 0x7F, 0x7F, 0x7F] + Array("var ".utf8))
        XCTAssertNil(keyboard.selection)
        XCTAssertEqual(keyboard.context.document, "cd /var ")
        XCTAssertEqual(shellLine(keyboard.bytes).line, "cd /var ")
    }

    func testKeyboardExtensionSelectionOverComplexEmojiForgetsDocument() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("ok 👍🏽")
        let beforeDeletion = keyboard.bytes.count
        keyboard.select(2, 5)
        keyboard.deleteBackward()

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(beforeDeletion)), [0x7F, 0x7F])
        XCTAssertEqual(keyboard.context.document, "")
        XCTAssertEqual(keyboard.context.caret, 0)
        XCTAssertEqual(keyboard.read(-1, 0), "")
    }

    func testKeyboardExtensionSelectionGoesStaleWithDocument() {
        var keyboard = ExtensionKeyboard()
        keyboard.type("Workinf ")
        let range = NSRange(location: 6, length: 2)
        keyboard.select(range.location, range.length)
        XCTAssertEqual(keyboard.context.keyboardExtensionDeletionCount(range), 2)

        keyboard.context.apply(.reset)
        XCTAssertNil(keyboard.context.keyboardExtensionDeletionCount(range))
        keyboard.deleteBackward()

        XCTAssertEqual(Array(keyboard.bytes.dropFirst(8)), [0x7F])
        XCTAssertNil(keyboard.selection)
        XCTAssertEqual(keyboard.context.document, "")
    }

    func testEFKeyWalkStopsAtDocumentReset() {
        var keyboard = ExtensionKeyboard()
        keyboard.bytes.append(contentsOf: "git status".utf8)
        keyboard.context.apply(.reset)
        keyboard.type(" --shrot ")
        keyboard.efkeyCorrect(to: " --short ")

        XCTAssertEqual(keyboard.bytes.filter { $0 == 0x7F }.count, 17)
        XCTAssertEqual(keyboard.context.document, " --short ")
        XCTAssertEqual(shellLine(keyboard.bytes).line, "git status --short ")
    }

    func testEFKeyWalkStopsAfterEmoji() {
        for emoji in ["❤️", "👍"] {
            var keyboard = ExtensionKeyboard()
            keyboard.type("hi ")
            keyboard.insert(emoji)
            keyboard.type("workinf ")

            keyboard.efkeyCorrect(to: "working ")

            XCTAssertEqual(keyboard.context.document, "working ", emoji)
            XCTAssertEqual(shellLine(keyboard.bytes).line, "hi \(emoji)working ", emoji)
        }
    }

    func testEFKeyWalkNeverSelectsBeforeDocumentStart() {
        for text in ["W ", "a", "Workinf "] {
            var keyboard = ExtensionKeyboard()
            keyboard.type(text)
            keyboard.efkeyCorrect(to: "X ")

            XCTAssertTrue(keyboard.selectedRanges.allSatisfy { $0.location >= 0 })
            XCTAssertEqual(keyboard.selectedRanges.count, text.count)
            XCTAssertEqual(keyboard.selectedRanges.last, NSRange(location: 0, length: 1))
            XCTAssertEqual(keyboard.context.document, "X ")
        }
    }
}
