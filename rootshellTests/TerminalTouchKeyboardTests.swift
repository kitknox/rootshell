import CoreGraphics
import Observation
import XCTest
#if canImport(UIKit)
import UIKit
#endif

final class TerminalTouchKeyboardTests: XCTestCase {
    private typealias Model = TerminalTouchKeyboardModel

    private final class KeyboardState {
        var presentation = Model.PresentationState()
    }

    func testKeyboardStateIsSharedAcrossTabsByDefault() {
        var store = Model.StateStore<KeyboardState>()
        let first = store.state(tabID: UUID(), perTab: false) { KeyboardState() }
        first.presentation.toolPage = .shortcuts
        first.presentation.preset = .vim
        first.presentation.toolbarDrawer = .stacked(2)
        let second = store.state(tabID: UUID(), perTab: false) { KeyboardState() }
        XCTAssertTrue(first === second)
        XCTAssertEqual(second.presentation.toolPage, .shortcuts)
        XCTAssertEqual(second.presentation.preset, .vim)
        XCTAssertEqual(second.presentation.toolbarDrawer, .stacked(2))
    }

    func testDuoFrontDisplayHeightFollowsInnerUntilSet() {
        XCTAssertEqual(Model.Height.resolved(inner: .large, front: .small, isFrontDisplay: false), .large)
        XCTAssertEqual(Model.Height.resolved(inner: .large, front: nil, isFrontDisplay: true), .large)
        XCTAssertEqual(Model.Height.resolved(inner: .large, front: .small, isFrontDisplay: true), .small)
    }

    func testSeparateKeyboardStateFollowsTabsRatherThanPanes() {
        var store = Model.StateStore<KeyboardState>()
        let tab = UUID()
        let firstPane = store.state(tabID: tab, perTab: true) { KeyboardState() }
        firstPane.presentation.page = .symbols
        firstPane.presentation.toolPage = .navigation
        let otherTab = store.state(tabID: UUID(), perTab: true) { KeyboardState() }
        XCTAssertFalse(firstPane === otherTab)
        XCTAssertEqual(otherTab.presentation.page, .letters)
        XCTAssertEqual(otherTab.presentation.toolPage, .typing)
        let secondPane = store.state(tabID: tab, perTab: true) { KeyboardState() }
        XCTAssertTrue(firstPane === secondPane)
        XCTAssertEqual(secondPane.presentation.page, .symbols)
    }

    func testKeyboardStateDoesNotCrossWindows() {
        var firstWindow = Model.StateStore<KeyboardState>()
        var secondWindow = Model.StateStore<KeyboardState>()
        let first = firstWindow.state(tabID: nil, perTab: false) { KeyboardState() }
        first.presentation.preset = .emacs
        let second = secondWindow.state(tabID: nil, perTab: false) { KeyboardState() }
        XCTAssertFalse(first === second)
        XCTAssertEqual(second.presentation.preset, .shell)
    }

    func testChangingStateScopeKeepsLastDisplayedChoices() {
        var store = Model.StateStore<KeyboardState>()
        let firstTab = UUID(), secondTab = UUID()
        func copy(_ source: KeyboardState, _ destination: KeyboardState) {
            destination.presentation = source.presentation
        }
        let shared = store.activate(tabID: firstTab, perTab: false, make: { KeyboardState() }, copyChoices: copy)
        shared.presentation.preset = .vim
        let first = store.activate(tabID: firstTab, perTab: true, make: { KeyboardState() }, copyChoices: copy)
        XCTAssertFalse(first === shared)
        XCTAssertEqual(first.presentation.preset, .vim)
        let second = store.activate(tabID: secondTab, perTab: true, make: { KeyboardState() }, copyChoices: copy)
        XCTAssertEqual(second.presentation.preset, .shell)
        second.presentation.preset = .nano
        let merged = store.activate(tabID: secondTab, perTab: false, make: { KeyboardState() }, copyChoices: copy)
        XCTAssertTrue(merged === shared)
        XCTAssertEqual(merged.presentation.preset, .nano)
        XCTAssertEqual(first.presentation.preset, .vim)
    }

    func testTabHandoffPreservesStickyModifiersAndScrollButReleasesHeldKeys() {
        var state = Model.PresentationState()
        state.modifiers.begin(.control)
        state.modifiers.end(.control, at: 1)
        state.modifiers.begin(.shift)
        state.modifiers.end(.shift, at: 2)
        state.modifiers.begin(.shift)
        state.modifiers.end(.shift, at: 2.2)
        state.modifiers.begin(.alt)
        state.drawerOffset = CGPoint(x: 0, y: 120)
        state.toolbarOffsets = [0: CGPoint(x: 80, y: 0)]
        let saved = state.suspendingInput()
        XCTAssertTrue(saved.modifiers.oneShot.contains(.control))
        XCTAssertTrue(saved.modifiers.locked.contains(.shift))
        XCTAssertFalse(saved.modifiers.isActive(.alt))
        XCTAssertEqual(saved.drawerOffset, state.drawerOffset)
        XCTAssertEqual(saved.toolbarOffsets, state.toolbarOffsets)
        XCTAssertTrue(state.modifiers.isActive(.alt), "Saving must not mutate the outgoing value")
    }

    /// Production hit geometry, including row touch correction.
    private func geometry(width: Double = 390, page: Model.Page = .letters, typingTop: Double = 0,
                          overhang: CGFloat = 0, touchCorrection: Bool = true,
                          layout: Model.Layout = .us) -> Model.TypingGeometry {
        let keys = Model.rows(page: page, layout: layout)
        let frames = rowFrames(keys, width: width, top: typingTop)
        return Model.typingGeometry(keys: keys, frames: frames, minX: 0, width: width, overhang: overhang,
                                    touchCorrection: touchCorrection)
    }

    func testSmallDriftAcrossLetterBoundaryKeepsOriginalSelectionAtRelease() {
        let g = geometry()
        let point = CGPoint(x: g.targets[0].frame.maxX - 1, y: 27)
        var contact = Model.TouchSelection(point: point, selected: 0, modifiers: 0)
        let end = CGPoint(x: point.x + 8, y: point.y + 8)
        XCTAssertFalse(contact.move(to: end, in: g, dockedPad: false))
        XCTAssertEqual(g.hit(at: end), 1)
        XCTAssertEqual(contact.finish(at: end, in: g, dockedPad: false), 0)
        XCTAssertNil(contact.finish(at: end, in: g, dockedPad: false))
    }

    func testSlideThresholdsUseLargestAxisAndResetAnchor() {
        let g = geometry()
        let point = CGPoint(x: g.targets[0].frame.maxX - 1, y: 27)
        var contact = Model.TouchSelection(point: point, selected: 0, modifiers: 0)
        XCTAssertFalse(contact.move(to: CGPoint(x: point.x + 17.9, y: point.y + 17.9), in: g, dockedPad: false))
        let slide = CGPoint(x: point.x + 18, y: point.y)
        XCTAssertTrue(contact.move(to: slide, in: g, dockedPad: false))
        XCTAssertEqual(contact.selected, 1)
        XCTAssertEqual(contact.anchor, slide)
        XCTAssertFalse(contact.move(to: CGPoint(x: slide.x + 11.9, y: slide.y), in: g, dockedPad: false))
        XCTAssertTrue(contact.move(to: CGPoint(x: slide.x + 12, y: slide.y), in: g, dockedPad: false))
    }

    func testFinalReleaseCanCompleteAnIntentionalSlide() {
        let g = geometry()
        var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 8)
        XCTAssertEqual(contact.finish(at: CGPoint(x: 60, y: 27), in: g, dockedPad: false), 1)
        XCTAssertTrue(contact.dragged)
        XCTAssertEqual(contact.modifiers, 8)
    }

    func testDockedTabletUsesLargerSlideThresholds() {
        let g = geometry(width: 1024)
        var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 0)
        XCTAssertFalse(contact.move(to: CGPoint(x: 61.9, y: 27), in: g, dockedPad: true))
        XCTAssertTrue(contact.move(to: CGPoint(x: 62, y: 27), in: g, dockedPad: true))
        XCTAssertFalse(contact.move(to: CGPoint(x: 95.9, y: 27), in: g, dockedPad: true))
        XCTAssertTrue(contact.move(to: CGPoint(x: 96, y: 27), in: g, dockedPad: true))
    }

    func testReleaseOnActionKeyDoesNotEmitText() {
        let g = geometry()
        for end in [CGPoint(x: 10, y: 135), CGPoint(x: 380, y: 135), CGPoint(x: 380, y: 189)] {
            var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 0)
            XCTAssertNil(contact.finish(at: end, in: g, dockedPad: false))
            XCTAssertTrue(contact.consumed)
        }
    }

    func testReleaseOutsideTypingAreaKeepsLastKey() {
        let g = geometry()
        for end in [CGPoint(x: -1, y: 27), CGPoint(x: 20, y: -1), CGPoint(x: 20, y: -40)] {
            var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 0)
            XCTAssertEqual(contact.finish(at: end, in: g, dockedPad: false), 0)
            XCTAssertTrue(contact.consumed)
        }
        let space = g.targets.firstIndex { $0.key.action == .text(" ") }!
        var contact = Model.TouchSelection(point: CGPoint(x: 195, y: 189), selected: space, modifiers: 0)
        XCTAssertEqual(contact.finish(at: CGPoint(x: 195, y: 230), in: g, dockedPad: false), space)
    }

    func testTopRowClaimsOverhangAboveIt() {
        let g = geometry(typingTop: 48, overhang: Model.topRowOverhang)
        XCTAssertEqual(g.hit(at: CGPoint(x: 20, y: 48 - Model.topRowOverhang + 0.5)), 0)
        XCTAssertNil(g.hit(at: CGPoint(x: 20, y: 48 - Model.topRowOverhang - 0.5)))
    }

    func testTouchJumpSeparatesMergedTapsFromMovement() {
        XCTAssertFalse(Model.isTouchJump(from: CGPoint(x: 20, y: 27), to: CGPoint(x: 60, y: 27)))
        XCTAssertFalse(Model.isTouchJump(from: CGPoint(x: 20, y: 27), to: CGPoint(x: 80, y: 27)))
        XCTAssertTrue(Model.isTouchJump(from: CGPoint(x: 20, y: 27), to: CGPoint(x: 370, y: 27)))
        XCTAssertTrue(Model.isTouchJump(from: CGPoint(x: 20, y: 27), to: CGPoint(x: 70, y: 70)))
    }

    func testCancelledAndEarlyCommittedContactsCannotEmitAgain() {
        let g = geometry()
        var first = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 1)
        var second = Model.TouchSelection(point: CGPoint(x: 60, y: 27), selected: 1, modifiers: 1)
        var output: [Int] = []
        output.append(first.takeSelection()!)
        output.append(second.finish(at: CGPoint(x: 60, y: 27), in: g, dockedPad: false)!)
        XCTAssertNil(first.finish(at: CGPoint(x: 20, y: 27), in: g, dockedPad: false))
        XCTAssertEqual(output, [0, 1])
        var cancelled = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 0)
        XCTAssertNil(cancelled.finish(at: CGPoint(x: 20, y: 27), in: g, dockedPad: false, cancelled: true))
        XCTAssertNil(cancelled.takeSelection())
    }

    func testLeavingAndReenteringTypingAreaCanSelectAgain() {
        let g = geometry()
        var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 27), selected: 0, modifiers: 0)
        // Returning true lets the view cancel pending hold actions.
        XCTAssertTrue(contact.move(to: CGPoint(x: -30, y: 27), in: g, dockedPad: false))
        XCTAssertEqual(contact.selected, 0)
        XCTAssertTrue(contact.dragged)
        contact.move(to: CGPoint(x: 60, y: 27), in: g, dockedPad: false)
        XCTAssertEqual(contact.finish(at: CGPoint(x: 60, y: 27), in: g, dockedPad: false), 1)
    }

    func testTopRowDriftAboveTypingAreaStillTypesAtRollover() {
        let g = geometry()
        var contact = Model.TouchSelection(point: CGPoint(x: 20, y: 2), selected: 0, modifiers: 0)
        XCTAssertFalse(contact.move(to: CGPoint(x: 20, y: -2), in: g, dockedPad: false))
        XCTAssertEqual(contact.selected, 0)
        XCTAssertEqual(contact.finish(at: contact.latestPoint, in: g, dockedPad: false), 0)
    }

    func testHitTargetsRecoverMarginsButNeverCrossActionCellsOrBounds() {
        let g = geometry()
        XCTAssertEqual(g.hit(at: CGPoint(x: 0, y: 27)), 0)
        XCTAssertEqual(g.hit(at: CGPoint(x: 8, y: 81)), 10)
        XCTAssertNil(g.hit(at: CGPoint(x: 0, y: 81)))
        XCTAssertNil(g.hit(at: CGPoint(x: CGFloat.nan, y: 20)))
        XCTAssertNil(g.textHit(at: CGPoint(x: 10, y: 135)))
        for width in [320.0, 375, 393, 440, 744, 1024] {
            for page in Model.Page.allCases {
                let layout = geometry(width: width, page: page)
                for (index, target) in layout.targets.enumerated() {
                    XCTAssertEqual(layout.hit(at: CGPoint(x: target.frame.midX, y: target.frame.midY)), index)
                }
            }
        }
    }

    func testPredictionOnlyChangesAmbiguousNeighboringLetterTaps() {
        let g = geometry()
        let prior = Model.LetterPrior(prefix: "th", completions: ["the", "there", "them", "then"])
        let w = g.targets[1].frame, e = g.targets[2].frame
        let boundary = CGPoint(x: w.maxX - 0.5, y: w.midY)
        XCTAssertEqual(g.hit(at: boundary), 1)
        XCTAssertEqual(g.predictedHit(at: boundary, prior: prior), 2)
        XCTAssertEqual(g.predictedHit(at: boundary, prior: nil), 1)
        XCTAssertEqual(g.predictedHit(at: boundary, prior: .init(prefix: "th", completions: [])), 1)
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: w.midX, y: w.midY), prior: prior), 1)
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: e.midX, y: e.midY), prior: prior), 2)
        for target in g.targets where target.key.letter == nil {
            let point = CGPoint(x: target.frame.minX + 0.5, y: target.frame.midY)
            XCTAssertEqual(g.predictedHit(at: point, prior: prior), g.hit(at: point))
        }
    }

    func testPredictionReachScalesWithPriorStrengthButNeverEntersTheCore() {
        let g = geometry()
        let w = g.targets[1].frame
        let strong = Model.LetterPrior(prefix: "th", completions: ["the", "there", "them", "then"])
        let weak = Model.LetterPrior(prefix: "th", completions: ["the", "thw"])
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: w.maxX - 0.5, y: w.midY), prior: weak), 2)
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: w.maxX - 4, y: w.midY), prior: weak), 1)
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: w.maxX - 4, y: w.midY), prior: strong), 2)
        let core = CGPoint(x: w.maxX - w.width * 0.25 - 0.5, y: w.midY)
        XCTAssertEqual(g.predictedHit(at: core, prior: strong), 1)
    }

    func testRowChangeNeedsDeeperSlideThanColumnChange() {
        let g = geometry()
        var contact = Model.TouchSelection(point: CGPoint(x: 40, y: 27), selected: 0, modifiers: 0)
        XCTAssertFalse(contact.move(to: CGPoint(x: 40, y: 66), in: g, dockedPad: false))
        XCTAssertEqual(contact.selected, 0)
        XCTAssertTrue(contact.move(to: CGPoint(x: 40, y: 80), in: g, dockedPad: false))
        XCTAssertEqual(contact.selected, 10)
    }

    func testPredictionCannotPullFromDistantKeysOrOverrideDeliberateSlides() {
        let g = geometry()
        let prior = Model.LetterPrior(prefix: "th", completions: ["the", "there", "them"])
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: 3, y: 27), prior: prior), 0)
        let point = CGPoint(x: g.targets[1].frame.maxX - 0.5, y: 27)
        var contact = Model.TouchSelection(point: point, selected: g.predictedHit(at: point, prior: prior)!, modifiers: 0)
        XCTAssertEqual(contact.finish(at: CGPoint(x: point.x - 18, y: 27), in: g, dockedPad: false), 1)
    }

    func testPredictionReachesVisibleKeyEdgesAcrossPhoneWidths() {
        let prior = Model.LetterPrior(prefix: "th", completions: ["the", "there", "them", "then"])
        for width in [320.0, 390, 430] {
            let g = geometry(width: width)
            let w = g.targets[1].frame
            for miss in [2.0, 4.0] {
                let point = CGPoint(x: w.maxX - miss, y: w.midY)
                XCTAssertEqual(g.hit(at: point), 1)
                XCTAssertEqual(g.predictedHit(at: point, prior: prior), 2, "width=\(width), miss=\(miss)")
            }
            let interior = CGPoint(x: w.maxX - 7, y: w.midY)
            XCTAssertEqual(g.predictedHit(at: interior, prior: prior), 1)
            for (index, target) in g.targets.enumerated() {
                let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                XCTAssertEqual(g.predictedHit(at: center, prior: prior), index)
            }
        }
    }

    func testPredictionCanResolveAnAdjacentRowWithoutPullingDistantLetters() {
        let g = geometry()
        let w = g.targets[1].frame
        let point = CGPoint(x: w.midX, y: w.maxY + 4)
        let prior = Model.LetterPrior(prefix: "ne", completions: ["new", "news"])
        XCTAssertNotEqual(g.hit(at: point), 1)
        XCTAssertEqual(g.predictedHit(at: point, prior: prior), 1)
        let unrelated = Model.LetterPrior(prefix: "th", completions: ["the", "there"])
        XCTAssertEqual(g.predictedHit(at: point, prior: unrelated), g.hit(at: point))
    }

    func testPredictionContextRejectsCodeAndUppercaseTokens() {
        for text in ["/usr/bi", "--ver", "$PA", "my_var", "git.st", "camelCase", "PATH", "g2", "🙂ab", String(repeating: "a", count: 33)] {
            var context = Model.PredictionContext()
            context.append(text)
            XCTAssertNil(context.snapshot, text)
        }
        for text in ["th", "Th", "please explain th"] {
            var context = Model.PredictionContext()
            context.append(text)
            XCTAssertEqual(context.snapshot.flatMap { Model.Layout.us.predictionPrefix($0.token) }, "th")
        }
    }

    func testPredictionPrefixesKeepToTheLayoutsLetters() {
        func prefix(_ text: String, _ layout: Model.Layout) -> String? {
            var context = Model.PredictionContext()
            context.append(text)
            return context.snapshot.flatMap { layout.predictionPrefix($0.token) }
        }
        XCTAssertEqual(prefix("Приві", .ukrainian), "приві")
        // ї, ґ and the apostrophe are long-press letters, and the apostrophe has no case.
        XCTAssertEqual(prefix("їжа", .ukrainian), "їжа")
        XCTAssertEqual(prefix("ґан", .ukrainian), "ґан")
        XCTAssertEqual(prefix("пʼя", .ukrainian), "пʼя")
        XCTAssertNil(prefix("ʼя", .ukrainian))
        // The ASCII quote is the shell's; another alphabet's letter is no Ukrainian word.
        XCTAssertNil(prefix("п'я", .ukrainian))
        XCTAssertNil(prefix("сын", .ukrainian))
        XCTAssertNil(prefix("gitпр", .ukrainian))
        XCTAssertNil(prefix("git", .ukrainian))
        XCTAssertEqual(prefix("Über", .german), "über")
        XCTAssertEqual(prefix("straße", .german), "straße")
        XCTAssertEqual(prefix("łód", .polish), "łód")
        XCTAssertNil(prefix("привіт", .german))
        // Turkish lowercases its own way; elsewhere İ has no single lowercase letter.
        XCTAssertEqual(prefix("Isı", .turkish), "ısı")
        XCTAssertEqual(prefix("İs", .turkish), "is")
        XCTAssertNil(prefix("İs", .german))
        // English stays ASCII.
        XCTAssertNil(prefix("café", .us))
        XCTAssertNil(prefix("über", .englishQWERTZ))
        for layout in [Model.Layout.ukrainian, .german, .turkish] {
            for text in ["/usr/bi", "--ver", "$PA", "my_var", "git.st", "camelCase", "PATH", "g2", "приВіт", "ПРИВІТ", "🙂ab"] {
                XCTAssertNil(prefix(text, layout), "\(layout) \(text)")
            }
        }
    }

    func testPredictionWeighsCompletionsInTheLayoutsLetters() {
        let prior = Model.LetterPrior(
            prefix: "приві", completions: ["привід", "Привіт", "привітати", "привіт", "privit", "приві", "привіт!"],
            layout: .ukrainian)
        // The first word outweighs the next two; a repeat, another alphabet and a non-word count for nothing.
        XCTAssertGreaterThan(prior.weight(for: "д"), prior.weight(for: "т"))
        XCTAssertGreaterThan(prior.weight(for: "т"), prior.weight(for: "я"))
        XCTAssertEqual(prior.weight(for: "d"), prior.weight(for: "я"))
        XCTAssertEqual(prior.weight(for: "!"), prior.weight(for: "я"))
        // The dictionary answers "ї" with "і" words too; those do not extend the prefix.
        let yi = Model.LetterPrior(prefix: "ї", completions: ["і", "їм", "із", "їх"], layout: .ukrainian)
        XCTAssertGreaterThan(yi.weight(for: "м"), yi.weight(for: "х"))
        XCTAssertGreaterThan(yi.weight(for: "х"), yi.weight(for: "з"))
        XCTAssertEqual(yi.weight(for: "з"), yi.weight(for: "я"))
        // Turkish capitals lowercase to their own letters.
        let turkish = Model.LetterPrior(prefix: "ı", completions: ["Isı", "IŞIK"], layout: .turkish)
        XCTAssertGreaterThan(turkish.weight(for: "s"), turkish.weight(for: "ş"))
        XCTAssertGreaterThan(turkish.weight(for: "ş"), turkish.weight(for: "z"))
        // English still drops what is not ASCII.
        let english = Model.LetterPrior(prefix: "caf", completions: ["café", "cafe"])
        XCTAssertGreaterThan(english.weight(for: "e"), english.weight(for: "z"))
        XCTAssertEqual(english.weight(for: "é"), english.weight(for: "z"))
    }

    func testPredictionCreditsALongPressLetterToTheKeyItIsHeldOn() {
        let g = geometry(width: 402, layout: .ukrainian)
        let i = g.targets.firstIndex { $0.key.letter == "і" }!
        let ve = g.targets.firstIndex { $0.key.letter == "в" }!
        let frame = g.targets[i].frame
        let edge = CGPoint(x: frame.maxX - 3, y: frame.midY)
        XCTAssertEqual(g.hit(at: edge), i)
        // "ї" is held on "і": a finger reaching for it lands on that key, and stays there.
        let ukraine = Model.LetterPrior(prefix: "укра", completions: ["україна", "українська", "украсти"], layout: .ukrainian)
        XCTAssertGreaterThan(ukraine.weight(for: "і"), ukraine.weight(for: "с"))
        XCTAssertEqual(g.predictedHit(at: edge, prior: ukraine), i)
        let mine = Model.LetterPrior(prefix: "мо", completions: ["мої", "моїх", "мова"], layout: .ukrainian)
        XCTAssertEqual(g.predictedHit(at: edge, prior: mine), i)
        let language = Model.LetterPrior(prefix: "мо", completions: ["мова", "мови", "мої"], layout: .ukrainian)
        XCTAssertEqual(g.predictedHit(at: edge, prior: language), ve)
        // The apostrophe on "є", "ґ" on "г"; Polish and German letters on theirs.
        func weight(_ key: String, after prefix: String, in word: String, _ layout: Model.Layout) -> Double {
            Model.LetterPrior(prefix: prefix, completions: [word], layout: layout).weight(for: key)
        }
        let one = Model.LetterPrior(prefix: "a", completions: ["ab"]).weight(for: "b")
        XCTAssertEqual(weight("є", after: "п", in: "пʼять", .ukrainian), one)
        XCTAssertEqual(weight("г", after: "а", in: "аґрус", .ukrainian), one)
        XCTAssertEqual(weight("e", after: "si", in: "się", .polish), one)
        XCTAssertEqual(weight("s", after: "wei", in: "weiß", .german), one)
        // A letter with a key of its own keeps it, though "a" lists it too.
        XCTAssertEqual(weight("ä", after: "s", in: "sägen", .german), one)
        XCTAssertLessThan(weight("a", after: "s", in: "sägen", .german), one)
    }

    func testPredictionReadsEnglishBesideTheLayoutsOwnDictionary() {
        let g = geometry(width: 402, layout: .german)
        let i = g.targets.firstIndex { $0.key.letter == "i" }!
        let u = g.targets.firstIndex { $0.key.letter == "u" }!
        let frame = g.targets[i].frame
        let edge = CGPoint(x: frame.minX + 3, y: frame.midY)
        // German alone knows "th" from Thunfisch and pulls "this" toward "thus".
        let german = Model.LetterPrior(prefix: "th", completions: ["Thunfisch", "Thurgau", "Theke"], layout: .german)
        let english = Model.LetterPrior(prefix: "th", completions: ["the", "this", "think", "that"], layout: .german)
        XCTAssertEqual(g.predictedHit(at: edge, prior: german), u)
        XCTAssertEqual(g.predictedHit(at: edge, prior: Model.LetterPrior(merging: [german, english])), i)
        // Where they agree the pull is at least as strong as either's.
        let both = Model.LetterPrior(merging: [german, english])
        XCTAssertGreaterThan(both.weight(for: "e"), max(german.weight(for: "e"), english.weight(for: "e")))
        // A word finished in either is finished, once.
        let done = Model.LetterPrior(prefix: "so", completions: [], isCompleteWord: true, layout: .german)
        let open = Model.LetterPrior(prefix: "so", completions: ["sollen"], layout: .german)
        XCTAssertEqual(Model.LetterPrior(merging: [done, open]).weight(for: " "), done.weight(for: " "))
        XCTAssertEqual(Model.LetterPrior(merging: [done, done]).weight(for: " "), done.weight(for: " "))
        XCTAssertEqual(Model.LetterPrior(merging: [open, open]).weight(for: " "), open.weight(for: " "))
        XCTAssertTrue(Model.LetterPrior(merging: []).isEmpty)
    }

    func testPredictionPullsAnEdgeTapTowardTheLikelyCyrillicLetter() {
        let g = geometry(width: 402, layout: .ukrainian)
        let soft = g.targets.firstIndex { $0.key.letter == "ь" }!
        let te = g.targets.firstIndex { $0.key.letter == "т" }!
        let frame = g.targets[soft].frame
        let edge = CGPoint(x: frame.minX + 3, y: frame.midY)
        let prior = Model.LetterPrior(prefix: "приві", completions: ["привіт", "привітати", "привітання"],
                                      layout: .ukrainian)
        XCTAssertEqual(g.hit(at: edge), soft)
        XCTAssertEqual(g.predictedHit(at: edge, prior: prior), te)
        XCTAssertEqual(g.predictedHit(at: edge, prior: nil), soft)
        // The middle of a key is never overridden, and a prior for other letters changes nothing.
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: frame.midX, y: frame.midY), prior: prior), soft)
        let unrelated = Model.LetterPrior(prefix: "ві", completions: ["він", "від"], layout: .ukrainian)
        XCTAssertEqual(g.predictedHit(at: edge, prior: unrelated), soft)
    }

    func testLoggedReleaseDriftKeepsInitialLetterWithoutDictionarySupport() {
        let g = geometry(width: 402, typingTop: 84)
        let traces: [(String, CGPoint, CGPoint)] = [
            ("i", CGPoint(x: 307.6667, y: 121), CGPoint(x: 303.3333, y: 139.3333)),
            ("o", CGPoint(x: 323.6667, y: 118.3333), CGPoint(x: 328.3333, y: 145.3333)),
            ("i", CGPoint(x: 306, y: 121.3333), CGPoint(x: 313, y: 143.6667))
        ]
        for (letter, start, end) in traces {
            let initial = g.hit(at: start)!
            XCTAssertEqual(g.targets[initial].key.letter, letter)
            // Row correction can already keep the lowest end on the initial key.
            XCTAssertTrue(["k", letter].contains(g.targets[g.hit(at: end)!].key.letter))
            for prior in [nil, Model.LetterPrior(prefix: "ttp", completions: [])] {
                var contact = Model.TouchSelection(point: start, selected: initial, modifiers: 0, prior: prior)
                XCTAssertEqual(contact.finish(at: end, in: g, dockedPad: false), initial)
            }
        }
    }

    func testDeliberateSlideCanContinueFromBoundaryIntoNextKey() {
        let g = geometry(width: 402, typingTop: 84)
        let start = CGPoint(x: 306, y: 121.3333)
        let initial = g.hit(at: start)!
        let k = g.targets.firstIndex { $0.key.letter == "k" }!
        var contact = Model.TouchSelection(point: start, selected: initial, modifiers: 0)
        XCTAssertFalse(contact.move(to: CGPoint(x: 313, y: 143.6667), in: g, dockedPad: false))
        let center = CGPoint(x: g.targets[k].frame.midX, y: g.targets[k].frame.midY)
        XCTAssertEqual(contact.finish(at: center, in: g, dockedPad: false), k)
    }

    func testLoggedSpaceMissAfterIsAndExistingCorrections() {
        let g = geometry(width: 402, typingTop: 84)
        let samples: [(CGPoint, Model.LetterPrior, Model.Action)] = [
            (CGPoint(x: 253.3333, y: 238.3333), .init(prefix: "is", completions: [], isCompleteWord: true), .text(" ")),
            (CGPoint(x: 240.6667, y: 242.6667), .init(prefix: "this", completions: [], isCompleteWord: true), .text(" ")),
            (CGPoint(x: 123, y: 108.3333), .init(prefix: "th", completions: ["the", "there"]), .text("e")),
            (CGPoint(x: 138, y: 205), .init(prefix: "logi", completions: ["logic", "logical"]), .text("c"))
        ]
        for (point, prior, expected) in samples {
            XCTAssertEqual(g.targets[g.predictedHit(at: point, prior: prior)!].key.action, expected)
        }
        let b = g.targets.first { $0.key.letter == "b" }!.frame
        let word = Model.LetterPrior(prefix: "is", completions: [], isCompleteWord: true)
        XCTAssertEqual(g.targets[g.predictedHit(at: CGPoint(x: b.midX, y: b.maxY - 12), prior: word)!].key.letter, "b")
    }

    func testPredictionStartsAfterFirstLetter() {
        var context = Model.PredictionContext()
        context.append("o")
        XCTAssertEqual(context.snapshot?.token, "o")
        let g = geometry(width: 402, typingTop: 84)
        let prior = Model.LetterPrior(prefix: "o", completions: ["of", "off", "offer"])
        let point = CGPoint(x: 136.6667, y: 171.3333)
        XCTAssertEqual(g.targets[g.hit(at: point)!].key.letter, "d")
        XCTAssertEqual(g.targets[g.predictedHit(at: point, prior: prior)!].key.letter, "f")
    }

    func testCompletedWordCanResolveBottomRowMissToSpace() {
        let g = geometry()
        let n = g.targets.firstIndex { $0.key.letter == "n" }!
        let space = g.targets.firstIndex { $0.key.action == .text(" ") }!
        let frame = g.targets[n].frame
        let point = CGPoint(x: frame.midX, y: frame.maxY - 4)
        let prior = Model.LetterPrior(prefix: "hello", completions: [], isCompleteWord: true)
        XCTAssertEqual(g.hit(at: point), n)
        XCTAssertEqual(g.predictedHit(at: point, prior: prior), space)
        XCTAssertEqual(g.predictedHit(at: point, prior: .init(prefix: "hell", completions: ["hello"])), n)
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: frame.midX, y: frame.midY), prior: prior), n)
        let spaceFrame = g.targets[space].frame
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: spaceFrame.midX, y: spaceFrame.minY + 1), prior: prior), space)

        var context = Model.PredictionContext()
        context.append("hello")
        if case .text(let text) = g.targets[g.predictedHit(at: point, prior: prior)!].key.action {
            context.append(text)
        }
        context.append("this")
        XCTAssertEqual(context.text, "hello this")
        XCTAssertEqual(context.snapshot?.token, "this")
    }

    func testPredictionSurvivesMovementFromIIntoKEdge() {
        let g = geometry()
        let i = g.targets.firstIndex { $0.key.letter == "i" }!
        let k = g.targets.firstIndex { $0.key.letter == "k" }!
        let frame = g.targets[i].frame
        let start = CGPoint(x: frame.midX, y: frame.maxY - 18)
        let end = CGPoint(x: frame.midX, y: frame.maxY + 4)
        let prior = Model.LetterPrior(prefix: "typ", completions: ["typing"])
        XCTAssertEqual(g.hit(at: end), k)
        var contact = Model.TouchSelection(point: start, selected: i, modifiers: 0, prior: prior)
        XCTAssertTrue(contact.move(to: end, in: g, dockedPad: false))
        XCTAssertEqual(contact.finish(at: end, in: g, dockedPad: false), i)

        var deliberate = Model.TouchSelection(point: start, selected: i, modifiers: 0, prior: prior)
        let center = CGPoint(x: g.targets[k].frame.midX, y: g.targets[k].frame.midY)
        XCTAssertEqual(deliberate.finish(at: center, in: g, dockedPad: false), k)
    }

    func testColdPredictionCacheResolvesBeforeNextTouchAndReusesResult() {
        var context = Model.PredictionContext()
        context.append("t")
        // The preceding contact commits during the next touch-down event.
        context.append("h")
        let prefix = context.snapshot!.token
        var cache = Model.PredictionCache()
        XCTAssertNil(cache[prefix])
        var loads = 0
        let prior = cache.prior(for: prefix) {
            loads += 1
            return .init(prefix: prefix, completions: ["the", "there"])
        }
        let g = geometry()
        let w = g.targets[1].frame
        let point = CGPoint(x: w.maxX - 4, y: w.midY)
        XCTAssertEqual(g.predictedHit(at: point, prior: prior), 2)
        _ = cache.prior(for: prefix) {
            loads += 1
            return .init(prefix: prefix, completions: [])
        }
        XCTAssertEqual(loads, 1)
    }

    func testPredictionCacheBoundsAndCachesEmptyResults() {
        var cache = Model.PredictionCache()
        for index in 0..<129 {
            _ = cache.prior(for: String(index)) { .init(prefix: "zz", completions: []) }
        }
        XCTAssertNil(cache["0"])
        XCTAssertNotNil(cache["1"])
        XCTAssertEqual(cache["128"]?.isEmpty, true)
        cache.removeAll()
        XCTAssertNil(cache["128"])
    }

    func testPredictionContextIsIndependentOfCorrectionEligibilityAndRejectsStaleSnapshots() {
        var context = Model.PredictionContext()
        context.apply(.text("th", eligible: false), attributed: true)
        let old = context.snapshot
        XCTAssertNotNil(old)
        context.apply(.text("e", eligible: false), attributed: true)
        XCTAssertNotEqual(old, context.snapshot)
        context.apply(.backspace(eligible: false), attributed: true)
        XCTAssertEqual(context.snapshot?.token, "th")
        XCTAssertNotEqual(old, context.snapshot)
        for mutation in [TerminalCorrectionContext.Mutation.invalidate, .reset, .dictationBegan, .legacyDocument("th")] {
            context.append(" th")
            context.apply(mutation, attributed: false)
            XCTAssertNil(context.snapshot)
        }
        context.append("th")
        context.apply(.text("e", eligible: true), attributed: false)
        XCTAssertNil(context.snapshot)
    }

    func testCompletionWeightsFilterAndBoundCandidates() {
        let prior = Model.LetterPrior(prefix: "th", completions: ["the", "the", "other", "th", "th!", "thus"])
        XCTAssertEqual(prior.weight(for: "e"), 1.1, accuracy: 0.00001)
        XCTAssertEqual(prior.weight(for: "u"), 0.6, accuracy: 0.00001)
        XCTAssertEqual(prior.weight(for: "q"), 0.1, accuracy: 0.00001)
    }

    func testCapturedModifiersDoNotConsumeLaterModifierTap() {
        var state = Model.Modifiers()
        state.begin(.control)
        state.end(.control, at: 1)
        state.consume(0)
        XCTAssertTrue(state.oneShot.contains(.control))
        state.consume(1)
        XCTAssertEqual(state.rawValue, 0)
    }

    #if canImport(UIKit)
    @MainActor
    func testEnglishCompletionProviderSuppliesLetterPredictions() throws {
        guard let language = UITextChecker.availableLanguages.first(where: { $0.hasPrefix("en") }) else {
            throw XCTSkip("An English spelling dictionary is unavailable")
        }
        let checker = UITextChecker()
        let completions = checker.completions(forPartialWordRange: NSRange(location: 0, length: 2),
                                               in: "th", language: language) ?? []
        let prior = Model.LetterPrior(prefix: "th", completions: completions)
        XCTAssertFalse(prior.isEmpty)
        XCTAssertGreaterThan(prior.weight(for: "e"), prior.weight(for: "z"))
        let g = geometry()
        let w = g.targets[1].frame
        XCTAssertEqual(g.predictedHit(at: CGPoint(x: w.maxX - 4, y: w.midY), prior: prior), 2)
        let word = "hello"
        let range = NSRange(location: 0, length: word.utf16.count)
        let isWord = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0,
                                                  wrap: false, language: language).location == NSNotFound
        XCTAssertTrue(isWord)
        let complete = Model.LetterPrior(prefix: word, completions: checker.completions(
            forPartialWordRange: range, in: word, language: language) ?? [], isCompleteWord: isWord)
        let n = g.targets.first { $0.key.letter == "n" }!.frame
        let predicted = g.predictedHit(at: CGPoint(x: n.midX, y: n.maxY - 4), prior: complete)!
        XCTAssertEqual(g.targets[predicted].key.action, .text(" "))
        let shortRange = NSRange(location: 0, length: 1)
        let shortCompletions = checker.completions(forPartialWordRange: shortRange, in: "o", language: language) ?? []
        let shortPrior = Model.LetterPrior(prefix: "o", completions: shortCompletions)
        let logged = geometry(width: 402, typingTop: 84)
        let shortHit = logged.predictedHit(at: CGPoint(x: 136.6667, y: 171.3333), prior: shortPrior)!
        XCTAssertEqual(logged.targets[shortHit].key.letter, "f", "Candidates: \(shortCompletions)")
    }
    #endif

    func testThemeContrastDecodesSRGBBeforeChoosingInk() {
        let gray = Model.RGB(red: 0.5, green: 0.5, blue: 0.5)
        XCTAssertEqual(gray.luminance, 0.214041, accuracy: 0.000001)
        XCTAssertEqual(Model.RGB.white.contrast(against: .black), 21, accuracy: 0.000001)
        // Screenshot regression: the old gamma-encoded brightness calculation
        // rejected the terminal foreground and chose black on these dark keys.
        let key = Model.RGB(red: 44 / 255, green: 44 / 255, blue: 68 / 255)
        let foreground = Model.RGB(red: 205 / 255, green: 214 / 255, blue: 244 / 255)
        XCTAssertEqual(key.readableInk(preferred: foreground), foreground)
        XCTAssertGreaterThan(foreground.contrast(against: key), 9)
        XCTAssertLessThan(Model.RGB.black.contrast(against: key), 2)
    }

    func testThemedInkRemainsReadableForDarkLightPressedAndSelectedKeys() {
        for background in [Model.RGB(red: 30 / 255, green: 30 / 255, blue: 46 / 255),
                           Model.RGB(red: 44 / 255, green: 44 / 255, blue: 68 / 255),
                           Model.RGB(red: 0.28, green: 0.3, blue: 0.38),
                           Model.RGB(red: 0.94, green: 0.92, blue: 0.86),
                           Model.RGB(red: 0.5, green: 0.5, blue: 0.5)] {
            for preferred in [Model.RGB.white, .black, background] {
                let ink = background.readableInk(preferred: preferred)
                XCTAssertGreaterThanOrEqual(ink.contrast(against: background), 4.5)
                // Locked modifiers reverse the fill and ink.
                XCTAssertGreaterThanOrEqual(background.contrast(against: ink), 4.5)
            }
        }
    }

    func testPinchRequiresDeliberateMotionInTheCorrectDirection() {
        XCTAssertEqual(Model.placementAfterPinch(0.7, from: .docked), .floating)
        XCTAssertEqual(Model.placementAfterPinch(1.3, from: .floating), .docked)
        XCTAssertEqual(Model.placementAfterPinch(0.95, from: .docked), .docked)
        XCTAssertEqual(Model.placementAfterPinch(1.05, from: .floating), .floating)
        XCTAssertEqual(Model.placementAfterPinch(1.4, from: .docked), .docked)
        XCTAssertEqual(Model.placementAfterPinch(0.6, from: .floating), .floating)
        XCTAssertEqual(Model.placementAfterPinch(.nan, from: .floating), .floating)
    }

    func testFloatingKeyboardFitsRotatedAndNarrowWindows() {
        for size in [CGSize(width: 810, height: 1080), CGSize(width: 1080, height: 810),
                     CGSize(width: 320, height: 500), CGSize(width: 260, height: 260)] {
            let available = CGRect(origin: CGPoint(x: 12, y: 36), size: size)
            for anchor in [CGPoint.zero, CGPoint(x: 1, y: 1), CGPoint(x: -2, y: 4)] {
                let frame = Model.floatingFrame(in: available, height: 376, anchor: anchor)
                XCTAssertTrue(available.contains(frame))
                XCTAssertLessThanOrEqual(frame.width, 320)
                XCTAssertGreaterThan(frame.height, 0)
            }
        }
    }

    func testFloatingDragAnchorClampsAndSurvivesResize() {
        let available = CGRect(x: 12, y: 36, width: 1000, height: 700)
        let original = Model.floatingFrame(in: available, height: 252, anchor: CGPoint(x: 0.3, y: 0.8))
        let anchor = Model.floatingAnchor(for: original, in: available)
        XCTAssertEqual(anchor.x, 0.3, accuracy: 0.001)
        XCTAssertEqual(anchor.y, 0.8, accuracy: 0.001)
        let moved = original.offsetBy(dx: 5000, dy: -5000)
        XCTAssertEqual(Model.floatingAnchor(for: moved, in: available), CGPoint(x: 1, y: 0))
        let resized = CGRect(x: 12, y: 36, width: 330, height: 480)
        XCTAssertTrue(resized.contains(Model.floatingFrame(in: resized, height: 376, anchor: anchor)))
    }

    func testFloatingCardSettlesBesideTheFold() {
        let available = CGRect(x: 0, y: 0, width: 900, height: 600)
        let fold = CGRect(x: 440, y: 0, width: 20, height: 600)
        let card = CGRect(x: 260, y: 200, width: 320, height: 268)
        // Mostly left of the crease, and the left side fits it.
        XCTAssertEqual(Model.floatingFrame(card, avoiding: fold, in: available).minX, 120)
        XCTAssertEqual(Model.floatingFrame(card.offsetBy(dx: 120, dy: 0), avoiding: fold, in: available).minX, 460)
        // Clear of the crease, the card stays put.
        let clear = card.offsetBy(dx: -260, dy: 0)
        XCTAssertEqual(Model.floatingFrame(clear, avoiding: fold, in: available), clear)
        XCTAssertEqual(Model.floatingFrame(card, avoiding: nil, in: available), card)
        // A side too narrow for the card sends it to the other side.
        let offCenter = CGRect(x: 200, y: 0, width: 20, height: 600)
        XCTAssertEqual(Model.floatingFrame(card.offsetBy(dx: -150, dy: 0), avoiding: offCenter, in: available).minX, 220)
        let horizontal = CGRect(x: 0, y: 290, width: 900, height: 20)
        XCTAssertEqual(Model.floatingFrame(CGRect(x: 0, y: 250, width: 320, height: 268), avoiding: horizontal, in: available).minY, 310)
    }

    func testSystemFloatingWidthAdaptsWithoutMistakingNarrowDockedWindows() {
        XCTAssertTrue(Model.isFloatingInput(width: 320, hostWidth: 834, isPad: true))
        XCTAssertTrue(Model.isFloatingInput(width: 320, hostWidth: 375, isPad: true))
        XCTAssertFalse(Model.isFloatingInput(width: 834, hostWidth: 834, isPad: true))
        XCTAssertFalse(Model.isFloatingInput(width: 320, hostWidth: 320, isPad: true))
        XCTAssertFalse(Model.isFloatingInput(width: 320, hostWidth: 834, isPad: false))
        XCTAssertFalse(Model.isFloatingInput(width: 0, hostWidth: 834, isPad: true))
    }

    func testToolbarRetainsConfiguredRowsAndMovesOverflowToFirstDrawer() {
        let main = (0..<12).map { Model.Key(title: "Key \($0)", action: .custom(UUID())) }
        let drawers = [[Model.Key(title: "Ctrl", action: .modifier(.control))],
                       [Model.Key(title: "Paste", action: .paste)]]
        for width: CGFloat in [0, 320, 390, 1024] {
            let layout = Model.toolbarKeys(main: main, drawers: drawers, capacity: Model.toolbarCapacity(width: width, keyWidth: 40))
            XCTAssertEqual(layout.main + layout.drawers.flatMap { $0 }, main + drawers.flatMap { $0 })
            XCTAssertLessThanOrEqual(layout.main.count, max(1, Int(max(0, width - 10) / 40)))
        }
        let empty = Model.toolbarKeys(main: [], drawers: [[]], capacity: 9)
        XCTAssertTrue(empty.main.isEmpty)
        XCTAssertEqual(empty.drawers, [[]])
    }

    func testDrawerToggleDisplacesButDoesNotLoseLastVisibleCustomKey() {
        let main = (0..<12).map { Model.Key(title: "Key \($0)", action: .custom(UUID())) }
        let drawers = [[Model.Key(title: "Ctrl", action: .modifier(.control))],
                       [Model.Key(title: "Paste", action: .paste)]]
        let toggle = Model.Key(title: "…", action: .drawer)
        let layout = Model.toolbarKeys(main: main, drawers: drawers, capacity: 7, drawerToggle: toggle)
        XCTAssertEqual(layout.main.last, toggle)
        XCTAssertEqual(layout.drawers[0], Array(main.dropFirst(layout.main.count - 1)) + drawers[0])
        XCTAssertEqual(layout.drawers[1], drawers[1])
        XCTAssertEqual(layout.main.filter { $0 != toggle } + layout.drawers.flatMap { $0 }, main + drawers.flatMap { $0 })
        let hiddenToggle = Model.toolbarKeys(main: main, drawers: drawers, capacity: 7)
        XCTAssertFalse(hiddenToggle.main.contains(toggle))
    }

    func testSystemKeyboardSwitchReservesOneSlotWithoutLosingDisplacedKeys() {
        let main = ["Escape", "Control", "Paste", "Custom icon", "More"]
        let drawers = [["Tab", "Alt"], ["Command", "Custom sequence"]]
        let normal = KeyboardToolbarOverflow.layout(main: main, drawers: drawers, capacity: 5,
            drawerToggle: "More", keepsDrawerToggleVisible: true)
        XCTAssertEqual(normal.main, main)
        XCTAssertEqual(normal.drawers, drawers)
        let withSwitch = KeyboardToolbarOverflow.layout(main: main, drawers: drawers, capacity: 5,
            reservedSlots: 1, drawerToggle: "More", keepsDrawerToggleVisible: true)
        XCTAssertEqual(withSwitch.main, ["Escape", "Control", "Paste", "More"])
        XCTAssertEqual(withSwitch.drawers, [["Custom icon", "Tab", "Alt"], drawers[1]])
        // Showing/hiding the runtime switch and resizing must preserve every
        // key exactly once, in order, without rewriting the configured rows.
        for capacity in 2...8 {
            for reserved in [0, 1, 0] {
                let layout = KeyboardToolbarOverflow.layout(main: main, drawers: drawers, capacity: capacity,
                    reservedSlots: reserved, drawerToggle: "More", keepsDrawerToggleVisible: true)
                XCTAssertEqual((layout.main + layout.drawers.flatMap { $0 }).filter { $0 != "More" },
                               main.filter { $0 != "More" } + drawers.flatMap { $0 })
                XCTAssertEqual(layout.drawers[1], drawers[1])
                XCTAssertEqual(layout.main.filter { $0 == "More" }.count, 1)
                XCTAssertLessThanOrEqual(layout.main.count + reserved, capacity)
            }
        }
    }

    func testPinnedGroupsKeepTheirSlotsWhileTheMiddleOverflows() {
        let leading = ["Escape", "Control"]
        let main = ["Tab", "Paste", "Compose", "More"]
        let trailing = ["Dismiss"]
        let drawers = [["Alt"], ["Command"]]
        func layout(_ capacity: Int, reserved: Int = 0) -> (main: [String], drawers: [[String]]) {
            KeyboardToolbarOverflow.layout(leading: leading, main: main, trailing: trailing, drawers: drawers,
                capacity: capacity, reservedSlots: reserved, drawerToggle: "More", keepsDrawerToggleVisible: true)
        }
        XCTAssertEqual(layout(7).main, leading + main + trailing)
        XCTAssertEqual(layout(7).drawers, drawers)
        // The middle gives way first, and the drawer toggle stays reachable.
        XCTAssertEqual(layout(5).main, ["Escape", "Control", "Tab", "More", "Dismiss"])
        XCTAssertEqual(layout(5).drawers, [["Paste", "Compose", "Alt"], drawers[1]])
        // With no room for the middle, the pinned keys nearest it leave.
        XCTAssertEqual(layout(3).main, ["Escape", "Control", "More"])
        XCTAssertEqual(layout(3).drawers, [["Tab", "Paste", "Compose", "Dismiss", "Alt"], drawers[1]])
        XCTAssertEqual(layout(2).main, ["Escape", "More"])
        XCTAssertEqual(layout(2).drawers[0], ["Control", "Tab", "Paste", "Compose", "Dismiss", "Alt"])
        for capacity in 1...9 {
            for reserved in [0, 1] {
                let fitted = layout(capacity, reserved: reserved)
                XCTAssertEqual(Set(fitted.main + fitted.drawers.flatMap { $0 }),
                               Set(leading + main + trailing + drawers.flatMap { $0 }))
                XCTAssertEqual((fitted.main + fitted.drawers.flatMap { $0 }).count, 9)
                XCTAssertEqual(fitted.main.filter { $0 == "More" }.count, 1)
                XCTAssertLessThanOrEqual(fitted.main.count + reserved, max(capacity, reserved + 1))
                XCTAssertEqual(fitted.drawers[1], drawers[1])
            }
        }
    }

    func testScrollingMainRowKeepsEveryKeyAndHoldsTheToggleStill() {
        let leading = ["Escape"]
        let main = ["Tab", "Paste", "More", "Compose", "Alt", "Command"]
        let trailing = ["Dismiss"]
        let drawers = [["Tilde"], ["Pipe"]]
        func layout(_ capacity: Int, reserved: Int = 0) -> (leading: [String], middle: [String], trailing: [String], drawers: [[String]])? {
            KeyboardToolbarOverflow.scrollingLayout(leading: leading, main: main, trailing: trailing, drawers: drawers,
                capacity: capacity, reservedSlots: reserved, drawerToggle: "More", keepsDrawerToggleVisible: true)
        }
        // A row that fits does not scroll.
        XCTAssertNil(layout(8))
        // The toggle leaves the scrolling middle for the right end; nothing overflows.
        let scrolling = layout(5)
        XCTAssertEqual(scrolling?.leading, leading)
        XCTAssertEqual(scrolling?.middle, ["Tab", "Paste", "Compose", "Alt", "Command"])
        XCTAssertEqual(scrolling?.trailing, ["Dismiss", "More"])
        XCTAssertEqual(scrolling?.drawers, drawers)
        // Pinned keys that fill the row leave nothing to scroll in, and one
        // slot is too few: its key could be one that keeps drags to itself.
        XCTAssertNil(layout(3))
        XCTAssertNil(layout(4))
        XCTAssertNil(layout(5, reserved: 1))
    }

    func testScrollingToolbarRowThatFitsKeepsEveryKey() {
        let toggle = Model.Key(title: "…", action: .drawer)
        let leading = (0..<5).map { Model.Key(title: "Pinned \($0)", action: .text("\($0)")) }
        let main = ["~", "|"].map { Model.Key(title: $0, action: .text($0)) } + [toggle]
        // Five pinned keys and a wide minimum leave room for eight, and the row has eight.
        let capacity = Model.toolbarCapacity(width: 402, keyWidth: 40, minimumKeyWidth: 50,
                                             leading: leading, main: main, trailing: [], drawers: [[]],
                                             drawerToggle: toggle, scrolls: true)
        XCTAssertEqual(capacity, 8)
        XCTAssertNil(KeyboardToolbarOverflow.scrollingLayout(leading: leading, main: main, drawers: [[]], capacity: capacity,
                                                             drawerToggle: toggle, keepsDrawerToggleVisible: true))
        let fitted = Model.toolbarKeys(leading: leading, main: main, drawers: [[]], capacity: capacity, drawerToggle: toggle)
        XCTAssertEqual(fitted.main, leading + main)
        XCTAssertEqual(fitted.drawers, [[]])
    }

    func testScrollingRowSnapsToAKeyInTheDirectionOfAFlick() {
        func snap(_ target: Double, _ velocity: Double) -> Double {
            TerminalTouchKeyboardModel.snappedScrollOffset(target: target, velocity: velocity, unit: 100, furthest: 450)
        }
        // A short flick still moves on a key rather than springing back.
        XCTAssertEqual(snap(20, 1), 100)
        XCTAssertEqual(snap(180, -1), 100)
        // Let go at rest, it settles on the nearest key.
        XCTAssertEqual(snap(140, 0), 100)
        XCTAssertEqual(snap(160, 0), 200)
        // The end of the row need not be a whole key.
        XCTAssertEqual(snap(430, 1), 450)
        XCTAssertEqual(snap(-30, -1), 0)
    }

    func testMinimumKeyWidthFitsFewerToolbarKeys() {
        // The toolbar's own key width is the floor; a narrower minimum changes nothing.
        XCTAssertEqual(TerminalTouchKeyboardModel.toolbarCapacity(width: 410, keyWidth: 40), 10)
        XCTAssertEqual(TerminalTouchKeyboardModel.toolbarCapacity(width: 410, keyWidth: 40, minimumKeyWidth: 24), 10)
        XCTAssertEqual(TerminalTouchKeyboardModel.toolbarCapacity(width: 410, keyWidth: 40, minimumKeyWidth: 80), 5)
        XCTAssertEqual(TerminalTouchKeyboardModel.toolbarCapacity(width: 410, keyWidth: 40, minimumKeyWidth: 1000), 1)
    }

    func testToolbarRowCountsKeysAtTheSystemToolbarsWidth() {
        // The iPhone toolbar's 33 points and its small size's 28, across a 402 point screen.
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 33), 11)
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 28), 14)
        // A wider system key, as on iPad, takes nothing from this row.
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 48), 9)
        // A minimum key width still fits fewer, pinned keys or not.
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 28, minimumKeyWidth: 80), 4)
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 28, minimumKeyWidth: 80,
                                             leading: [1], main: [2], trailing: [], drawers: [], drawerToggle: 3), 4)
    }

    func testSmallToolbarReservesBothPinnedGapsBeforeFittingKeys() {
        let toggle = Model.Key(title: "…", action: .drawer)
        let leading = [Model.Key(title: "Esc", action: .key("\u{1b}"))]
        let main = (0..<12).map { Model.Key(title: "\($0)", action: .text("\($0)")) }
        for scrolls in [false, true] {
            let slots = Model.toolbarCapacity(width: 402, keyWidth: 28, minimumKeyWidth: 0,
                                              leading: leading, main: main, trailing: [toggle], drawers: [],
                                              drawerToggle: toggle, scrolls: scrolls)
            XCTAssertEqual(slots, 13)
            if scrolls {
                let row = KeyboardToolbarOverflow.scrollingLayout(
                    leading: leading, main: main, trailing: [toggle], drawers: [], capacity: slots,
                    drawerToggle: toggle, keepsDrawerToggleVisible: true)
                XCTAssertEqual(row?.middle, main)
            } else {
                let row = Model.toolbarKeys(leading: leading, main: main, trailing: [toggle], drawers: [],
                                            capacity: slots, drawerToggle: toggle)
                let frames = Model.sectionedFrames(keys: row.main, leading: 1, trailing: 1, width: 402,
                                                   y: 0, height: 38, inset: 5)
                XCTAssertEqual(frames.map(\.width), Array(repeating: 28, count: 13))
                XCTAssertEqual(row.drawers, [[main[11]]])
            }
        }
    }

    func testToolbarCapacityChargesOnlyForVisibleSectionGaps() {
        // At 416 points the row fits 14 small keys with one gap, but only 13 with two.
        func slots(_ leading: [Int], _ main: [Int], _ trailing: [Int], drawers: [[Int]] = [],
                   scrolls: Bool = false, fold: ClosedRange<Double>? = nil) -> Int {
            Model.toolbarCapacity(width: 416, keyWidth: 28, minimumKeyWidth: 0,
                                  leading: leading, main: main, trailing: trailing, drawers: drawers,
                                  drawerToggle: 0, scrolls: scrolls, fold: fold)
        }
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 28, minimumKeyWidth: 0,
                                             leading: [1], main: [2], trailing: [], drawers: [], drawerToggle: 0), 13)
        XCTAssertEqual(slots([1], [2], []), 14)
        XCTAssertEqual(slots([], [2], [3]), 14)
        XCTAssertEqual(slots([1], [], [3]), 14)
        XCTAssertEqual(slots([1], [], [3], drawers: [[4]]), 13)
        XCTAssertEqual(slots([1], [2], [3]), 13)
        // The toggle moves to a new trailing section only when scrolling starts.
        XCTAssertEqual(slots([1], [0, 2], [], scrolls: true), 14)
        XCTAssertEqual(slots([1], [0] + Array(2...14), [], scrolls: true), 13)
        let fold = 200.0...216.0
        XCTAssertEqual(slots([1], [2], [3], fold: fold),
                       Model.toolbarCapacity(width: 416 - Model.splitFoldBlock(fold), keyWidth: 28))
        XCTAssertEqual(Model.toolbarCapacity(width: 402, keyWidth: 28, minimumKeyWidth: 38,
                                             leading: [1], main: [2], trailing: [3], drawers: [], drawerToggle: nil), 9)
    }

    func testMinimumKeyWidthGivesWayToPinnedKeys() {
        // Three pinned keys and the drawer toggle keep their room, with one key between them.
        XCTAssertEqual(KeyboardToolbarOverflow.capacity(usual: 10, widened: 4, pinned: 3, drawerToggle: true), 5)
        // With room to spare the minimum holds.
        XCTAssertEqual(KeyboardToolbarOverflow.capacity(usual: 10, widened: 6, pinned: 3, drawerToggle: true), 6)
        // Never past what the row fits at its usual key width.
        XCTAssertEqual(KeyboardToolbarOverflow.capacity(usual: 4, widened: 2, pinned: 5, drawerToggle: true), 4)
        XCTAssertEqual(KeyboardToolbarOverflow.capacity(usual: 10, widened: 3, pinned: 0, reservedSlots: 3,
                                                        drawerToggle: false), 4)
        // A scrolling row keeps two keys between the pinned ones.
        XCTAssertEqual(KeyboardToolbarOverflow.capacity(usual: 10, widened: 4, pinned: 3, drawerToggle: true,
                                                        scrolls: true), 6)
    }

    func testFittedWidthKeepsEveryKeyOnTheRow() {
        // Each preset's drawn and counted key widths, at whole and fractional scales.
        let presets: [(drawn: CGFloat, counted: CGFloat)] = [(48, 33), (44, 30), (58, 48)]
        for scale: CGFloat in [0.85, 1, 1.15, 1.3, 1.37] {
            for preset in presets {
                for minimum: CGFloat in [0, 60, 140] {
                    for spacing: CGFloat in [0, 6] {
                        let drawn = max(preset.drawn * scale, minimum)
                        let counted = max(preset.counted * scale, minimum)
                        for keys in 1...16 {
                            let width = KeyboardToolbarOverflow.fittedWidth(
                                keys: keys, keyWidth: drawn, countedKeyWidth: counted, spacing: spacing)
                            let usual = KeyboardToolbarOverflow.keysFitting(
                                width: width, keyWidth: preset.counted * scale, spacing: spacing)
                            let widened = KeyboardToolbarOverflow.keysFitting(
                                width: width, keyWidth: counted, spacing: spacing)
                            XCTAssertGreaterThanOrEqual(widened, keys)
                            for pinned in 0...2 {
                                XCTAssertGreaterThanOrEqual(KeyboardToolbarOverflow.capacity(
                                    usual: usual, widened: widened, pinned: pinned, reservedSlots: 1,
                                    drawerToggle: true), keys)
                            }
                            // No wider than the keys drawn, give or take the rounding guard.
                            XCTAssertLessThanOrEqual(
                                width, CGFloat(keys) * drawn + CGFloat(keys - 1) * spacing + 0.5 + 1e-6)
                        }
                    }
                }
            }
        }
    }

    func testFloatingHostBarFitsItsKeysThenSharesTheWidthLikeDocked() {
        let row: CGFloat = 9 * 48 + 4.5
        let bar = ToolbarHostBarGeometry(keyCount: 9, edgePadding: 2, fittedRowWidth: row,
                                         slotWidth: 48, minimumSlotWidth: 33)
        // With room to spare it fits its keys, buttons at their own width.
        XCTAssertEqual(bar.barWidth(availableWidth: 1000, buttons: 3, docked: false), row + 144)
        XCTAssertEqual(bar.slotWidth(availableWidth: 1000, buttons: 3, docked: false), 48)
        // Docked, keys and buttons share the full width.
        XCTAssertEqual(bar.barWidth(availableWidth: 1000, buttons: 3, docked: true), 1000)
        XCTAssertEqual(bar.slotWidth(availableWidth: 1000, buttons: 3, docked: true), 83)
        // Short of room, floating shares the width exactly as docked does.
        for available: CGFloat in [300, 366, 450, 560] {
            XCTAssertEqual(bar.barWidth(availableWidth: available, buttons: 3, docked: false), available)
            XCTAssertEqual(bar.slotWidth(availableWidth: available, buttons: 3, docked: false),
                           bar.slotWidth(availableWidth: available, buttons: 3, docked: true))
        }
        // No jump as the room runs out.
        XCTAssertEqual(bar.slotWidth(availableWidth: row + 144, buttons: 3, docked: false), 48)
        XCTAssertEqual(bar.slotWidth(availableWidth: row + 143, buttons: 3, docked: false), 48, accuracy: 0.5)
        // Fewer buttons, a narrower bar.
        XCTAssertEqual(bar.barWidth(availableWidth: 1000, buttons: 2, docked: false), row + 96)
    }

    func testPinnedToolbarSectionsStandApart() {
        let keys = (0..<5).map { Model.Key(title: "\($0)", action: .text("\($0)")) }
        let gap = Model.toolbarSectionGap
        let frames = Model.sectionedFrames(keys: keys, leading: 1, trailing: 1, width: 100 + gap * 2, y: 0, height: 10)
        XCTAssertEqual(frames.map { Double($0.width) }, [20, 20, 20, 20, 20])
        XCTAssertEqual(frames.map { Double($0.minX) }, [0, 20 + gap, 40 + gap, 60 + gap, 80 + gap * 2])
        // Only the sections that have keys are separated.
        let leadingOnly = Model.sectionedFrames(keys: keys, leading: 2, trailing: 0, width: 100 + gap, y: 0, height: 10)
        XCTAssertEqual(leadingOnly.map { Double($0.minX) }, [0, 20, 40 + gap, 60 + gap, 80 + gap])
        // Nothing pinned is the plain row.
        XCTAssertEqual(Model.sectionedFrames(keys: keys, leading: 0, trailing: 0, width: 100, y: 0, height: 10),
                       Model.frames(keys: keys, width: 100, y: 0, height: 10))
    }

    func testCustomDrawersStackAboveFirstRowThenClose() {
        var state = Model.ToolbarDrawerState.closed
        for expected in [[0], [1, 0], [2, 1, 0], []] {
            state = state.toggled(rowCount: 3, cycle: false)
            XCTAssertEqual(state.visibleRows(rowCount: 3), expected)
        }
        XCTAssertEqual(state, .closed)
    }

    func testDrawerDragAdjustsExistingCountAtButtonEdgesAndReverses() {
        var drag = KeyboardToolbarDrawerDrag(initialCount: 2, origin: CGPoint(x: 20, y: 120),
            buttonFrame: CGRect(x: 0, y: 100, width: 40, height: 40), rowHeight: 44)
        XCTAssertNil(drag.update(at: CGPoint(x: 20, y: 120)))
        for (y, count) in [(99.9, 3), (56.0, 3), (55.9, 4), (120.0, 2), (140.1, 1), (184.1, 0), (99.9, 3)] {
            XCTAssertEqual(drag.update(at: CGPoint(x: 20, y: y)), count)
        }
        XCTAssertFalse(drag.isQuickSelection)
    }

    func testDrawerQuickSelectionRequiresOneButtonWidthAndAllowsVerticalReversal() {
        var drag = KeyboardToolbarDrawerDrag(initialCount: 0, origin: CGPoint(x: 20, y: 120),
            buttonFrame: CGRect(x: 0, y: 100, width: 40, height: 40), rowHeight: 44)
        XCTAssertNil(drag.update(at: CGPoint(x: 59.9, y: 120)))
        XCTAssertEqual(drag.update(at: CGPoint(x: 60, y: 120)), 0)
        XCTAssertTrue(drag.isQuickSelection)
        XCTAssertEqual(drag.update(at: CGPoint(x: 20, y: 99.9)), 1)
        XCTAssertEqual(drag.update(at: CGPoint(x: 20, y: 55.9)), 2)
        XCTAssertEqual(drag.update(at: CGPoint(x: 20, y: 99.9)), 1)
        XCTAssertEqual(drag.update(at: CGPoint(x: 20, y: 140.1)), 0)
        XCTAssertTrue(drag.isQuickSelection)
    }

    func testFloatingDrawerResizeKeepsBottomEdgeAndUpdatedAnchor() {
        let available = CGRect(x: 12, y: 36, width: 900, height: 700)
        let original = Model.floatingFrame(in: available, height: 300, anchor: CGPoint(x: 0.8, y: 0.85))
        let expanded = Model.resizedFloatingFrame(original, height: 388, in: available)
        XCTAssertEqual(expanded.maxY, original.maxY)
        XCTAssertEqual(expanded.minX, original.minX)
        let anchor = Model.floatingAnchor(for: expanded, in: available)
        XCTAssertEqual(Model.floatingFrame(in: available, height: 388, anchor: anchor), expanded)
        XCTAssertEqual(Model.resizedFloatingFrame(expanded, height: 300, in: available), original)
        XCTAssertTrue(available.contains(Model.resizedFloatingFrame(original, height: 900, in: available)))
    }

    func testCustomDrawersCycleAndAdaptToSettingsChanges() {
        var state = Model.ToolbarDrawerState.closed
        for expected in [[0], [1], [2], []] {
            state = state.toggled(rowCount: 3, cycle: true)
            XCTAssertEqual(state.visibleRows(rowCount: 3), expected)
        }
        XCTAssertEqual(Model.ToolbarDrawerState.cycling(2).clamped(rowCount: 1), .cycling(0))
        XCTAssertEqual(Model.ToolbarDrawerState.stacked(3).clamped(rowCount: 1), .stacked(1))
        XCTAssertEqual(Model.ToolbarDrawerState.cycling(2).visibleRows(rowCount: 1), [0])
        XCTAssertEqual(Model.ToolbarDrawerState.stacked(3).visibleRows(rowCount: 1), [0])
        XCTAssertEqual(Model.ToolbarDrawerState.stacked(2).toggled(rowCount: 3, cycle: true), .closed)
        XCTAssertEqual(Model.ToolbarDrawerState.cycling(1).toggled(rowCount: 3, cycle: false), .closed)
    }

    func testKeyboardPagesAreReachableInBothDirections() {
        var page = Model.ToolPage.typing
        var visited = Set<Int>()
        for _ in Model.ToolPage.allCases {
            visited.insert(page.rawValue)
            page = page.moved(by: 1)
        }
        XCTAssertEqual(page, .typing)
        XCTAssertEqual(visited.count, Model.ToolPage.allCases.count)
        XCTAssertEqual(Model.ToolPage.typing.moved(by: -1), .shortcuts)
        XCTAssertEqual(Model.ToolPage.navigation.moved(by: -1), .symbols)
    }

    func testDictationIsTheFirstLeftSwipeOnlyWhenEnabled() {
        let enabled = Model.ToolPage.pages(dictation: true)
        let disabled = Model.ToolPage.pages(dictation: false)
        XCTAssertEqual(Model.ToolPage.typing.moved(by: 1, in: enabled), .dictation)
        XCTAssertEqual(Model.ToolPage.dictation.moved(by: 1, in: enabled), .symbols)
        XCTAssertEqual(Model.ToolPage.typing.moved(by: 1, in: disabled), .symbols)
        XCTAssertEqual(Model.ToolPage.symbols.moved(by: -1, in: disabled), .typing)
        XCTAssertEqual(Model.ToolPage.typing.moved(by: -1, in: disabled), .shortcuts)
        // A page that left the set falls back to typing rather than a neighbor.
        XCTAssertEqual(Model.ToolPage.dictation.moved(by: 1, in: disabled), .typing)
    }

    func testPageSwipeRequiresDeliberateHorizontalMovement() {
        XCTAssertEqual(Model.pageSwipe(translation: CGPoint(x: -100, y: 10), duration: 0.1), 1)
        XCTAssertEqual(Model.pageSwipe(translation: CGPoint(x: 100, y: -10), duration: 0.1), -1)
        XCTAssertNil(Model.pageSwipe(translation: CGPoint(x: 40, y: 0), duration: 0.1))
        XCTAssertNil(Model.pageSwipe(translation: CGPoint(x: 100, y: 70), duration: 0.1))
        XCTAssertEqual(Model.pageSwipe(translation: CGPoint(x: 100, y: 0), duration: 0.1), -1)
        XCTAssertNil(Model.pageSwipe(translation: CGPoint(x: 0, y: 100), duration: 0.1))
        XCTAssertNil(Model.pageSwipe(translation: CGPoint(x: -100, y: 0), duration: 0.5), "A slow drag is not a swipe")
    }

    func testHeightSwipeStepsThroughClampedHeights() {
        XCTAssertEqual(Model.heightSwipe(translation: CGPoint(x: 10, y: 100), duration: 0.1), 1)
        XCTAssertEqual(Model.heightSwipe(translation: CGPoint(x: -10, y: -100), duration: 0.1), -1)
        XCTAssertNil(Model.heightSwipe(translation: CGPoint(x: 100, y: 0), duration: 0.1))
        XCTAssertNil(Model.heightSwipe(translation: CGPoint(x: 0, y: 100), duration: 0.5), "A slow drag is not a swipe")
        XCTAssertEqual(Model.Height.large.stepped(by: 1), .medium)
        XCTAssertEqual(Model.Height.large.stepped(by: -1), .extraLarge)
        XCTAssertEqual(Model.Height.extraLarge.stepped(by: -1), .extraLarge)
        XCTAssertEqual(Model.Height.small.stepped(by: 1), .extraSmall)
        XCTAssertEqual(Model.Height.extraSmall.stepped(by: 1), .extraSmall)
        XCTAssertEqual(Model.Height(rawValue: "compact"), .large, "Persisted names still decode")
    }

    func testGrowingFromAFlickKeyTakesALongerStroke() {
        let grow = Model.flickGrowTravel(rowHeight: 54)
        XCTAssertNil(Model.heightSwipe(translation: CGPoint(x: 0, y: -100), duration: 0.1, growTravel: grow))
        XCTAssertEqual(Model.heightSwipe(translation: CGPoint(x: 0, y: -112), duration: 0.1, growTravel: grow), -1)
        XCTAssertEqual(Model.heightSwipe(translation: CGPoint(x: 0, y: 80), duration: 0.1, growTravel: grow), 1,
                       "Shrinking keeps its travel")
    }

    // MARK: Flicks

    /// A touch in the middle of a letter key, which flicks.
    private func flickTouch(on letter: String, in g: Model.TypingGeometry, prior: Model.LetterPrior? = nil)
        -> (touch: Model.TouchSelection, start: CGPoint, index: Int) {
        let index = g.targets.firstIndex { $0.key.action == .text(letter) }!
        let frame = g.targets[index].frame
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let flick = Model.Flick(key: index, origin: start, began: 1, keyHeight: frame.height)
        return (Model.TouchSelection(point: start, selected: index, modifiers: 0, prior: prior, flick: flick), start, index)
    }

    func testQuickUpwardStrokeFlicksInsteadOfSlidingToTheRowAbove() {
        let g = geometry()
        for letter in ["q", "a", "g", "z", "m"] {
            var (touch, start, index) = flickTouch(on: letter, in: g)
            for step in 1...6 {
                let point = CGPoint(x: start.x + Double(step), y: start.y - Double(step) * 8)
                XCTAssertTrue(touch.trackFlick(to: point, at: 1 + Double(step) * 0.016))
            }
            XCTAssertTrue(touch.flicked)
            let end = CGPoint(x: start.x + 6, y: start.y - 48)
            XCTAssertEqual(touch.finish(at: end, time: 1.1, in: g, dockedPad: false), index, letter)
            XCTAssertTrue(touch.flicked)
        }
    }

    func testFlickDecidedByTheLiftAlone() {
        let g = geometry()
        var (touch, start, index) = flickTouch(on: "q", in: g)
        // Above the keys, over the toolbar.
        XCTAssertEqual(touch.finish(at: CGPoint(x: start.x, y: start.y - 60), time: 1.08, in: g, dockedPad: false), index)
        XCTAssertTrue(touch.flicked)
    }

    func testTapsThatRollStayLetters() {
        let g = geometry()
        for (dx, dy) in [(0.0, -14.0), (6, -12), (10, 10), (-12, -4), (0, 17)] {
            var (touch, start, index) = flickTouch(on: "g", in: g)
            let end = CGPoint(x: start.x + dx, y: start.y + dy)
            XCTAssertEqual(touch.finish(at: end, time: 1.05, in: g, dockedPad: false), index)
            XCTAssertFalse(touch.flicked, "\(dx), \(dy)")
        }
    }

    func testSlowSidewaysAndDownwardSlidesStillCorrect() {
        let g = geometry()
        func key(_ letter: String) -> Int { g.targets.firstIndex { $0.key.action == .text(letter) }! }
        func slide(from: String, to: String, time: TimeInterval) -> (Int?, Bool) {
            var (touch, _, _) = flickTouch(on: from, in: g)
            let frame = g.targets[key(to)].frame
            let result = touch.finish(at: CGPoint(x: frame.midX, y: frame.midY), time: time, in: g, dockedPad: false)
            return (result, touch.flicked)
        }
        XCTAssertEqual(slide(from: "a", to: "q", time: 1.5).0, key("q"), "A slow drag up is a correction")
        XCTAssertFalse(slide(from: "a", to: "q", time: 1.5).1)
        XCTAssertEqual(slide(from: "a", to: "s", time: 1.05).0, key("s"))
        XCTAssertEqual(slide(from: "s", to: "z", time: 1.05).0, key("z"))
    }

    func testTopRowFlicksHoweverLongTheFingerRests() {
        let g = geometry()
        let q = g.targets.firstIndex { $0.key.action == .text("q") }!
        let frame = g.targets[q].frame, start = CGPoint(x: frame.midX, y: frame.midY)
        let flick = Model.Flick(key: q, origin: start, began: 1, keyHeight: frame.height, slidesUp: false)
        var touch = Model.TouchSelection(point: start, selected: q, modifiers: 0, flick: flick)
        XCTAssertEqual(touch.finish(at: CGPoint(x: start.x, y: start.y - 30), time: 1.41, in: g, dockedPad: false), q)
        XCTAssertTrue(touch.flicked)
    }

    func testPullingBackTakesTheLetterAndCanFlickAgain() {
        let g = geometry()
        var (touch, start, index) = flickTouch(on: "d", in: g)
        XCTAssertTrue(touch.trackFlick(to: CGPoint(x: start.x, y: start.y - 40), at: 1.1))
        XCTAssertTrue(touch.flicked)
        XCTAssertTrue(touch.trackFlick(to: CGPoint(x: start.x, y: start.y - 5), at: 1.6))
        XCTAssertFalse(touch.flicked)
        var again = touch
        XCTAssertEqual(touch.finish(at: CGPoint(x: start.x, y: start.y - 2), time: 1.7, in: g, dockedPad: false), index)
        XCTAssertFalse(touch.flicked)
        XCTAssertEqual(again.finish(at: CGPoint(x: start.x, y: start.y - 40), time: 1.9, in: g, dockedPad: false), index)
        XCTAssertTrue(again.flicked)
    }

    func testNextFingerTypesAFlickAlreadyMade() {
        let g = geometry()
        var (touch, start, index) = flickTouch(on: "f", in: g)
        XCTAssertTrue(touch.trackFlick(to: CGPoint(x: start.x, y: start.y - 30), at: 1.06))
        // Rollover commits at the last movement, with no lift.
        XCTAssertEqual(touch.finish(at: touch.latestPoint, in: g, dockedPad: false), index)
        XCTAssertTrue(touch.flicked)
        XCTAssertFalse(touch.trackFlick(to: start, at: 1.2), "A typed touch is over")
    }

    func testFlickUsesTheTouchedKeyNotThePredictedOne() {
        let g = geometry()
        let e = g.targets.firstIndex { $0.key.action == .text("e") }!
        let frame = g.targets[e].frame
        let start = CGPoint(x: frame.maxX - 1, y: frame.midY)
        let flick = Model.Flick(key: e, origin: start, began: 1, keyHeight: frame.height)
        // Letter Prediction pulled this tap to R.
        var touch = Model.TouchSelection(point: start, selected: e + 1, modifiers: 0, flick: flick)
        XCTAssertEqual(touch.target, e + 1)
        XCTAssertEqual(touch.finish(at: CGPoint(x: start.x, y: start.y - 35), time: 1.1, in: g, dockedPad: false), e)
    }

    func testCancelledFlickTypesNothing() {
        let g = geometry()
        var (touch, start, _) = flickTouch(on: "f", in: g)
        XCTAssertTrue(touch.trackFlick(to: CGPoint(x: start.x, y: start.y - 30), at: 1.06))
        XCTAssertNil(touch.finish(at: start, time: 1.1, in: g, dockedPad: false, cancelled: true))
    }

    func testFlickReachFollowsTheKeyHeight() {
        XCTAssertEqual(Model.Flick.reach(keyHeight: 60), 24)
        XCTAssertEqual(Model.Flick.reach(keyHeight: 29), 16)
        for height in Model.Height.allCases {
            for (compact, pad) in [(false, false), (true, false), (false, true)] {
                let row = height.rowHeight(verticallyCompact: compact, pad: pad)
                XCTAssertGreaterThan(Model.flickGrowTravel(rowHeight: row), Model.Flick.reach(keyHeight: row) * 2)
            }
        }
    }

    func testDefaultSymbolsReachAllOfPrintableASCII() {
        for layout in [Model.Layout.us, .french, .german, .spanish] {
            var reached = Set<String>()
            for letter in layout.letterRows.joined() {
                guard let symbol = layout.position(of: String(letter))?.defaultCharacter else { continue }
                reached.insert(symbol)
                if let shifted = Model.usShifted(symbol) { reached.insert(shifted) }
            }
            let symbols = (0x21...0x7e).map { String(UnicodeScalar(UInt8($0))) }.filter { !$0.first!.isLetter }
            XCTAssertEqual(Set(symbols).subtracting(reached), [], layout.rawValue)
        }
    }

    func testAHeldModifierStaysChordedUntilItLifts() {
        var modifiers = Model.Modifiers()
        modifiers.begin(.shift)
        XCTAssertFalse(modifiers.isChorded(.shift))
        modifiers.consume()
        XCTAssertTrue(modifiers.isChorded(.shift))
        modifiers.end(.shift, at: 1)
        XCTAssertFalse(modifiers.isChorded(.shift))
    }

    func testEveryTypingKeyHasAPlace() {
        for layout in Model.Layout.allCases {
            for page in Model.Page.allCases {
                let keys = Model.rows(page: page, layout: layout, layoutKey: true).joined()
                for key in keys {
                    XCTAssertNotNil(Model.KeyPlace(key, page: page, layout: layout), "\(layout.rawValue) \(key.title)")
                }
                // The two page keys of a number or symbol page are one place.
                let ids = keys.compactMap { Model.KeyPlace($0, page: page, layout: layout) }.filter { $0 != .page }.map(\.id)
                XCTAssertEqual(Set(ids).count, ids.count, "Two keys on one page share a place: \(layout.rawValue)")
            }
        }
    }

    func testOnlyLettersStartWithASymbolAndHeldKeysKeepTheirHold() {
        for place in Model.KeyPlace.actions + [.character("$")] { XCTAssertNil(place.defaultCharacter) }
        XCTAssertEqual(Model.KeyPlace.actions.filter { !$0.takesHold }, [.shift, .delete, .space, .keyboard, .globe])
        // Stored names: changing one loses what the user put there.
        XCTAssertEqual(Model.KeyPlace.letter(.init(row: 1, column: 4)).id, "1-4")
        XCTAssertEqual(Model.LetterPosition(id: "2-10"), Model.LetterPosition(row: 2, column: 10))
        for other in Model.KeyPlace.actions.map(\.id) + ["character -", "character 1-4"] { XCTAssertNil(Model.LetterPosition(id: other), other) }
        XCTAssertEqual(Model.KeyPlace.actions.map(\.id), ["shift", "delete", "space", "return", "page", "keyboard", "globe"])
    }

    func testSymbolsKeepTheirPlacesAcrossLayouts() {
        for layout in Model.Layout.allCases {
            for (row, letters) in layout.letterRows.enumerated() {
                for (column, letter) in letters.enumerated() {
                    XCTAssertEqual(layout.position(of: String(letter)), Model.LetterPosition(row: row, column: column))
                }
            }
            XCTAssertNil(layout.position(of: " "))
            XCTAssertEqual(layout.letterRows[0].prefix(10).compactMap { layout.position(of: String($0))?.defaultCharacter }.joined(),
                           "1234567890", layout.rawValue)
        }
        XCTAssertNil(Model.Layout.german.position(of: "ü")?.defaultCharacter)
        XCTAssertEqual(Model.Layout.french.position(of: "a")?.defaultCharacter, "1")
        XCTAssertEqual(Model.Layout.ukrainian.position(of: "й")?.defaultCharacter, "1")
    }

    func testBounceFilterOnlyDropsImmediateNearbyDowns() {
        let up = CGPoint(x: 100, y: 100)
        XCTAssertTrue(Model.isTouchBounce(down: CGPoint(x: 105, y: 104), at: 1.03, lastUp: up, at: 1))
        XCTAssertFalse(Model.isTouchBounce(down: CGPoint(x: 105, y: 104), at: 1.05, lastUp: up, at: 1))
        XCTAssertFalse(Model.isTouchBounce(down: CGPoint(x: 120, y: 100), at: 1.01, lastUp: up, at: 1))
    }

    func testMidWordToolbarHitsMustBeClearlyInside() {
        let frame = CGRect(x: 0, y: 0, width: 40, height: 48)
        XCTAssertTrue(Model.isClearlyInside(CGPoint(x: 20, y: 24), frame))
        XCTAssertFalse(Model.isClearlyInside(CGPoint(x: 3, y: 24), frame))
        XCTAssertFalse(Model.isClearlyInside(CGPoint(x: 20, y: 45), frame))
    }

    func testMergedDriftIsFastHorizontalTravel() {
        let key = CGSize(width: 38.6, height: 54)
        let origin = CGPoint(x: 20, y: 27)
        XCTAssertTrue(Model.isMergedDrift(from: origin, to: CGPoint(x: 60, y: 30), elapsed: 0.03, keySize: key))
        XCTAssertFalse(Model.isMergedDrift(from: origin, to: CGPoint(x: 60, y: 30), elapsed: 0.2, keySize: key), "Deliberate slide")
        XCTAssertFalse(Model.isMergedDrift(from: origin, to: CGPoint(x: 30, y: 27), elapsed: 0.03, keySize: key), "Finger roll")
        XCTAssertFalse(Model.isMergedDrift(from: origin, to: CGPoint(x: 30, y: 70), elapsed: 0.03, keySize: key), "Vertical")
    }

    func testMergedDriftUsesTypicalKeyAndNeedsANewKey() {
        for width in [320.0, 390, 1024] {
            let g = geometry(width: width)
            XCTAssertEqual(g.typicalKeySize.width, g.targets[0].frame.width, accuracy: 0.5, "width=\(width)")
            let space = g.targets.firstIndex { $0.key.action == .text(" ") }!
            let spaceFrame = g.targets[space].frame
            let returnFrame = g.targets.first { $0.key.action == .key("\r") }!.frame
            // Measured against Space's own size, this split would be out of reach.
            let edge = CGPoint(x: spaceFrame.maxX - 10, y: spaceFrame.midY)
            XCTAssertTrue(g.splitsMergedDrift(from: edge, to: CGPoint(x: returnFrame.midX, y: returnFrame.midY),
                                              elapsed: 0.03, selected: space), "width=\(width)")
            // A fast slide that stays on Space is still one press, so one space.
            let center = CGPoint(x: spaceFrame.midX, y: spaceFrame.midY)
            XCTAssertFalse(g.splitsMergedDrift(from: center, to: CGPoint(x: center.x + 40, y: center.y),
                                               elapsed: 0.03, selected: space), "width=\(width)")
        }
        XCTAssertFalse(Model.isMergedDrift(from: .zero, to: CGPoint(x: 90, y: 0), elapsed: 0.03, keySize: .zero))
    }

    func testDockedTabletKeepsUncorrectedHitFrames() {
        let g = geometry(width: 1024, touchCorrection: false)
        for (index, target) in g.targets.enumerated() {
            XCTAssertEqual(target.frame.minY, CGFloat(index < 10 ? 0 : index < 19 ? 54 : index < 28 ? 108 : 162))
            XCTAssertEqual(target.frame.height, 54)
        }
    }

    func testLetterRowHitFramesShiftDownWithoutGaps() {
        let rows = (0..<4).map { row in [CGRect(x: 0, y: Double(row) * 54, width: 40, height: 54)] }
        let frames = Model.touchCorrectedFrames(rows).map { $0[0] }
        XCTAssertEqual(frames[0].minY, 0)
        XCTAssertEqual(frames[0].maxY, 54 + 0.038 * 54, accuracy: 0.001)
        XCTAssertEqual(frames[1].maxY, 108 + 0.088 * 54, accuracy: 0.001)
        for index in 1..<4 { XCTAssertEqual(frames[index].minY, frames[index - 1].maxY, accuracy: 0.001) }
        XCTAssertEqual(frames[2].maxY, 162, "Space's top edge stays put")
        XCTAssertEqual(frames[3], rows[3][0])
    }

    func testSpaceApostropheAndReturnLeaveNumberAndSymbolPages() {
        for page in [Model.Page.numbers, .symbols] {
            let keys = Model.rows(page: page).flatMap { $0 }
            XCTAssertEqual(keys.filter(\.returnsToLetters).map(\.action), [.text("'"), .text(" "), .key("\r")])
        }
    }

    func testDetachedBottomRowGivesSwitchKeyWidthToPageAndReturn() {
        for page in [Model.Page.letters, .numbers, .symbols] {
            let bottom = Model.rows(page: page, floating: true)[3]
            let frames = Model.frames(keys: bottom, width: 316, y: 0, height: 54, inset: 2)
            XCTAssertEqual(bottom.reduce(0) { $0 + $1.weight }, Model.rows(page: page)[3].reduce(0) { $0 + $1.weight }, accuracy: 0.001)
            XCTAssertEqual(frames[1].width, 0, "The switch key moves to the footer")
            XCTAssertEqual(frames[0].width, frames[3].width)
            XCTAssertEqual(frames[0].width, 2.5 * 31.2, accuracy: 0.001)
            var placed = frames
            placed[1] = CGRect(x: 8, y: 66, width: 56, height: 40)
            let g = Model.typingGeometry(keys: [bottom], frames: [placed], minX: 0, width: 316, overhang: 0, touchCorrection: true)
            XCTAssertNil(g.hit(at: CGPoint(x: 36, y: 86)), "Footer touches belong to the switch button")
            XCTAssertEqual(g.hit(at: CGPoint(x: 36, y: 53)), 0)
        }
    }

    func testARebuildKeepsLatchedModifiersButReleasesHeldTouches() {
        var modifiers = Model.Modifiers()
        modifiers.begin(.control)
        modifiers.end(.control, at: 1)
        modifiers.begin(.alt)
        modifiers.end(.alt, at: 2)
        modifiers.begin(.alt)
        modifiers.end(.alt, at: 2.2)
        modifiers.begin(.shift)
        modifiers.cancelHeld()
        XCTAssertTrue(modifiers.isActive(.control))
        XCTAssertTrue(modifiers.locked.contains(.alt))
        XCTAssertFalse(modifiers.isActive(.shift))
        modifiers.consume()
        XCTAssertFalse(modifiers.isActive(.control))
        XCTAssertTrue(modifiers.isActive(.alt))
    }

    func testTheLayoutKeyWaitsForAHeldModifier() {
        var pending = Model.PendingLayout()
        // With no finger on a modifier the layout shows at once.
        XCTAssertEqual(pending.request(.ukrainian, showing: .us, holding: false, fingersDown: false), .ukrainian)
        XCTAssertNil(pending.layout)
        XCTAssertNil(pending.request(.us, showing: .us, holding: false, fingersDown: false))
        // With one it waits, through every finger still down.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: true, fingersDown: true))
        XCTAssertEqual(pending.layout, .ukrainian)
        XCTAssertNil(pending.release(fingersDown: true))
        XCTAssertEqual(pending.layout, .ukrainian)
        // The key steps on from the layout that waits, and a later choice
        // replaces it. Back on the layout showing, nothing waits.
        let layouts: [Model.Layout] = [.us, .ukrainian, .german]
        XCTAssertEqual(pending.next(after: .us, in: layouts), .german)
        XCTAssertNil(pending.request(.german, showing: .us, holding: true, fingersDown: true))
        XCTAssertEqual(pending.layout, .german)
        XCTAssertEqual(pending.next(after: .us, in: layouts), .us)
        XCTAssertNil(pending.request(.us, showing: .us, holding: true, fingersDown: true))
        XCTAssertNil(pending.layout)
        XCTAssertEqual(pending.next(after: .us, in: [.us, .ukrainian]), .ukrainian)
        // It shows once, when the last finger lifts.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: true, fingersDown: true))
        XCTAssertEqual(pending.release(fingersDown: false), .ukrainian)
        XCTAssertNil(pending.release(fingersDown: false))
        // A cancelled hold takes it along.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: true, fingersDown: true))
        pending.cancel()
        XCTAssertNil(pending.release(fingersDown: false))
        // A choice made with no finger left does not wait behind an older one.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: true, fingersDown: true))
        XCTAssertEqual(pending.request(.german, showing: .us, holding: false, fingersDown: false), .german)
        XCTAssertNil(pending.layout)
        // Once the modifier has lifted, a letter still down keeps a new choice
        // waiting as it kept the first, and the layout showing ends the wait.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: true, fingersDown: true))
        XCTAssertNil(pending.request(.german, showing: .us, holding: false, fingersDown: true))
        XCTAssertEqual(pending.layout, .german)
        XCTAssertNil(pending.release(fingersDown: true))
        XCTAssertNil(pending.request(.us, showing: .us, holding: false, fingersDown: true))
        XCTAssertNil(pending.layout)
        // With nothing waiting, a finger on a letter holds no choice back.
        XCTAssertEqual(pending.request(.ukrainian, showing: .us, holding: false, fingersDown: true), .ukrainian)
        XCTAssertNil(pending.layout)
    }

    func testAChordTypedWhileALayoutWaitsLatchesNothing() {
        var modifiers = Model.Modifiers()
        var pending = Model.PendingLayout()
        // Alt latched and Shift locked. Neither is a finger on a key: the
        // layout key does not wait for them.
        modifiers.begin(.alt)
        modifiers.end(.alt, at: 1)
        modifiers.begin(.shift)
        modifiers.end(.shift, at: 2)
        modifiers.begin(.shift)
        modifiers.end(.shift, at: 2.2)
        XCTAssertEqual(modifiers.oneShot, [.alt])
        XCTAssertEqual(modifiers.locked, [.shift])
        XCTAssertFalse(modifiers.isHolding)
        XCTAssertEqual(
            pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding),
            .ukrainian)
        XCTAssertNil(pending.layout)
        // A finger on the toolbar's Ctrl.
        modifiers.begin(.control)
        XCTAssertTrue(modifiers.isHolding)
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        // The layout key.
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        XCTAssertEqual(pending.layout, .ukrainian)
        // A letter goes down and up on the layout still showing: one chord.
        let captured = modifiers.rawValue
        XCTAssertEqual(captured, 11)
        modifiers.consume(captured)
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding))
        XCTAssertEqual(modifiers.rawValue, 9)
        // Ctrl lifts after a rest. It made a chord, so it neither latches nor locks.
        modifiers.endSweep(sweep.modifiers, at: 10.4, holding: sweep.holding(at: 10.4))
        XCTAssertEqual(modifiers.rawValue, 8)
        XCTAssertTrue(modifiers.oneShot.isEmpty)
        XCTAssertEqual(pending.release(fingersDown: modifiers.isHolding), .ukrainian)
        // Showing the layout cancels as any rebuild does.
        modifiers.cancelHeld()
        XCTAssertEqual(modifiers.locked, [.shift])
        XCTAssertEqual(modifiers.rawValue, 8)
    }

    func testAModifierLiftedWithoutAChordLatchesBeforeItsLayoutShows() {
        // A tap's worth of Ctrl on the toolbar latches for the next key.
        var modifiers = Model.Modifiers()
        var pending = Model.PendingLayout()
        modifiers.begin(.control)
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        modifiers.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertEqual(modifiers.oneShot, [.control])
        XCTAssertEqual(pending.release(fingersDown: modifiers.isHolding), .ukrainian)
        modifiers.cancelHeld()
        XCTAssertEqual(modifiers.oneShot, [.control])
        modifiers.consume(modifiers.rawValue)
        XCTAssertEqual(modifiers.rawValue, 0)
        // A rest on it locks.
        var rested = Model.Modifiers()
        rested.begin(.control)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: rested.isHolding, fingersDown: rested.isHolding))
        rested.endSweep(sweep.modifiers, at: 10.5, holding: sweep.holding(at: 10.5))
        XCTAssertEqual(rested.locked, [.control])
        XCTAssertEqual(pending.release(fingersDown: rested.isHolding), .ukrainian)
        // Shift on the typing rows has no sweep.
        var shift = Model.Modifiers()
        shift.begin(.shift)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: shift.isHolding, fingersDown: shift.isHolding))
        shift.end(.shift, at: 1)
        XCTAssertEqual(shift.oneShot, [.shift])
        XCTAssertEqual(pending.release(fingersDown: shift.isHolding), .ukrainian)
    }

    func testAWaitingLayoutLetsALetterStillDownFinishItsChord() {
        var modifiers = Model.Modifiers()
        var pending = Model.PendingLayout()
        modifiers.begin(.control)
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        // The letter goes down under Ctrl, and Ctrl lifts first.
        let captured = modifiers.rawValue
        var letterDown = true
        modifiers.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding || letterDown))
        XCTAssertEqual(pending.layout, .ukrainian)
        // The layout key again, before the letter lifts: the next layout
        // waits for the letter as the first did.
        XCTAssertFalse(modifiers.isHolding)
        let next = pending.next(after: .us, in: [.us, .ukrainian, .german])
        XCTAssertEqual(next, .german)
        XCTAssertNil(pending.request(next, showing: .us, holding: modifiers.isHolding,
                                     fingersDown: modifiers.isHolding || letterDown))
        XCTAssertEqual(pending.layout, .german)
        // The letter lifts as the chord it was pressed as, and then the layout shows.
        modifiers.consume(captured)
        letterDown = false
        XCTAssertEqual(captured, 1)
        XCTAssertEqual(modifiers.rawValue, 0)
        XCTAssertEqual(pending.release(fingersDown: modifiers.isHolding || letterDown), .german)
    }

    func testACancelledModifierDropsItsWaitingLayout() {
        // One touch swept across Ctrl and Alt, as in the toolbar's scrolling row.
        var modifiers = Model.Modifiers()
        var pending = Model.PendingLayout()
        modifiers.begin(.control)
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        XCTAssertTrue(sweep.hover("alt", modifier: .alt, at: 10.05))
        modifiers.begin(.alt)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        pending.cancel()
        modifiers.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1), cancelled: true)
        XCTAssertEqual(modifiers.rawValue, 0)
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding))
        // A rebuild that ends every hold.
        modifiers.begin(.control)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        pending.cancel()
        modifiers.cancelHeld()
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding))
        XCTAssertEqual(modifiers.rawValue, 0)
    }

    func testChangingPagesKeepsAModifierHeldOnTheToolbar() {
        let none: [Model.ModifierSweep<String>] = []
        var modifiers = Model.Modifiers()
        // Alt latched, Shift locked, and a finger on the toolbar's Ctrl.
        modifiers.begin(.alt)
        modifiers.end(.alt, at: 1)
        modifiers.begin(.shift)
        modifiers.end(.shift, at: 2)
        modifiers.begin(.shift)
        modifiers.end(.shift, at: 2.2)
        modifiers.begin(.control)
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        // Any other rebuild takes the toolbar's caps, and Ctrl with them.
        var rebuilt = modifiers
        rebuilt.cancelHeld()
        XCTAssertEqual(rebuilt.rawValue, 10)
        // 123 leaves the toolbar as it is.
        XCTAssertFalse(modifiers.keepToolbarHolds(fixed: [sweep], scrolling: none))
        XCTAssertTrue(modifiers.isHolding)
        XCTAssertEqual(modifiers.rawValue, 11)
        // [ is one chord with all three, and spends only the latched one.
        modifiers.consume(modifiers.rawValue)
        XCTAssertEqual(modifiers.rawValue, 9)
        // Ctrl lifts after a rest. It made a chord, so it neither latches nor locks.
        modifiers.endSweep(sweep.modifiers, at: 10.4, holding: sweep.holding(at: 10.4))
        XCTAssertEqual(modifiers.rawValue, 8)
        XCTAssertTrue(modifiers.oneShot.isEmpty)
        XCTAssertEqual(modifiers.locked, [.shift])
        // A touch on caps the toolbar has replaced is not kept, and ends unlatched.
        var stale = Model.Modifiers()
        stale.begin(.control)
        XCTAssertTrue(stale.keepToolbarHolds(fixed: none, scrolling: none))
        XCTAssertEqual(stale.rawValue, 0)
        // With no finger down nothing ends.
        XCTAssertFalse(stale.keepToolbarHolds(fixed: none, scrolling: none))
    }

    func testAModifierHeldThroughAPageChangeLiftsAsItWouldWithoutOne() {
        let none: [Model.ModifierSweep<String>] = []
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        // A chord before the page change is still one after it.
        var chorded = Model.Modifiers()
        chorded.begin(.control)
        chorded.consume()
        XCTAssertFalse(chorded.keepToolbarHolds(fixed: [sweep], scrolling: none))
        chorded.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertEqual(chorded.rawValue, 0)
        // Lifted with no key pressed, a tap's worth of Ctrl latches.
        var tapped = Model.Modifiers()
        tapped.begin(.control)
        XCTAssertFalse(tapped.keepToolbarHolds(fixed: [sweep], scrolling: none))
        tapped.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertEqual(tapped.oneShot, [.control])
        // And a rest on it locks.
        var rested = Model.Modifiers()
        rested.begin(.control)
        XCTAssertFalse(rested.keepToolbarHolds(fixed: [sweep], scrolling: none))
        rested.endSweep(sweep.modifiers, at: 10.5, holding: sweep.holding(at: 10.5))
        XCTAssertEqual(rested.locked, [.control])
    }

    func testChangingPagesEndsAShiftHeldOnTheTypingRows() {
        let none: [Model.ModifierSweep<String>] = []
        // Only the letters have a Shift, so one held there loses its key.
        for layout in [Model.Layout.us, .ukrainian] {
            let shifts = Model.rows(page: .letters, layout: layout).joined().filter { $0.action == .modifier(.shift) }
            XCTAssertEqual(shifts.count, 1)
        }
        for page in [Model.Page.numbers, .symbols] {
            XCTAssertFalse(Model.rows(page: page).joined().contains {
                if case .modifier = $0.action { return true }
                return false
            })
        }
        var shift = Model.Modifiers()
        shift.begin(.shift)
        XCTAssertTrue(shift.keepToolbarHolds(fixed: none, scrolling: none))
        XCTAssertEqual(shift.rawValue, 0)
        // One touch swept Ctrl and Alt in the toolbar's scrolling row, and
        // another finger is on the typing rows' Shift.
        var modifiers = Model.Modifiers()
        modifiers.begin(.control)
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        XCTAssertTrue(sweep.hover("alt", modifier: .alt, at: 10.05))
        modifiers.begin(.alt)
        modifiers.begin(.shift)
        XCTAssertFalse(modifiers.keepToolbarHolds(fixed: none, scrolling: [sweep]))
        XCTAssertEqual(modifiers.rawValue, 3)
        XCTAssertTrue(modifiers.oneShot.isEmpty)
        XCTAssertTrue(modifiers.locked.isEmpty)
        // The swipe settles as it would have: lifted at once, both latch.
        modifiers.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertEqual(modifiers.oneShot, [.control, .alt])
        // A finger on a fixed key and another in the scrolling row both stay.
        let control = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        let alt = Model.ModifierSweep("alt", modifier: .alt, at: 10)
        var both = Model.Modifiers()
        both.begin(.control)
        both.begin(.alt)
        XCTAssertFalse(both.keepToolbarHolds(fixed: [control], scrolling: [alt]))
        XCTAssertEqual(both.rawValue, 3)
        XCTAssertFalse(both.keepToolbarHolds(fixed: [control], scrolling: none))
        XCTAssertEqual(both.rawValue, 1)
        XCTAssertTrue(both.keepToolbarHolds(fixed: none, scrolling: none))
        XCTAssertEqual(both.rawValue, 0)
    }

    func testAShiftHeldOnTheToolbarOutlastsTheOneOnTheTypingRows() {
        let none: [Model.ModifierSweep<String>] = []
        // Shift is held twice, on the toolbar and on the typing rows.
        let shift = Model.ModifierSweep("shift", modifier: .shift, at: 10)
        var modifiers = Model.Modifiers()
        modifiers.begin(.shift)
        modifiers.begin(.shift)
        // The typing rows' key goes; the toolbar's finger still holds it.
        XCTAssertFalse(modifiers.keepToolbarHolds(fixed: [shift], scrolling: none))
        XCTAssertTrue(modifiers.isHolding)
        XCTAssertEqual(modifiers.rawValue, 8)
        modifiers.consume(8)
        modifiers.endSweep(shift.modifiers, at: 10.4, holding: shift.holding(at: 10.4))
        XCTAssertEqual(modifiers.rawValue, 0)
    }

    func testAWaitingLayoutOutlastsAPageChangeThatKeepsItsHold() {
        let none: [Model.ModifierSweep<String>] = []
        // Ctrl held on the toolbar, the layout key, 123, [ and then the lift.
        var modifiers = Model.Modifiers()
        var pending = Model.PendingLayout()
        modifiers.begin(.control)
        let sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 10)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        if modifiers.keepToolbarHolds(fixed: [sweep], scrolling: none) { pending.cancel() }
        XCTAssertEqual(pending.layout, .ukrainian)
        modifiers.consume(modifiers.rawValue)
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding))
        modifiers.endSweep(sweep.modifiers, at: 10.4, holding: sweep.holding(at: 10.4))
        XCTAssertEqual(modifiers.rawValue, 0)
        XCTAssertEqual(pending.release(fingersDown: modifiers.isHolding), .ukrainian)
        // Ctrl lifts with a key still down: the page change then ends no hold.
        modifiers.begin(.control)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: true))
        modifiers.endSweep(sweep.modifiers, at: 10.1, holding: sweep.holding(at: 10.1))
        XCTAssertFalse(modifiers.isHolding)
        XCTAssertNil(pending.release(fingersDown: true))
        if modifiers.keepToolbarHolds(fixed: none, scrolling: none) { pending.cancel() }
        XCTAssertEqual(pending.layout, .ukrainian)
        XCTAssertEqual(pending.release(fingersDown: false), .ukrainian)
        // Shift on the typing rows was the hold it waited for: it goes with the key.
        modifiers.begin(.shift)
        XCTAssertNil(pending.request(.ukrainian, showing: .us, holding: modifiers.isHolding, fingersDown: modifiers.isHolding))
        if modifiers.keepToolbarHolds(fixed: none, scrolling: none) { pending.cancel() }
        XCTAssertNil(pending.layout)
        XCTAssertNil(pending.release(fingersDown: modifiers.isHolding))
    }

    func testAPageChangeCanSplitRowsItsLettersCouldNot() {
        // Split in the middle, each side takes the widest half-row at 30 points
        // a key or not at all. Rows of eleven letters and more need wider halves
        // than the numbers, so between those widths 123 turns the split on, and
        // the toolbar is rebuilt with it.
        func splits(_ page: Model.Page, _ layout: Model.Layout, width: Double) -> Bool {
            let rows = Model.splitRows(Model.rows(page: page, layout: layout, layoutKey: true))
            return Model.splitMetrics(rows, width: width, fold: (width / 2)...(width / 2)) != nil
        }
        let expected: [(Model.Layout, [Double: (letters: Bool, numbers: Bool)])] = [
            (.us, [356: (false, false), 370: (true, true), 386: (true, true), 390: (true, true), 420: (true, true)]),
            (.ukrainian, [356: (false, false), 370: (false, true), 386: (false, true), 390: (true, true), 420: (true, true)]),
            (.german, [356: (false, false), 370: (false, true), 386: (false, true), 390: (true, true), 420: (true, true)]),
            (.turkish, [356: (false, false), 370: (false, true), 386: (false, true), 390: (false, true), 420: (true, true)]),
        ]
        for (layout, widths) in expected {
            for (width, split) in widths {
                XCTAssertEqual(splits(.letters, layout, width: width), split.letters, "\(layout) letters at \(width)")
                XCTAssertEqual(splits(.numbers, layout, width: width), split.numbers, "\(layout) numbers at \(width)")
                XCTAssertEqual(splits(.symbols, layout, width: width), split.numbers, "\(layout) symbols at \(width)")
            }
        }
    }

    func testKeyContrastAcrossAppearancePressedAndLockedStates() {
        func luminance(_ white: Double) -> Double {
            white <= 0.04045 ? white / 12.92 : pow((white + 0.055) / 1.055, 2.4)
        }
        for dark in [false, true] {
            for pressed in [false, true] {
                for selected in [false, true] {
                    let colors = Model.keyColors(dark: dark, pressed: pressed, selected: selected)
                    let a = luminance(colors.background), b = luminance(colors.ink)
                    XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
                }
            }
        }
    }

    func testDoubleTapTimingMatchesOriginalToolbar() {
        var state = Model.Modifiers()
        state.begin(.control); state.end(.control, at: 1)
        state.begin(.control); state.end(.control, at: 1.45)
        XCTAssertEqual(state.locked, [.control])
        state.consume()
        XCTAssertEqual(state.rawValue, 1)
        state.begin(.control); state.end(.control, at: 2)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testModifierSweepLatchesEveryModifierAsOneShot() {
        var state = Model.Modifiers()
        state.begin(.control); state.begin(.alt)
        state.endSweep([.control, .alt], at: 1, holding: false)
        XCTAssertEqual(state.oneShot, [.control, .alt])
        state.consume()
        XCTAssertEqual(state.rawValue, 0)
    }

    func testHeldModifierSweepLocksAndClearsFromLockedStart() {
        var state = Model.Modifiers()
        state.begin(.control); state.begin(.shift)
        XCTAssertEqual(state.heldSweepLocks([.control, .shift]), true)
        state.endSweep([.control, .shift], at: 1, holding: true)
        XCTAssertEqual(state.locked, [.control, .shift])
        state.begin(.control)
        XCTAssertEqual(state.heldSweepLocks([.control]), false)
        state.endSweep([.control], at: 2, holding: true)
        XCTAssertEqual(state.locked, [.shift])
    }

    func testHoldingOneLockedModifierAsksForDoublePress() {
        var state = Model.Modifiers()
        state.begin(.command)
        XCTAssertNil(state.heldSweepDoublePress([.command], holding: true))
        state.endSweep([.command], at: 1, holding: true)
        XCTAssertEqual(state.locked, [.command])
        state.begin(.command)
        XCTAssertNil(state.heldSweepDoublePress([.command], holding: false))
        XCTAssertEqual(state.heldSweepDoublePress([.command], holding: true), .command)
        state.endSweep([.command], at: 2, holding: true)
        XCTAssertEqual(state.rawValue, 0)
        state.begin(.command); state.begin(.shift)
        state.endSweep([.command, .shift], at: 3, holding: true)
        state.begin(.command); state.begin(.shift)
        XCTAssertNil(state.heldSweepDoublePress([.command, .shift], holding: true))
    }

    func testModifierSweepFromActiveModifierClearsSelection() {
        var state = Model.Modifiers()
        state.begin(.control); state.end(.control, at: 1)
        state.begin(.control); state.begin(.alt)
        state.endSweep([.control, .alt], at: 2, holding: false)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testModifierSweepUsedByKeyIsChord() {
        var state = Model.Modifiers()
        state.begin(.control); state.begin(.alt)
        state.consume()
        XCTAssertNil(state.heldSweepLocks([.control, .alt]))
        state.endSweep([.control, .alt], at: 1, holding: true)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testCancelledModifierSweepLeavesStateAlone() {
        var state = Model.Modifiers()
        state.begin(.control); state.begin(.alt)
        state.endSweep([.control, .alt], at: 1, holding: true, cancelled: true)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testModifierSweepReentryRestartsHold() {
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 0)
        XCTAssertTrue(sweep.hover("alt", modifier: .alt, at: 0.05))
        XCTAssertTrue(sweep.hover("ctrl", modifier: .control, at: 0.19))
        XCTAssertEqual(sweep.modifiers, [.control, .alt])
        XCTAssertFalse(sweep.holding(at: 0.26))
        XCTAssertTrue(sweep.holding(at: 0.39))
    }

    func testModifierSweepRestartsAfterLeavingAndReturningToSameKey() {
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 0)
        XCTAssertFalse(sweep.hover("ctrl", modifier: .control, at: 0.1))
        XCTAssertFalse(sweep.hover(nil, modifier: nil, at: 0.15))
        XCTAssertTrue(sweep.hover("ctrl", modifier: .control, at: 0.18))
        XCTAssertFalse(sweep.holding(at: 0.3))
        XCTAssertEqual(sweep.modifiers, [.control])
    }

    func testHeldModifierSweepStaysHeldForLaterKeys() {
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 0)
        XCTAssertFalse(sweep.commitHold(at: 0.1))
        XCTAssertTrue(sweep.commitHold(at: 0.2))
        XCTAssertTrue(sweep.hover("alt", modifier: .alt, at: 0.3))
        XCTAssertTrue(sweep.holding(at: 0.35))
    }

    func testModifierSweepHoldWaitsWhileOffEveryModifier() {
        var sweep = Model.ModifierSweep("ctrl", modifier: .control, at: 0)
        XCTAssertFalse(sweep.hover(nil, modifier: nil, at: 0.1))
        XCTAssertFalse(sweep.commitHold(at: 0.4))
        XCTAssertFalse(sweep.holding(at: 0.4))
        XCTAssertTrue(sweep.hover("ctrl", modifier: .control, at: 0.5))
        XCTAssertFalse(sweep.holding(at: 0.55))
        XCTAssertTrue(sweep.commitHold(at: 0.71))
    }

    func testModifierTapIsOneShot() {
        var state = Model.Modifiers()
        state.begin(.control)
        state.end(.control, at: 1)
        XCTAssertEqual(state.rawValue, 1)
        state.consume()
        XCTAssertEqual(state.rawValue, 0)
    }

    func testDoubleTapLocksUntilTappedAgain() {
        var state = Model.Modifiers()
        state.begin(.shift); state.end(.shift, at: 1)
        state.begin(.shift); state.end(.shift, at: 1.2)
        state.consume()
        XCTAssertEqual(state.locked, [.shift])
        state.begin(.shift); state.end(.shift, at: 2)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testHeldChordRemainsActiveAcrossLettersAndDoesNotLatch() {
        var state = Model.Modifiers()
        state.begin(.control); state.begin(.alt)
        XCTAssertEqual(state.rawValue, 3)
        state.consume(); state.consume()
        XCTAssertEqual(state.rawValue, 3)
        state.end(.control, at: 2); state.end(.alt, at: 2)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testCancelledModifierDoesNotLatch() {
        var state = Model.Modifiers()
        state.begin(.control); state.end(.control, at: 1, cancelled: true)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testConsumedModifierCannotAccidentallyBecomeLockedOnNextTap() {
        var state = Model.Modifiers()
        state.begin(.control); state.end(.control, at: 1)
        state.consume()
        state.begin(.control); state.end(.control, at: 1.1)
        XCTAssertTrue(state.locked.isEmpty)
        XCTAssertEqual(state.oneShot, [.control])
    }

    func testResetClearsEveryModifierState() {
        var state = Model.Modifiers()
        state.begin(.shift); state.end(.shift, at: 1)
        state.begin(.shift); state.end(.shift, at: 1.1)
        state.begin(.control)
        state.reset()
        XCTAssertEqual(state.rawValue, 0)
        state.end(.control, at: 1.2, cancelled: true)
        XCTAssertEqual(state.rawValue, 0)
    }

    func testTypingRowsFillTheirBoundsWithoutOverlapping() {
        for width in [320.0, 375, 393, 440, 568, 744, 1024, 1366] {
            for page in Model.Page.allCases {
                let rows = Model.rows(page: page)
                XCTAssertEqual(rows.count, 4)
                for (row, keys) in rows.enumerated() {
                    let inset = page == .letters && row == 1 ? width / 20 : 2
                    let frames = Model.frames(keys: keys, width: width, y: Double(row) * 54, height: 54, inset: inset)
                    XCTAssertEqual(frames.count, keys.count)
                    XCTAssertEqual(frames.first!.minX, inset, accuracy: 0.001)
                    XCTAssertEqual(frames.last!.maxX, width - inset, accuracy: 0.001)
                    for (left, right) in zip(frames, frames.dropFirst()) {
                        XCTAssertEqual(left.maxX, right.minX, accuracy: 0.001)
                        XCTAssertGreaterThan(left.width, 25)
                    }
                }
            }
        }
    }

    func testFixedHostHeightKeepsKeysOnTheBottomEdge() {
        // Duo laptop pose: UIKit fixes the input view at 445pt.
        // Full height: 48pt toolbar and a 34pt home-indicator inset.
        let roomy = Model.fixedHeightLayout(height: 445, chrome: 82, rowCount: 4)
        XCTAssertEqual(roomy.rowHeight, 80, accuracy: 0.001)
        XCTAssertEqual(roomy.top, 43, accuracy: 0.001)
        // Two drawer rows: rows shrink to fit instead of spilling below.
        let drawers = Model.fixedHeightLayout(height: 445, chrome: 170, rowCount: 4)
        XCTAssertEqual(drawers.rowHeight, 68.75, accuracy: 0.001)
        XCTAssertEqual(drawers.top, 0, accuracy: 0.001)
        XCTAssertEqual(drawers.top + 170 + drawers.rowHeight * 4, 445, accuracy: 0.001)
        // A toolbar-only host moves its toolbar down to the bottom edge.
        let toolbar = Model.fixedHeightLayout(height: 445, chrome: 48, rowCount: 0)
        XCTAssertEqual(toolbar.top, 397, accuracy: 0.001)
    }

    func testSplitRowsMirrorTheSystemHalves() {
        let rows = Model.splitRows(Model.rows(page: .letters))
        func titles(_ keys: [Model.Key]) -> [String] { keys.map(\.title) }
        XCTAssertEqual(titles(rows[0].left).joined(), "qwert")
        XCTAssertEqual(titles(rows[0].right).joined(), "yuiop")
        // Odd rows repeat their middle key in both halves.
        XCTAssertEqual(titles(rows[1].left).joined(), "asdfg")
        XCTAssertEqual(titles(rows[1].right).joined(), "ghjkl")
        XCTAssertEqual(titles(rows[2].left), ["Shift", "z", "x", "c", "v"])
        XCTAssertEqual(titles(rows[2].right), ["v", "b", "n", "m", "Delete"])
        XCTAssertEqual(rows[3].left.map(\.action), [.page, .switchKeyboard, .text(" ")])
        XCTAssertEqual(rows[3].right.map(\.action), [.text(" "), .key("\r")])
        // Space widens each bottom half to the widest row.
        for half in [rows[3].left, rows[3].right] {
            XCTAssertEqual(half.reduce(0) { $0 + $1.weight }, 5.5, accuracy: 0.001)
        }
    }

    func testLayoutKeyTakesItsWidthFromSpaceOnEveryPage() {
        func weight(_ keys: [Model.Key]) -> Double { keys.reduce(0) { $0 + $1.weight } }
        for page in Model.Page.allCases {
            let plain = Model.rows(page: page)
            let rows = Model.rows(page: page, layoutKey: true)
            XCTAssertEqual(Array(rows.prefix(3)), Array(plain.prefix(3)))
            // Beside the page key, where Apple's keyboards have their globe.
            XCTAssertEqual(rows[3].map(\.action), [.page, .nextLayout, .switchKeyboard, .text(" "), .key("\r")])
            for (weight, expected) in zip(rows[3].map(\.weight), [1.25, 1.1, 1.15, 4.7, 1.8]) {
                XCTAssertEqual(weight, expected, accuracy: 0.001)
            }
            XCTAssertEqual(weight(rows[3]), weight(plain[3]), accuracy: 0.001)
            // The other keys are the ones a single layout has.
            XCTAssertEqual(rows[3].filter { $0.action != .nextLayout && $0.action != .text(" ") },
                           plain[3].filter { $0.action != .text(" ") })
            // On a detached card it joins the switch key in the footer.
            let floating = Model.rows(page: page, floating: true, layoutKey: true)[3]
            XCTAssertEqual(floating, {
                var keys = Model.rows(page: page, floating: true)[3]
                keys.insert(rows[3][1], at: 1)
                keys[1].weight = 0
                return keys
            }())
            let frames = Model.frames(keys: floating, width: 316, y: 0, height: 54, inset: 2)
            XCTAssertEqual(frames[1].width, 0)
            XCTAssertEqual(frames[2].width, 0)
        }
        XCTAssertFalse(Model.rows(page: .letters).joined().contains { $0.action == .nextLayout })
    }

    func testLayoutKeyFitsTheSplitHalves() {
        func weight(_ keys: [Model.Key]) -> Double { keys.reduce(0) { $0 + $1.weight } }
        for layout in [Model.Layout.us, .ukrainian] {
            let rows = Model.rows(page: .letters, layout: layout, layoutKey: true)
            let split = Model.splitRows(rows)
            let widest = split.prefix(3).flatMap { [weight($0.left), weight($0.right)] }.max() ?? 0
            XCTAssertEqual(split[3].left.map(\.action), [.page, .nextLayout, .switchKeyboard, .text(" ")])
            XCTAssertEqual(split[3].right.map(\.action), [.text(" "), .key("\r")])
            for half in [split[3].left, split[3].right] {
                XCTAssertEqual(weight(half), widest, accuracy: 0.001, "\(layout)")
            }
            // The halves need no more room than they do without the key.
            XCTAssertEqual(widest, Model.splitRows(Model.rows(page: .letters, layout: layout))
                .flatMap { [weight($0.left), weight($0.right)] }.max() ?? 0, accuracy: 0.001)
        }
        // Eleven letters: н is in both halves, as G is for US English.
        let ukrainian = Model.splitRows(Model.rows(page: .letters, layout: .ukrainian, layoutKey: true))
        XCTAssertEqual(ukrainian[0].left.map(\.title).joined(), "йцукен")
        XCTAssertEqual(ukrainian[0].right.map(\.title).joined(), "нгшщзх")
    }

    func testEnabledLayoutsAlwaysHoldTheCurrentAndALatinLayout() {
        typealias Layout = Model.Layout
        XCTAssertEqual(Layout.us.enabledLayouts([]), [.us])
        XCTAssertEqual(Layout.german.enabledLayouts([]), [.german])
        // Another script cannot type a command, so US English comes with it.
        XCTAssertEqual(Layout.ukrainian.enabledLayouts([]), [.ukrainian, .us])
        XCTAssertEqual(Layout.ukrainian.enabledLayouts([Layout.ukrainian.rawValue]), [.ukrainian, .us])
        let stored = [Layout.us, .ukrainian].map(\.rawValue)
        XCTAssertEqual(Layout.us.enabledLayouts(stored), [.us, .ukrainian])
        XCTAssertEqual(Layout.ukrainian.enabledLayouts(stored), [.us, .ukrainian])
        // A layout saved from elsewhere, by sync or the config file, joins in front.
        XCTAssertEqual(Layout.german.enabledLayouts(stored), [.german, .us, .ukrainian])
        // Repeats and a newer build's layouts are passed over.
        XCTAssertEqual(Layout.us.enabledLayouts(["ukrainian", "klingon", "us", "ukrainian"]), [.ukrainian, .us])
        for layout in Layout.allCases {
            for stored in [[], ["klingon"], [Layout.ukrainian.rawValue], Layout.allCases.map(\.rawValue)] {
                let layouts = layout.enabledLayouts(stored)
                XCTAssertTrue(layouts.contains(layout))
                XCTAssertTrue(layouts.contains(where: \.isLatin))
                XCTAssertEqual(Set(layouts).count, layouts.count)
            }
        }
    }

    func testNextLayoutWraps() {
        typealias Layout = Model.Layout
        let layouts: [Layout] = [.us, .ukrainian, .german]
        XCTAssertEqual(Layout.us.next(in: layouts), .ukrainian)
        XCTAssertEqual(Layout.ukrainian.next(in: layouts), .german)
        XCTAssertEqual(Layout.german.next(in: layouts), .us)
        XCTAssertEqual(Layout.us.next(in: [.us]), .us)
        XCTAssertEqual(Layout.french.next(in: layouts), .us)
        XCTAssertEqual(Layout.french.next(in: []), .french)
    }

    func testStoredLayoutsKeepWhatThisBuildDoesNotKnow() {
        typealias Layout = Model.Layout
        XCTAssertEqual(Layout.storedLayouts([.us, .ukrainian], keeping: []), ["us", "ukrainian"])
        // A newer build's layouts keep their places among the ones written.
        XCTAssertEqual(Layout.storedLayouts([.ukrainian, .us], keeping: ["us", "klingon", "ukrainian", "vulcan"]),
                       ["ukrainian", "klingon", "us", "vulcan"])
        XCTAssertEqual(Layout.storedLayouts([.us, .ukrainian, .german], keeping: ["klingon", "us", "ukrainian"]),
                       ["klingon", "us", "ukrainian", "german"])
        XCTAssertEqual(Layout.storedLayouts([.us, .ukrainian], keeping: ["us", "klingon", "german", "ukrainian"]),
                       ["us", "klingon", "ukrainian"])
        // One layout is no list while none is stored: the current layout alone decides.
        XCTAssertEqual(Layout.storedLayouts([.us], keeping: []), [])
        XCTAssertEqual(Layout.storedLayouts([.us], keeping: ["klingon"]), ["klingon"])
        // A list that named layouts is never emptied: the config file drops a
        // setting with no values, and with it the line that held the list.
        XCTAssertEqual(Layout.storedLayouts([.us], keeping: ["us", "ukrainian"]), ["us"])
        XCTAssertEqual(Layout.storedLayouts([.german], keeping: ["us"]), ["german"])
        XCTAssertEqual(Layout.storedLayouts([.us], keeping: ["klingon", "ukrainian", "us"]), ["klingon", "us"])
        // What is stored reads back as it was written.
        XCTAssertEqual(Layout.us.enabledLayouts(Layout.storedLayouts([.ukrainian, .us], keeping: ["klingon"])), [.ukrainian, .us])
    }

    func testChoosingALayoutSavesItAndTheListItJoins() {
        typealias Layout = Model.Layout
        typealias Choice = Model.Layout.Choice
        // One Latin layout for another stays a single layout, with no layout key.
        XCTAssertEqual(Layout.us.choosing(.german, stored: []), Choice(layout: .german, saved: .german))
        // Another script keeps the layout it came from to return to.
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: []),
                       Choice(layout: .ukrainian, saved: .ukrainian, savedLayouts: ["us", "ukrainian"]))
        XCTAssertEqual(Layout.german.choosing(.ukrainian, stored: []),
                       Choice(layout: .ukrainian, saved: .ukrainian, savedLayouts: ["german", "ukrainian"]))
        // Stepping back writes down the list a bare Ukrainian setting implied.
        XCTAssertEqual(Layout.ukrainian.choosing(.us, stored: []),
                       Choice(layout: .us, saved: .us, savedLayouts: ["ukrainian", "us"]))
        // With layouts to step through, a new one joins them.
        XCTAssertEqual(Layout.us.choosing(.german, stored: ["us", "ukrainian"]),
                       Choice(layout: .german, saved: .german, savedLayouts: ["us", "ukrainian", "german"]))
        // Stepping between them writes the layout alone.
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: ["us", "ukrainian"]), Choice(layout: .ukrainian, saved: .ukrainian))
        XCTAssertEqual(Layout.us.choosing(.us, stored: ["us", "ukrainian"]), Choice(layout: .us))
        // A newer build's layouts survive the edit, where they were.
        XCTAssertEqual(Layout.us.choosing(.german, stored: ["us", "klingon", "ukrainian"]),
                       Choice(layout: .german, saved: .german, savedLayouts: ["us", "klingon", "ukrainian", "german"]))
        // A list with one layout left swaps it, and stays one layout.
        XCTAssertEqual(Layout.us.choosing(.german, stored: ["us"]),
                       Choice(layout: .german, saved: .german, savedLayouts: ["german"]))
    }

    func testTheLayoutKeyChangesOnlyWhatItsKeyboardShows() {
        typealias Layout = Model.Layout
        // No choice shows the default, and so does one that is not enabled.
        XCTAssertEqual(Layout.us.shown(choice: nil, stored: ["us", "ukrainian"]), .us)
        XCTAssertEqual(Layout.us.shown(choice: .ukrainian, stored: ["us", "ukrainian"]), .ukrainian)
        XCTAssertEqual(Layout.us.shown(choice: .german, stored: ["us", "ukrainian"]), .us)
        // Settings took the chosen layout out: back to the default.
        XCTAssertEqual(Layout.us.shown(choice: .ukrainian, stored: ["us"]), .us)
        XCTAssertEqual(Layout.us.shown(choice: .ukrainian, stored: []), .us)
        // A choice outlives a change of the default while it stays enabled.
        XCTAssertEqual(Layout.ukrainian.shown(choice: .us, stored: ["us", "ukrainian"]), .us)
        XCTAssertEqual(Layout.german.shown(choice: .ukrainian, stored: ["us", "ukrainian"]), .ukrainian)
        // Every enabled layout is a choice away, with the default and the list
        // as they are: the key has nothing to write.
        for stored in [[], ["us", "ukrainian"], ["us", "klingon", "ukrainian"], ["german", "us", "klingon", "ukrainian"]] {
            for defaultLayout in [Layout.us, .ukrainian, .german, .french] {
                let layouts = defaultLayout.enabledLayouts(stored)
                var shown = defaultLayout
                for _ in 0..<(layouts.count * 2) {
                    let next = shown.next(in: layouts)
                    shown = defaultLayout.shown(choice: next, stored: stored)
                    XCTAssertEqual(shown, next, "\(defaultLayout) with \(stored)")
                }
                XCTAssertEqual(shown, defaultLayout)
            }
        }
    }

    func testEachTabKeepsItsOwnLayoutWhenStateIsPerTab() {
        XCTAssertNil(Model.PresentationState().layout)
        var store = Model.StateStore<KeyboardState>()
        let (firstTab, secondTab) = (UUID(), UUID())
        let first = store.state(tabID: firstTab, perTab: true) { KeyboardState() }
        first.presentation.layout = .ukrainian
        let second = store.state(tabID: secondTab, perTab: true) { KeyboardState() }
        XCTAssertNil(second.presentation.layout)
        second.presentation.layout = .us
        XCTAssertEqual(store.state(tabID: firstTab, perTab: true) { KeyboardState() }.presentation.layout, .ukrainian)
        XCTAssertEqual(store.state(tabID: secondTab, perTab: true) { KeyboardState() }.presentation.layout, .us)
        // One state for the window otherwise, and one layout with it.
        var windowStore = Model.StateStore<KeyboardState>()
        windowStore.state(tabID: firstTab, perTab: false) { KeyboardState() }.presentation.layout = .ukrainian
        XCTAssertEqual(windowStore.state(tabID: secondTab, perTab: false) { KeyboardState() }.presentation.layout, .ukrainian)
        // A change of scope carries the layout over with the other choices.
        let copy: (KeyboardState, KeyboardState) -> Void = { $1.presentation = $0.presentation }
        let shared = store.activate(tabID: firstTab, perTab: true, make: { KeyboardState() }, copyChoices: copy)
        let merged = store.activate(tabID: firstTab, perTab: false, make: { KeyboardState() }, copyChoices: copy)
        XCTAssertFalse(shared === merged)
        XCTAssertEqual(merged.presentation.layout, .ukrainian)
    }

    func testAnotherLayoutFromTheKeyboardsListIsEnabledAsSettingsWould() {
        typealias Layout = Model.Layout
        typealias Choice = Model.Layout.Choice
        // One Latin layout gives way to another, as it did before there was a list.
        XCTAssertEqual(Layout.us.enabling(.german, stored: []), Choice(layout: .german, saved: .german))
        // Another script joins the one it needs to return to.
        XCTAssertEqual(Layout.us.enabling(.ukrainian, stored: []),
                       Choice(layout: .ukrainian, saved: .ukrainian, savedLayouts: ["us", "ukrainian"]))
        XCTAssertEqual(Layout.us.enabling(.german, stored: ["us", "ukrainian"]),
                       Choice(layout: .german, saved: .german, savedLayouts: ["us", "ukrainian", "german"]))
        // An enabled layout needs nothing: showing it is the layout key's step.
        XCTAssertNil(Layout.us.enabling(.ukrainian, stored: ["us", "ukrainian"]))
        XCTAssertNil(Layout.us.enabling(.us, stored: []))
        XCTAssertNil(Layout.ukrainian.enabling(.us, stored: []))
        // With the default locked the layout joins the list instead.
        XCTAssertEqual(Layout.us.enabling(.german, stored: ["us", "ukrainian"], layoutLocked: true),
                       Choice(layout: .german, savedLayouts: ["us", "ukrainian", "german"]))
        XCTAssertEqual(Layout.us.enabling(.german, stored: [], layoutLocked: true),
                       Choice(layout: .german, savedLayouts: ["us", "german"]))
        // With the list locked it can only become the default, and only when
        // that loses no layout the key steps through.
        XCTAssertEqual(Layout.us.enabling(.german, stored: ["us", "ukrainian"], layoutsLocked: true),
                       Choice(layout: .german, saved: .german))
        XCTAssertNil(Layout.ukrainian.enabling(.german, stored: [], layoutsLocked: true))
        XCTAssertNil(Layout.us.enabling(.german, stored: ["us", "ukrainian"], layoutLocked: true, layoutsLocked: true))
        // Whatever is saved, the layout is enabled afterwards and can be shown.
        for stored in [[], ["us", "ukrainian"], ["klingon"], ["german", "us"]] {
            for defaultLayout in [Layout.us, .ukrainian, .german] {
                for layout in Layout.allCases {
                    for (layoutLocked, layoutsLocked) in [(false, false), (true, false), (false, true), (true, true)] {
                        guard let choice = defaultLayout.enabling(layout, stored: stored, layoutLocked: layoutLocked,
                                                                  layoutsLocked: layoutsLocked) else { continue }
                        XCTAssertFalse(defaultLayout.enabledLayouts(stored).contains(layout))
                        XCTAssertNil(layoutLocked ? choice.saved : nil)
                        XCTAssertNil(layoutsLocked ? choice.savedLayouts : nil)
                        let after = (choice.saved ?? defaultLayout).enabledLayouts(choice.savedLayouts ?? stored)
                        XCTAssertTrue(after.contains(layout), "\(defaultLayout) enabling \(layout) with \(stored)")
                        XCTAssertEqual((choice.saved ?? defaultLayout).shown(choice: layout, stored: choice.savedLayouts ?? stored), layout)
                    }
                }
            }
        }
    }

    func testMakingAnEnabledLayoutTheDefaultLeavesTheListAsItIs() {
        typealias Layout = Model.Layout
        // Whatever the list holds: a newer build's layouts, repeats, a layout twice.
        for stored in [["us", "ukrainian"], ["us", "klingon", "ukrainian"], ["klingon", "ukrainian", "us", "vulcan"],
                       ["us", "ukrainian", "us"], ["german", "us", "klingon", "ukrainian"]] {
            var layout = Layout.us
            let layouts = layout.enabledLayouts(stored)
            for _ in 0..<(layouts.count * 2) {
                let choice = layout.choosing(layout.next(in: layouts), stored: stored)
                XCTAssertNil(choice.savedLayouts, "\(layout) with \(stored)")
                XCTAssertEqual(choice.saved, choice.layout)
                layout = choice.layout
                XCTAssertEqual(layout.enabledLayouts(stored), layouts)
            }
            XCTAssertEqual(layout, .us)
        }
    }

    func testNoEditEmptiesAListThatNamedLayouts() {
        typealias Layout = Model.Layout
        for stored in [["us", "ukrainian"], ["us"], ["ukrainian"], ["us", "klingon", "ukrainian"], ["german", "us"]] {
            for current in [Layout.us, .ukrainian, .german] {
                for layout in Layout.allCases {
                    var lists: [[String]?] = [current.choosing(layout, stored: stored).savedLayouts,
                                 current.removing(layout, stored: stored)?.savedLayouts,
                                 current.adding(layout, stored: stored)]
                    // Down to one layout, by removing each of the rest in turn.
                    var (left, list) = (current, stored)
                    for other in left.enabledLayouts(list) {
                        guard let choice = left.removing(other, stored: list) else { continue }
                        left = choice.saved ?? left
                        list = choice.savedLayouts ?? list
                        lists.append(list)
                    }
                    for list in lists.compactMap({ $0 }) {
                        XCTAssertTrue(list.contains { Layout(rawValue: $0) != nil }, "\(current), \(layout), \(stored)")
                    }
                }
            }
        }
    }

    func testALockedListNeverLosesItsLayoutKey() {
        typealias Layout = Model.Layout
        typealias Choice = Model.Layout.Choice
        // The config file holds no list and Ukrainian is the default: the key
        // steps between it and US English. US English as the default would
        // leave one layout and no key, so Settings does not save it.
        XCTAssertEqual(Layout.ukrainian.enabledLayouts([]), [.ukrainian, .us])
        XCTAssertEqual(Layout.ukrainian.choosing(.us, stored: [], layoutsLocked: true), Choice(layout: .us))
        XCTAssertEqual(Layout.ukrainian.choosing(.ukrainian, stored: [], layoutsLocked: true), Choice(layout: .ukrainian))
        // The same when the locked list leaves out the default layout.
        let others = ["us", "german"]
        XCTAssertEqual(Layout.ukrainian.enabledLayouts(others), [.ukrainian, .us, .german])
        XCTAssertEqual(Layout.ukrainian.choosing(.us, stored: others, layoutsLocked: true), Choice(layout: .us))
        XCTAssertEqual(Layout.ukrainian.choosing(.german, stored: others, layoutsLocked: true), Choice(layout: .german))
        // Between layouts the locked list names, the layout is saved as usual.
        let both = ["us", "ukrainian"]
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: both, layoutsLocked: true),
                       Choice(layout: .ukrainian, saved: .ukrainian))
        XCTAssertEqual(Layout.ukrainian.choosing(.us, stored: both, layoutsLocked: true), Choice(layout: .us, saved: .us))
        // A new default joins in front of a locked list, and there is no way back from it.
        XCTAssertEqual(Layout.us.choosing(.german, stored: both, layoutsLocked: true),
                       Choice(layout: .german, saved: .german))
        XCTAssertEqual(Layout.german.choosing(.us, stored: both, layoutsLocked: true), Choice(layout: .us))
        // One layout and no key to lose: the choice is saved, as it always was.
        XCTAssertEqual(Layout.us.choosing(.german, stored: [], layoutsLocked: true), Choice(layout: .german, saved: .german))
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: [], layoutsLocked: true),
                       Choice(layout: .ukrainian, saved: .ukrainian))
        // Whatever is chosen, every layout the key stepped through is still a step away.
        for stored in [[], others, both, ["klingon"], Layout.allCases.map(\.rawValue)] {
            for saved in Layout.allCases {
                let before = saved.enabledLayouts(stored)
                guard before.count > 1 else { continue }
                for layout in Layout.allCases {
                    let choice = saved.choosing(layout, stored: stored, layoutsLocked: true)
                    XCTAssertNil(choice.savedLayouts)
                    let after = (choice.saved ?? saved).enabledLayouts(stored)
                    XCTAssertTrue(Set(before).isSubset(of: after), "\(saved) to \(layout) with \(stored)")
                }
            }
        }
        // An unlocked list is written instead, so every choice is saved.
        for layout in Layout.allCases where layout != .ukrainian {
            XCTAssertEqual(Layout.ukrainian.choosing(layout, stored: []).saved, layout)
            XCTAssertEqual(Layout.ukrainian.choosing(layout, stored: others).saved, layout)
        }
    }

    func testChoosingALayoutWritesNothingTheConfigFileLocks() {
        typealias Layout = Model.Layout
        typealias Choice = Model.Layout.Choice
        // A locked default is not saved over.
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: ["us", "ukrainian"], layoutLocked: true), Choice(layout: .ukrainian))
        XCTAssertEqual(Layout.us.choosing(.ukrainian, stored: [], layoutLocked: true), Choice(layout: .ukrainian))
        XCTAssertEqual(Layout.us.choosing(.german, stored: ["us", "ukrainian"], layoutLocked: true, layoutsLocked: true),
                       Choice(layout: .german))
        // A locked list still lets the layout change, and US English stays in reach.
        let choice = Layout.us.choosing(.ukrainian, stored: [], layoutsLocked: true)
        XCTAssertEqual(choice, Choice(layout: .ukrainian, saved: .ukrainian))
        XCTAssertEqual(Layout.ukrainian.enabledLayouts([]).last, .us)
    }

    func testLayoutsJoinAndLeaveTheOnesTheLayoutKeyStepsThrough() {
        typealias Layout = Model.Layout
        typealias Choice = Model.Layout.Choice
        XCTAssertEqual(Layout.us.adding(.ukrainian, stored: []), ["us", "ukrainian"])
        XCTAssertEqual(Layout.us.adding(.german, stored: ["us", "klingon", "ukrainian"]), ["us", "klingon", "ukrainian", "german"])
        XCTAssertEqual(Layout.us.adding(.us, stored: []), [])
        XCTAssertEqual(Layout.german.adding(.us, stored: ["us", "ukrainian"]), ["us", "ukrainian"])
        // Back to one layout the list names the one that is left.
        XCTAssertEqual(Layout.us.removing(.ukrainian, stored: ["us", "ukrainian"]), Choice(layout: .us, savedLayouts: ["us"]))
        XCTAssertEqual(Layout.us.removing(.ukrainian, stored: ["us", "klingon", "ukrainian"]),
                       Choice(layout: .us, savedLayouts: ["us", "klingon"]))
        // A list that was never written stays unwritten.
        XCTAssertEqual(Layout.ukrainian.removing(.ukrainian, stored: []), Choice(layout: .us, saved: .us))
        // The layout that takes the current one's place becomes current.
        XCTAssertEqual(Layout.ukrainian.removing(.ukrainian, stored: ["us", "ukrainian"]),
                       Choice(layout: .us, saved: .us, savedLayouts: ["us"]))
        XCTAssertEqual(Layout.us.removing(.us, stored: ["us", "german", "ukrainian"]),
                       Choice(layout: .german, saved: .german, savedLayouts: ["german", "ukrainian"]))
        XCTAssertEqual(Layout.german.removing(.german, stored: ["us", "ukrainian", "german"]),
                       Choice(layout: .ukrainian, saved: .ukrainian, savedLayouts: ["us", "ukrainian"]))
        XCTAssertNil(Layout.us.removing(.german, stored: ["us", "ukrainian"]))
    }

    func testTheLastLatinLayoutStays() {
        typealias Layout = Model.Layout
        let stored = ["us", "ukrainian"]
        XCTAssertFalse(Layout.us.canRemove(.us, stored: stored))
        XCTAssertFalse(Layout.ukrainian.canRemove(.us, stored: stored))
        XCTAssertNil(Layout.ukrainian.removing(.us, stored: stored))
        XCTAssertTrue(Layout.us.canRemove(.ukrainian, stored: stored))
        // The one that came with a bare Ukrainian setting stays too.
        XCTAssertFalse(Layout.ukrainian.canRemove(.us, stored: []))
        XCTAssertTrue(Layout.ukrainian.canRemove(.ukrainian, stored: []))
        // With two Latin layouts either can go, and then the other cannot.
        let three = ["us", "german", "ukrainian"]
        XCTAssertTrue(Layout.us.canRemove(.us, stored: three))
        XCTAssertTrue(Layout.us.canRemove(.german, stored: three))
        XCTAssertFalse(Layout.us.canRemove(.us, stored: Layout.us.removing(.german, stored: three)?.savedLayouts ?? three))
        // A single layout is not a list to take from.
        XCTAssertFalse(Layout.us.canRemove(.us, stored: []))
        XCTAssertFalse(Layout.us.canRemove(.german, stored: []))
        for layout in Layout.allCases {
            for stored in [[], three, Layout.allCases.map(\.rawValue)] {
                for removed in Layout.allCases {
                    guard let choice = layout.removing(removed, stored: stored) else { continue }
                    let left = choice.layout.enabledLayouts(choice.savedLayouts ?? stored)
                    XCTAssertFalse(left.contains(removed))
                    XCTAssertTrue(left.contains(where: \.isLatin))
                }
            }
        }
    }

    func testAddressAndASCIIFieldsTakeLatinLettersOnly() {
        for type in [UIKeyboardType.URL, .emailAddress, .asciiCapable, .numbersAndPunctuation] {
            XCTAssertTrue(type.takesLatinLettersOnly, "\(type.rawValue)")
        }
        for type in [UIKeyboardType.default, .webSearch, .twitter, .namePhonePad, .numberPad, .decimalPad] {
            XCTAssertFalse(type.takesLatinLettersOnly, "\(type.rawValue)")
        }
    }

    func testAFieldWithNoKeyboardTypeIsJudgedByItsContent() {
        // An address or an account name is Latin text even where the field names no keyboard.
        for content in [UITextContentType.URL, .emailAddress, .username] {
            XCTAssertTrue(UIKeyboardType.default.takesLatinLettersOnly(holding: content), content.rawValue)
        }
        // A person's name, or nothing, is not.
        for content in [UITextContentType.name, .nickname, .givenName, .organizationName, .fullStreetAddress, nil] {
            XCTAssertFalse(UIKeyboardType.default.takesLatinLettersOnly(holding: content), content?.rawValue ?? "nil")
        }
        // The browser's address field is a search field too: its keyboard type keeps the user's script.
        XCTAssertFalse(UIKeyboardType.webSearch.takesLatinLettersOnly(holding: .URL))
        XCTAssertFalse(UIKeyboardType.twitter.takesLatinLettersOnly(holding: .username))
        // A Latin keyboard type needs no help from the content.
        for type in [UIKeyboardType.URL, .emailAddress, .asciiCapable, .numbersAndPunctuation] {
            XCTAssertTrue(type.takesLatinLettersOnly(holding: nil), "\(type.rawValue)")
            XCTAssertTrue(type.takesLatinLettersOnly(holding: .name), "\(type.rawValue)")
        }
    }

    func testLatinOnlyFieldsShowALatinLayout() {
        typealias Layout = Model.Layout
        XCTAssertEqual(Layout.us.latinLayout([]), .us)
        // A Latin layout stays as it is, whatever else is enabled.
        XCTAssertEqual(Layout.german.latinLayout(["us", "ukrainian"]), .german)
        // Another script gives way to the first Latin layout beside it.
        XCTAssertEqual(Layout.ukrainian.latinLayout(["ukrainian", "german", "us"]), .german)
        XCTAssertEqual(Layout.ukrainian.latinLayout(["us", "ukrainian"]), .us)
        XCTAssertEqual(Layout.ukrainian.latinLayout([]), .us)
        XCTAssertEqual(Layout.ukrainian.latinLayout(["klingon"]), .us)
        for layout in Layout.allCases {
            for stored in [[], ["ukrainian"], Layout.allCases.reversed().map(\.rawValue)] {
                XCTAssertTrue(layout.latinLayout(stored).isLatin)
            }
        }
    }

    func testSplitRowsKeepEveryKeyOnEveryPage() {
        for page in Model.Page.allCases {
            let rows = Model.rows(page: page)
            let split = Model.splitRows(rows)
            XCTAssertEqual(split.count, rows.count)
            for (row, halves) in zip(rows, split) {
                XCTAssertFalse(halves.left.isEmpty)
                XCTAssertFalse(halves.right.isEmpty)
                XCTAssertEqual(Set((halves.left + halves.right).map(\.title)), Set(row.map(\.title)))
            }
        }
    }

    func testSplitHalvesAreCenteredInEachSideLikeTheSystemKeyboard() throws {
        let rows = Model.splitRows(Model.rows(page: .letters))
        // The simulator's half-open Duo: a 951pt keyboard and the division
        // region (with its 20pt interaction margins) down the middle.
        let fold = 455.5...495.5
        let metrics = try XCTUnwrap(Model.splitMetrics(rows, width: 951, fold: fold))
        XCTAssertEqual(metrics.unit, 56, accuracy: 0.001)
        XCTAssertEqual(metrics.halfWidth, 308, accuracy: 0.001)
        // Equal room from the screen edge and from the crease, on both sides.
        XCTAssertEqual(metrics.leftMinX, 68.75, accuracy: 0.001)
        XCTAssertEqual(951 - (metrics.rightMinX + metrics.halfWidth), 68.75, accuracy: 0.001)
        for (index, row) in rows.enumerated() {
            let frames = Model.splitFrames(row, metrics: metrics, width: 951, y: 0, height: 44, towardFold: index == 1)
            let left = frames.prefix(row.left.count), right = frames.dropFirst(row.left.count)
            XCTAssertLessThanOrEqual(left.last!.maxX, fold.lowerBound - Model.splitFoldClearance + 0.001)
            XCTAssertGreaterThanOrEqual(right.first!.minX, fold.upperBound + Model.splitFoldClearance - 0.001)
            for (key, frame) in zip(row.left + row.right, frames) {
                XCTAssertEqual(frame.width, 56 * key.weight, accuracy: 0.001)
            }
        }
        // Top row against the outer edges, middle row half a key toward the fold.
        let top = Model.splitFrames(rows[0], metrics: metrics, width: 951, y: 0, height: 44)
        let middle = Model.splitFrames(rows[1], metrics: metrics, width: 951, y: 0, height: 44, towardFold: true)
        XCTAssertEqual(top.first!.minX, 68.75, accuracy: 0.001)
        XCTAssertEqual(top.last!.maxX, 882.25, accuracy: 0.001)
        XCTAssertEqual(middle.first!.minX - top.first!.minX, 28, accuracy: 0.001)
        XCTAssertEqual(top.last!.maxX - middle.last!.maxX, 28, accuracy: 0.001)
    }

    func testSplitBottomRowClearsRoundedCornersWhenHalvesReachTheEdges() throws {
        let rows = Model.splitRows(Model.rows(page: .letters))
        let metrics = try XCTUnwrap(Model.splitMetrics(rows, width: 700, fold: 340...360))
        XCTAssertEqual(metrics.leftMinX, 11, accuracy: 0.001)
        let bottom = Model.splitFrames(rows[3], metrics: metrics, width: 700, y: 0, height: 44, outerInset: 20)
        XCTAssertEqual(bottom.first!.minX, 22, accuracy: 0.001)
        XCTAssertEqual(bottom.last!.maxX, 678, accuracy: 0.001)
    }

    func testSplitToolbarColumnsHugEdgesAndClearTheFold() throws {
        let fold = 435.0...455.0
        for count in [1, 2, 4, 8, 10, 21] {
            let columns = try XCTUnwrap(Model.splitColumns(count: count, width: 880, fold: fold))
            let frames = (0..<count).map { columns.x(column: $0) }.map { $0...($0 + columns.unit) }
            for frame in frames {
                XCTAssertTrue(frame.upperBound <= fold.lowerBound - Model.splitFoldClearance + 0.001
                    || frame.lowerBound >= fold.upperBound + Model.splitFoldClearance - 0.001)
            }
            for (left, right) in zip(frames, frames.dropFirst()) {
                XCTAssertLessThanOrEqual(left.upperBound, right.lowerBound + 0.001)
            }
            XCTAssertEqual(frames.first!.lowerBound, 0, accuracy: 0.001)
            if count > 1 { XCTAssertEqual(frames.last!.upperBound, 880, accuracy: 0.001) }
        }
        // Grids split evenly around a centered fold.
        XCTAssertEqual(Model.splitColumns(count: 8, width: 880, fold: fold)?.leftCount, 4)
        XCTAssertEqual(Model.splitColumns(count: 4, width: 880, fold: fold)?.leftCount, 2)
        XCTAssertNil(Model.splitColumns(count: 4, width: 880, fold: 0...10))
        XCTAssertEqual(Model.splitFoldBlock(fold), 20 + Model.splitFoldClearance * 2, accuracy: 0.001)
    }

    func testDrawerKeysThatWouldReachTheFoldContinueInTheRightBlock() throws {
        let columns = try XCTUnwrap(Model.splitColumns(count: 10, width: 880, fold: 435...455))
        let unit = columns.unit
        XCTAssertEqual(columns.leftCount, 5)
        // A wide key never straddles the fold, and the rest follow it.
        let origins = columns.positions(widths: [unit, unit, unit, unit, 2 * unit, unit])
        XCTAssertEqual(origins[3], 3 * unit, accuracy: 0.001)
        XCTAssertEqual(origins[4], columns.rightStart, accuracy: 0.001)
        XCTAssertEqual(origins[5], columns.rightStart + 2 * unit, accuracy: 0.001)
        // Snapped keys sit under the main row's columns on both sides.
        let snapped = columns.positions(widths: Array(repeating: unit, count: 12))
        for column in 0..<10 { XCTAssertEqual(snapped[column], columns.x(column: column), accuracy: 0.001) }
        XCTAssertEqual(snapped[11], columns.rightStart + 6 * unit, accuracy: 0.001)
    }

    func testSplitNeedsRoomOnBothSidesOfTheFold() {
        let rows = Model.splitRows(Model.rows(page: .letters))
        XCTAssertNil(Model.splitMetrics(rows, width: 360, fold: 170...190))
        XCTAssertNil(Model.splitMetrics(rows, width: 900, fold: 100...120))
        XCTAssertNotNil(Model.splitMetrics(rows, width: 900, fold: 300...320))
    }

    func testIPadSplitHalvesSitAtTheScreenEdges() throws {
        let rows = Model.splitRows(Model.rows(page: .letters))
        for width in [834.0, 1194.0] {
            let metrics = try XCTUnwrap(Model.splitMetrics(rows, width: width, fold: (width / 2)...(width / 2), hugsEdges: true))
            XCTAssertEqual(metrics.unit, 56, accuracy: 0.001)
            let top = Model.splitFrames(rows[0], metrics: metrics, width: width, y: 0, height: 60)
            XCTAssertEqual(top.first!.minX, Model.splitEdgeInset, accuracy: 0.001)
            XCTAssertEqual(top.last!.maxX, width - Model.splitEdgeInset, accuracy: 0.001)
            // The middle row still staggers half a key toward the center.
            let middle = Model.splitFrames(rows[1], metrics: metrics, width: width, y: 0, height: 60, towardFold: true)
            XCTAssertEqual(middle.first!.minX - top.first!.minX, 28, accuracy: 0.001)
            XCTAssertEqual(top.last!.maxX - middle.last!.maxX, 28, accuracy: 0.001)
        }
    }

    func testDockedRowsOnTheWideDuoDisplayMatchTheSystemKeyboardWidth() {
        // Apple's keys span about 790pt of the 951pt landscape inner display.
        XCTAssertEqual(Model.dockedMargin(width: 951), 80.5, accuracy: 0.001)
        // Portrait and the front display are already narrower.
        XCTAssertEqual(Model.dockedMargin(width: 669), 0)
        XCTAssertEqual(Model.dockedMargin(width: 644), 0)
    }

    func testNarrowFrontDisplayRowsMatchTheSystemKeyboard() {
        // Measured on iOS 27.3: Q starts 16pt in on the 466pt display, letters 43.5pt apart.
        let margin = Model.FrontWidth.narrow.margin
        let row = Model.frames(keys: Model.rows(page: .letters)[0], width: 466 - margin * 2, y: 0, height: 54, inset: 2)
        XCTAssertEqual(row[1].minX - row[0].minX, 43.5, accuracy: 0.001)
        XCTAssertEqual(row[0].minX + margin, 15.5, accuracy: 0.001)
        XCTAssertEqual(row[9].maxX + margin, 450.5, accuracy: 0.001)
        XCTAssertEqual(Model.FrontWidth.full.margin, 0)
    }

    func testNarrowRowsKeepShiftAndDeleteReachableFromTheDisplayEdge() throws {
        let margin = Model.FrontWidth.narrow.margin
        let keys = Model.rows(page: .letters)
        let frames = keys.enumerated().map { index, row in
            Model.frames(keys: row, width: 466 - margin * 2, y: Double(index) * 54, height: 54, inset: 2)
                .map { $0.offsetBy(dx: margin, dy: 0) }
        }
        let geometry = Model.typingGeometry(
            keys: keys, frames: Model.extendingOuterActions(keys: keys, frames: frames, by: margin),
            minX: 0, width: 466, overhang: 0, touchCorrection: true)
        func key(x: Double, row: Double) throws -> Model.Key {
            geometry.targets[try XCTUnwrap(geometry.hit(at: CGPoint(x: x, y: row * 54 + 27)))].key
        }
        XCTAssertEqual(try key(x: 3, row: 2), keys[2].first)
        XCTAssertEqual(try key(x: 463, row: 2), keys[2].last)
        XCTAssertEqual(try key(x: 3, row: 0).title, "q")
        XCTAssertEqual(try key(x: 463, row: 0).title, "p")
        XCTAssertEqual(Model.extendingOuterActions(keys: keys, frames: frames, by: 0), frames)
    }

    func testPreviewIsWiderThanItsKeyOnEveryDisplay() {
        // Portrait phone keys keep the original preview.
        XCTAssertEqual(Model.previewSize(key: CGSize(width: 39.8, height: 54)), Model.phonePreviewSize)
        XCTAssertEqual(Model.previewSize(key: CGSize(width: 32, height: 36)), Model.phonePreviewSize)
        // Duo's inner display, landscape and in the laptop pose.
        XCTAssertEqual(Model.previewSize(key: CGSize(width: 79, height: 54)), CGSize(width: 91, height: 64))
        XCTAssertEqual(Model.previewSize(key: CGSize(width: 79, height: 80)), CGSize(width: 91, height: 90))
        // Landscape phone rows are short, so only the width grows.
        XCTAssertEqual(Model.previewSize(key: CGSize(width: 87, height: 40)), CGSize(width: 99, height: 55))
    }

    func testQWERTYOrderAndSpaceWidth() {
        let rows = Model.rows(page: .letters)
        XCTAssertEqual(rows[0].map(\.title).joined(), "qwertyuiop")
        XCTAssertEqual(rows[1].map(\.title).joined(), "asdfghjkl")
        XCTAssertEqual(rows[2].dropFirst().dropLast().map(\.title).joined(), "zxcvbnm")
        XCTAssertGreaterThan(rows[3][2].weight, 5)
        XCTAssertEqual(rows[3][1].action, .switchKeyboard)
    }

    func testAllCodingPunctuationIsReachable() {
        let characters = Set(Model.Page.allCases.flatMap { Model.rows(page: $0).flatMap { $0 }.compactMap { key -> String? in
            if case .text(let text) = key.action { return text }; return nil
        } }.joined())
        for value in "0123456789`~!@#$%^&*()-_=+[]{}\\|;:'\",.<>/?" {
            XCTAssertTrue(characters.contains(value), "Missing \(value)")
        }
    }

    func testPresetsExposeExactKeysAndNeverEmbedCommands() {
        XCTAssertEqual(Model.Preset.shell.shortcuts.first?.key, "c")
        XCTAssertEqual(Model.Preset.shell.shortcuts.first?.modifiers, 1)
        XCTAssertEqual(Model.Preset.vim.shortcuts.first?.key, "\u{1b}")
        let backtab = Model.Preset.agent.shortcuts.first { $0.title == "Backtab" }
        XCTAssertEqual(backtab?.key, "\t")
        XCTAssertEqual(backtab?.modifiers, 8)
        for preset in Model.Preset.allCases {
            XCTAssertTrue(preset.shortcuts.allSatisfy { $0.key.count == 1 })
        }
    }

    func testSuggestionsRejectCodeTokensAndUntrackedSuffixes() {
        for value in ["/usr/bni", "--verbose", "my_var", "$PATH", "git.staus", "echo x", ""] {
            XCTAssertNil(Model.SuggestionContext(document: value, eligibleCount: value.utf16.count, generation: 0, documentGeneration: 0), value)
        }
        XCTAssertNil(Model.SuggestionContext(document: "hello", eligibleCount: 2, generation: 0, documentGeneration: 0))
        XCTAssertNotNil(Model.SuggestionContext(document: "please explai", eligibleCount: 6, generation: 0, documentGeneration: 0))
    }

    func testSuggestionSnapshotChangesEvenWhenAppendKeepsGeneration() {
        var document = TerminalCorrectionContext()
        document.apply(.text("hel", eligible: true))
        let old = context(document)
        document.apply(.text("p", eligible: true))
        XCTAssertNotEqual(old, context(document))
    }

    func testSuggestionReplacementIsLiteralAndCannotCrossInvalidation() {
        var document = TerminalCorrectionContext()
        document.apply(.text("explain teh", eligible: true))
        let snapshot = context(document)!
        let replacement = document.replacement(in: snapshot.range, with: "the ", generation: snapshot.generation)!
        XCTAssertEqual(Array(replacement.payload), [127, 127, 127] + Array("the ".utf8))
        document.apply(.invalidate)
        XCTAssertNil(context(document))
        XCTAssertFalse(document.apply(.correction(replacement)))
    }

    func testSuggestionWithTrailingSpaceStartsANewWord() {
        var document = TerminalCorrectionContext()
        document.apply(.text("explain teh", eligible: true))
        let snapshot = context(document)!
        let replacement = document.replacement(in: snapshot.range, with: "the ", generation: snapshot.generation)!
        XCTAssertTrue(document.apply(.correction(replacement)))
        XCTAssertEqual(document.document, "explain the ")
        XCTAssertNil(context(document))
        document.apply(.text("next", eligible: true))
        XCTAssertEqual(document.document, "explain the next")
        XCTAssertEqual(context(document)?.word, "next")
    }

    func testJoystickArrowUsesDeadZoneAndDominantAxis() {
        XCTAssertNil(Model.joystickArrow(dx: 10, dy: 10))
        XCTAssertEqual(Model.joystickArrow(dx: 30, dy: 10), "\u{1b}[C")
        XCTAssertEqual(Model.joystickArrow(dx: -30, dy: 10), "\u{1b}[D")
        XCTAssertEqual(Model.joystickArrow(dx: 5, dy: 25), "\u{1b}[B")
        XCTAssertEqual(Model.joystickArrow(dx: 5, dy: -25), "\u{1b}[A")
    }

    func testCursorDragSendsEveryStepInOneMove() {
        var drag = Model.CursorDrag(at: .zero, time: 0, speedScale: 1)
        let step = drag.move(to: CGPoint(x: 36, y: 0), at: 1)
        XCTAssertEqual(step?.arrow, "\u{1b}[C")
        XCTAssertEqual(step?.count, 3)
    }

    func testCursorDragCarriesPartialStepsAndDropsThemOnReversal() {
        var drag = Model.CursorDrag(at: .zero, time: 0, speedScale: 1)
        XCTAssertNil(drag.move(to: CGPoint(x: 8, y: 0), at: 1))
        XCTAssertEqual(drag.move(to: CGPoint(x: 20, y: 0), at: 2)?.count, 1)
        let back = drag.move(to: CGPoint(x: 8, y: 0), at: 3)
        XCTAssertEqual(back?.arrow, "\u{1b}[D")
        XCTAssertEqual(back?.count, 1)
    }

    func testCursorDragDiscardsCrossAxisDrift() {
        var drag = Model.CursorDrag(at: .zero, time: 0, speedScale: 1)
        XCTAssertEqual(drag.move(to: CGPoint(x: 12, y: 10), at: 1)?.arrow, "\u{1b}[C")
        XCTAssertNil(drag.move(to: CGPoint(x: 12, y: 20), at: 2))
        XCTAssertEqual(drag.move(to: CGPoint(x: 12, y: 38), at: 3)?.arrow, "\u{1b}[B")
    }

    func testCursorDragAcceleratesFastSwipes() {
        func arrows(frames: Int, scale: Double) -> Int {
            var drag = Model.CursorDrag(at: .zero, time: 0, speedScale: scale)
            var total = 0
            for frame in 1...frames {
                let x = 300 * Double(frame) / Double(frames)
                total += drag.move(to: CGPoint(x: x, y: 0), at: Double(frame) / 120)?.count ?? 0
            }
            return total
        }
        // 300 pt over 2.5 s stays 1:1; over 0.1 s it travels several times as far.
        XCTAssertEqual(arrows(frames: 300, scale: 1), 25)
        XCTAssertGreaterThan(arrows(frames: 12, scale: 1), 75)
        XCTAssertEqual(arrows(frames: 300, scale: 2), 50)
    }

    func testCursorSpeedIsClamped() {
        XCTAssertEqual(Model.cursorSpeed(0.1), 0.5)
        XCTAssertEqual(Model.cursorSpeed(1.5), 1.5)
        XCTAssertEqual(Model.cursorSpeed(9), 3)
        XCTAssertEqual(Model.cursorSpeed(.nan), 1)
    }

    func testSuggestionReplacementDoesNotEraseComplexGraphemes() {
        var document = TerminalCorrectionContext()
        document.apply(.text("🙂 teh", eligible: true))
        let snapshot = context(document)!
        XCTAssertEqual(snapshot.range, NSRange(location: 3, length: 3))
        XCTAssertNotNil(document.replacement(in: snapshot.range, with: "the", generation: snapshot.generation))
    }

    func testEveryLayoutKeepsTypingRowsConsistent() {
        for layout in Model.Layout.allCases {
            let rows = Model.rows(page: .letters, layout: layout)
            let columns = Model.columns(rows)
            let letters = rows.prefix(3).flatMap { $0 }.filter(\.isText)
            let titles = letters.map(\.title)
            XCTAssertEqual(Set(titles).count, titles.count, "\(layout) repeats a key")
            XCTAssertTrue(letters.allSatisfy { $0.weight == 1 && $0.title.count == 1 }, "\(layout)")
            for row in rows.prefix(3) {
                XCTAssertLessThanOrEqual(row.reduce(0) { $0 + $1.weight }, columns + 0.001, "\(layout)")
            }
            XCTAssertEqual(rows[2].first?.action, .modifier(.shift), "\(layout)")
            XCTAssertEqual(rows[2].last?.action, .key("\u{7f}"), "\(layout)")
            if layout.isLatin {
                // Shell commands need every ASCII letter.
                for letter in "abcdefghijklmnopqrstuvwxyz" {
                    XCTAssertTrue(titles.contains(String(letter)), "\(layout) is missing \(letter)")
                }
            } else {
                // Another script has none of them, so every letter must reach
                // a QWERTY key of its own in a chord, in either case.
                var keys = Set<String>()
                for title in titles {
                    let key = PositionalKeyMap.latinKey(for: title)
                    XCTAssertNotNil(key, "\(layout) cannot chord \(title)")
                    XCTAssertEqual(PositionalKeyMap.latinKey(for: layout.shifted(title))?.lowercased(), key, "\(layout) \(title)")
                    XCTAssertTrue(keys.insert(key ?? title).inserted, "\(layout) \(title) shares a key")
                }
            }
            let widths = rowFrames(rows, width: 390, top: 0).prefix(3).enumerated().flatMap { index, frames in
                zip(rows[index], frames).filter { $0.0.isText }.map(\.1.width)
            }
            XCTAssertLessThan((widths.max() ?? 0) - (widths.min() ?? 0), 0.5, "\(layout) letter widths differ")
            let split = Model.splitRows(rows).prefix(3).flatMap { $0.left + $0.right }.filter(\.isText).map(\.title)
            XCTAssertEqual(Set(split), Set(titles), "\(layout) split drops a key")
        }
    }

    func testOnlyUkrainianLeavesLatin() {
        XCTAssertEqual(Model.Layout.allCases.filter { !$0.isLatin }, [.ukrainian])
        XCTAssertNil(Model.Layout.turkish.accessibilityLanguage)
        XCTAssertEqual(Model.Layout.ukrainian.accessibilityLanguage, "uk")
        // Suggestions and writing assistance are English models.
        XCTAssertFalse(Model.Layout.ukrainian.usesEnglishTextModels)
    }

    func testPredictionReadsTheLayoutsOwnDictionaryAndEnglishOnLatinLayouts() {
        // UIKit's list from a Mac, shortened; it has no Croatian, Estonian or Latvian.
        let available = ["en_US", "lt_LT", "nb_NO", "sl_SI", "hu_HU", "da_DK", "en_CA", "es_MX", "fi_FI", "es_ES",
                         "it_IT", "nl_NL", "nn", "ro_RO", "uk_UA", "ru_RU", "en_GB", "fr_FR", "de_DE", "pt_BR",
                         "pl_PL", "sv_SE", "tr_TR", "pt_PT"]
        let own: [Model.Layout: String] = [
            .danish: "da_DK", .dutch: "nl_NL", .finnish: "fi_FI", .french: "fr_FR", .german: "de_DE",
            .hungarian: "hu_HU", .italian: "it_IT", .lithuanian: "lt_LT", .norwegian: "nb_NO", .polish: "pl_PL",
            .brazilianPortuguese: "pt_BR", .portuguese: "pt_PT", .romanian: "ro_RO", .slovenian: "sl_SI",
            .spanish: "es_MX", .swedish: "sv_SE", .turkish: "tr_TR", .ukrainian: "uk_UA"
        ]
        // What the list lacks is asked for by name: UIKit completes Croatian without listing it.
        let unlisted: [Model.Layout: String] = [.croatian: "hr", .estonian: "et", .latvian: "lv"]
        for layout in Model.Layout.allCases {
            // Commands and English words are typed on every Latin layout; Ukrainian has no key for them.
            let expected = [own[layout] ?? unlisted[layout]].compactMap { $0 } + (layout.isLatin ? ["en_US"] : [])
            XCTAssertEqual(layout.predictionLanguageCandidates(available: available).compactMap(\.first), expected, "\(layout)")
        }
        // Regional preferences determine probe order, including the English supplement.
        let regions = ["de_DE", "en_GB", "en_US"]
        XCTAssertEqual(Model.Layout.us.predictionLanguageCandidates(available: regions), [["en_GB", "en_US"]])
        XCTAssertEqual(Model.Layout.german.predictionLanguageCandidates(available: regions), [["de_DE"], ["en_GB", "en_US"]])
        XCTAssertEqual(Model.Layout.portuguese.predictionLanguageCandidates(available: ["pt_BR"]), [["pt_BR"]])
        XCTAssertEqual(Model.Layout.brazilianPortuguese.predictionLanguageCandidates(available: ["pt_PT", "pt-br"]),
                       [["pt-br", "pt_PT"]])
        XCTAssertEqual(Model.Layout.ukrainian.predictionLanguageCandidates(available: ["ru_RU", "uk", "en_US"]), [["uk"]])
        // Bokmål never reads Nynorsk; Norwegian with no written form named is Bokmål.
        XCTAssertEqual(Model.Layout.norwegian.predictionLanguageCandidates(available: ["nn"]), [["nb"]])
        XCTAssertEqual(Model.Layout.norwegian.predictionLanguageCandidates(available: ["nn", "no_NO"]), [["no_NO"]])
        XCTAssertEqual(Model.Layout.norwegian.predictionLanguageCandidates(available: ["no", "nb_NO"]), [["nb_NO", "no"]])
        XCTAssertEqual(Model.Layout.ukrainian.predictionLanguageCandidates(available: ["en_US", "ru_RU"]), [["uk"]])
        XCTAssertEqual(Model.Layout.brazilianPortuguese.predictionLanguageCandidates(available: []), [["pt_BR"]])
    }

    func testPredictionAsksADictionaryWhatItCanDo() {
        func dictionary(_ layout: Model.Layout, words: [String], spells: Bool) -> Model.PredictionDictionary? {
            layout.predictionDictionary(language: "xx", completions: { prefix in words.filter { $0.hasPrefix(prefix) } },
                                        isMisspelled: { spells && !words.contains($0) })
        }
        // Listed with nothing in it, as Lithuanian and Slovenian are on a Mac: no dictionary.
        XCTAssertNil(dictionary(.lithuanian, words: [], spells: false))
        // Words, but a checker that passes any string, as Polish and Finnish are there: no finished words.
        XCTAssertEqual(dictionary(.polish, words: ["się", "sam"], spells: false), .init(language: "xx", spells: false))
        XCTAssertEqual(dictionary(.german, words: ["der", "das"], spells: true), .init(language: "xx", spells: true))
        XCTAssertEqual(dictionary(.ukrainian, words: ["фото"], spells: true), .init(language: "xx", spells: true))
        // Words the layout cannot type are none, and neither is a word as long as what was asked.
        XCTAssertNil(dictionary(.ukrainian, words: ["and", "so"], spells: true))
        XCTAssertNil(dictionary(.us, words: ["a", "s", "d"], spells: true))
    }

    @MainActor
    func testPredictionFallsBackToWorkingRegionsInPreferenceOrder() async {
        let cache = PredictionDictionaryCache()
        var probes: [String] = []
        let found = await cache.load(.portuguese, available: ["pt_BR", "pt_PT", "en_GB", "en_US", "en_CA"]) { language in
            probes.append(language)
            guard ["pt_BR", "en_US"].contains(language) else { return nil }
            return .init(language: language, spells: true)
        }
        XCTAssertEqual(probes, ["pt_PT", "pt_BR", "en_GB", "en_US"])
        XCTAssertEqual(found?.map(\.language), ["pt_BR", "en_US"])
    }

    @MainActor
    func testPredictionSharesDiscoveryAndPublishesOnlyFinishedResults() async {
        let cache = PredictionDictionaryCache()
        var probes: [String] = []
        let requests = (0..<2).map { _ in
            Task { @MainActor in
                await cache.load(.german, available: ["de_DE", "en_US"]) { language in
                    XCTAssertNil(cache.cached(.german))
                    probes.append(language)
                    return .init(language: language, spells: true)
                }
            }
        }
        for request in requests {
            let result = await request.value
            XCTAssertEqual(result?.map(\.language), ["de_DE", "en_US"])
            XCTAssertEqual(cache.cached(.german), result)
        }
        XCTAssertEqual(probes, ["de_DE", "en_US"])
    }

    @MainActor
    func testPredictionRetriesMissingDictionaryWithoutLeavingApp() async {
        let cache = PredictionDictionaryCache()
        let available = ["de_DE", "en_US"]
        XCTAssertNil(cache.cached(.german))
        let missing = await cache.load(.german, available: available) { language in
            XCTAssertEqual(language, "de_DE")
            return nil
        }
        XCTAssertEqual(missing, [])
        XCTAssertEqual(cache.cached(.german), [])
        _ = await cache.load(.german, available: available) { _ in
            XCTFail("Typing must respect the retry interval")
            return nil
        }
        XCTAssertNil(cache.cached(.german, now: .now + .seconds(31)))
        let recovered = expectation(description: "Settings observes dictionary recovery")
        withObservationTracking {
            XCTAssertTrue(cache.isMissing(.german))
        } onChange: {
            recovered.fulfill()
        }
        let found = await cache.load(.german, available: available, retryMissing: true) {
            .init(language: $0, spells: true)
        }
        await fulfillment(of: [recovered], timeout: 1)
        XCTAssertFalse(cache.isMissing(.german))
        XCTAssertEqual(found?.map(\.language), available)
        XCTAssertEqual(cache.cached(.german, now: .now + .seconds(31)), found)
        cache.reset()
        XCTAssertNil(cache.cached(.german))
    }

    @MainActor
    func testPredictionResetInterruptsDiscoveryWithoutReportingAMiss() async {
        let cache = PredictionDictionaryCache()
        let result = await cache.load(.german, available: ["de_DE", "en_US"]) { language in
            XCTAssertEqual(language, "de_DE")
            cache.reset()
            return nil
        }
        XCTAssertNil(result)
        XCTAssertNil(cache.cached(.german))
        XCTAssertFalse(cache.isMissing(.german))

        let resumed = await cache.load(.german, available: ["de_DE"]) {
            .init(language: $0, spells: true)
        }
        XCTAssertEqual(resumed?.map(\.language), ["de_DE"])
    }

    /// The dictionaries of this machine: which ones there are differs by device.
    func testSystemDictionariesSupplyPredictionsForTheirLayouts() async throws {
        let checker = UITextChecker()
        func completions(_ prefix: String, _ language: String) -> [String] {
            checker.completions(forPartialWordRange: NSRange(location: 0, length: prefix.utf16.count),
                                in: prefix, language: language) ?? []
        }
        var found = 0
        for layout in Model.Layout.allCases {
            let keys = Model.rows(page: .letters, layout: layout).flatMap { $0 }.compactMap(\.letter)
            let loaded = await layout.loadPredictionDictionaries()
            let dictionaries = try XCTUnwrap(loaded)
            for dictionary in dictionaries {
                found += 1
                // Whatever the words are, their next letters land on keys of this layout.
                XCTAssertTrue(keys.contains { prefix in
                    let prior = Model.LetterPrior(prefix: prefix, completions: completions(prefix, dictionary.language),
                                                  layout: layout)
                    return keys.contains { prior.weight(for: $0) > prior.weight(for: " ") }
                }, "\(layout) \(dictionary.language)")
            }
            // Only a Latin layout reads a second dictionary, and that one is English.
            XCTAssertLessThanOrEqual(dictionaries.count, layout.isLatin ? 2 : 1, "\(layout)")
        }
        if found == 0 { throw XCTSkip("No spelling dictionary is available") }
        guard let ukrainian = Model.Layout.ukrainian.cachedPredictionDictionaries?.first?.language,
              case let words = completions("укра", ukrainian), words.first?.lowercased().hasPrefix("украї") == true else { return }
        // "україна": the next letter is held on "і".
        let prior = Model.LetterPrior(prefix: "укра", completions: words, layout: .ukrainian)
        XCTAssertGreaterThan(prior.weight(for: "і"), prior.weight(for: "я"))
    }

    func testUkrainianIsApplesCompactKeyboard() {
        let rows = Model.rows(page: .letters, layout: .ukrainian)
        XCTAssertEqual(rows[0].map(\.title).joined(), "йцукенгшщзх")
        XCTAssertEqual(rows[1].map(\.title).joined(), "фівапролджє")
        XCTAssertEqual(rows[2].filter(\.isText).map(\.title).joined(), "ячсмитьбю")
        XCTAssertEqual(Model.columns(rows), 11)
        XCTAssertEqual(rows[2].first?.weight, 1)
        XCTAssertEqual(rows[2].last?.weight, 1)
        // The numbers and symbols pages are the shared ones, with the way back
        // to the letters named in Cyrillic, as on Apple's keyboard.
        for page in [Model.Page.numbers, .symbols] {
            let shared = Model.rows(page: page), ukrainian = Model.rows(page: page, layout: .ukrainian)
            XCTAssertEqual(Array(ukrainian.prefix(3)), Array(shared.prefix(3)))
            XCTAssertEqual(ukrainian[3].map(\.action), shared[3].map(\.action))
            XCTAssertEqual(shared[3][0].title, "ABC")
            XCTAssertEqual(ukrainian[3][0].title, "АБВ")
            XCTAssertEqual(Array(ukrainian[3].dropFirst()), Array(shared[3].dropFirst()))
        }
        XCTAssertEqual(Model.rows(page: .letters, layout: .ukrainian)[3], Model.rows(page: .letters)[3])
        XCTAssertEqual(Model.rows(page: .numbers, layout: .german)[3][0].title, "ABC")
        // Eleven keys of one width on the narrowest phone and on the detached card.
        for width in [375.0, 316] {
            let frames = rowFrames(rows, width: width, top: 0)
            let widths = zip(rows, frames).prefix(3).flatMap { zip($0, $1).filter { $0.0.isText }.map(\.1.width) }
            XCTAssertEqual(widths.count, 31)
            let unit = CGFloat(width / 11)
            XCTAssertEqual(widths.min() ?? 0, unit, accuracy: 0.5)
            XCTAssertEqual(widths.max() ?? 0, unit, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(frames[0][0].minX, 0)
            XCTAssertLessThanOrEqual(frames[0][10].maxX, CGFloat(width))
        }
    }

    func testUkrainianLongPressHoldsWhatItsRowsLeaveOff() {
        let layout = Model.Layout.ukrainian
        XCTAssertEqual(layout.variants(for: "г", shifted: false), ["ґ", "г"])
        XCTAssertEqual(layout.variants(for: "г", shifted: true), ["Ґ", "Г"])
        XCTAssertEqual(layout.variants(for: "і", shifted: false), ["і", "ї"])
        XCTAssertEqual(layout.variants(for: "і", shifted: true), ["І", "Ї"])
        // The apostrophe is the letter U+02BC beside є, with ASCII after it.
        XCTAssertEqual(layout.variants(for: "є", shifted: false), ["'", "\u{2BC}", "є"])
        XCTAssertEqual(layout.variants(for: "є", shifted: true), ["'", "\u{2BC}", "Є"])
        XCTAssertNil(layout.variants(for: "е", shifted: false))
        XCTAssertNil(layout.variants(for: "ь", shifted: false))
        XCTAssertNil(Model.Layout.us.variants(for: "г", shifted: false))
        // Punctuation keeps the shared lists.
        XCTAssertEqual(layout.variants(for: "$", shifted: false), ["$", "€", "£", "¥", "₩", "₽"])
        // VoiceOver tells the two apostrophes apart; the other variants read as themselves.
        let names = ["'", "\u{2BC}"].map(layout.variantAccessibilityName)
        XCTAssertFalse(names.contains(nil))
        XCTAssertNotEqual(names[0], names[1])
        XCTAssertNil(layout.variantAccessibilityName("ґ"))
        XCTAssertNil(Model.Layout.us.variantAccessibilityName("'"))
    }

    func testHomeKeysFollowTheirPosition() {
        func isHome(_ text: String) -> Bool { Model.Key(title: text, action: .text(text)).isHomeKey }
        XCTAssertEqual("abcdefghijklmnopqrstuvwxyz ".filter { isHome(String($0)) }, "fj")
        XCTAssertEqual("йцукенгшщзхфівапролджєячсмитьбю".filter { isHome(String($0)) }, "ао")
        XCTAssertFalse(Model.Key(title: "Shift", action: .modifier(.shift)).isHomeKey)
    }

    func testNationalLetterRows() {
        func row(_ layout: Model.Layout, _ index: Int) -> String {
            Model.rows(page: .letters, layout: layout)[index].filter(\.isText).map(\.title).joined()
        }
        XCTAssertEqual(row(.german, 0), "qwertzuiopü")
        XCTAssertEqual(row(.german, 1), "asdfghjklöä")
        XCTAssertEqual(row(.german, 2), "yxcvbnm")
        XCTAssertEqual(row(.french, 0), "azertyuiop")
        XCTAssertEqual(row(.french, 1), "qsdfghjklm")
        // Apple's Portuguese keyboards are plain QWERTY; ç is on long-press.
        XCTAssertEqual(row(.portuguese, 1), "asdfghjkl")
        XCTAssertEqual(row(.brazilianPortuguese, 1), "asdfghjkl")
        for layout in [Model.Layout.englishQWERTZ, .croatian, .hungarian, .slovenian] {
            XCTAssertEqual(row(layout, 0), "qwertzuiop", "\(layout)")
            XCTAssertEqual(row(layout, 2), "yxcvbnm", "\(layout)")
        }
        XCTAssertEqual(row(.turkish, 0), "qwertyuıopğü")
        XCTAssertEqual(row(.turkish, 2), "zxcvbnmöç")
        // Shift and Delete fill out the shorter third row.
        XCTAssertEqual(Model.rows(page: .letters, layout: .german)[2].first?.weight, 2)
        XCTAssertEqual(Model.rows(page: .letters)[2].first?.weight, 1.5)
    }

    func testRowInsetCentersShorterRows() {
        XCTAssertEqual(Model.rowInset(weight: 9, columns: 10, width: 390), 390 / 20 + 2, accuracy: 0.001)
        XCTAssertEqual(Model.rowInset(weight: 10, columns: 10, width: 390), 2, accuracy: 0.001)
        XCTAssertEqual(Model.rowInset(weight: 11, columns: 11, width: 390), 2, accuracy: 0.001)
    }

    func testLayoutShiftKeepsOneCharacter() {
        XCTAssertEqual(Model.Layout.us.shifted("i"), "I")
        XCTAssertEqual(Model.Layout.us.shifted("é"), "É")
        XCTAssertEqual(Model.Layout.german.shifted("ß"), "ẞ")
        XCTAssertEqual(Model.Layout.german.shifted("ü"), "Ü")
        XCTAssertEqual(Model.Layout.turkish.shifted("i"), "İ")
        XCTAssertEqual(Model.Layout.turkish.shifted("ı"), "I")
        XCTAssertEqual(Model.Layout.us.shifted("'"), "'")
        XCTAssertEqual(Model.Layout.ukrainian.shifted("ґ"), "Ґ")
        XCTAssertEqual(Model.Layout.ukrainian.shifted("ї"), "Ї")
        XCTAssertEqual(Model.Layout.ukrainian.shifted("і"), "І")
        XCTAssertEqual(Model.Layout.ukrainian.shifted("\u{2BC}"), "\u{2BC}")
    }

    func testSpaceTagsEveryLayoutButUSEnglish() {
        XCTAssertNil(Model.Layout.us.spaceBadge)
        XCTAssertEqual(Model.Layout.englishQWERTZ.spaceBadge, "EN")
        XCTAssertEqual(Model.Layout.german.spaceBadge, "DE")
        XCTAssertEqual(Model.Layout.french.spaceBadge, "FR")
        XCTAssertEqual(Model.Layout.brazilianPortuguese.spaceBadge, "PT")
        XCTAssertEqual(Model.Layout.norwegian.spaceBadge, "NB")
        // Apple's tag, in Cyrillic.
        XCTAssertEqual(Model.Layout.ukrainian.spaceBadge, "УК")
        for layout in Model.Layout.allCases where layout != .us {
            XCTAssertEqual(layout.spaceBadge?.count, 2, "\(layout)")
        }
    }

    func testShiftChordTextFollowsLayoutForLettersOnly() {
        XCTAssertEqual(Model.Layout.turkish.shiftedLetter("i"), "İ")
        XCTAssertEqual(Model.Layout.german.shiftedLetter("ß"), "ẞ")
        XCTAssertEqual(Model.Layout.us.shiftedLetter("a"), "A")
        // Digits and punctuation keep the encoder's US Shift mapping.
        XCTAssertNil(Model.Layout.us.shiftedLetter("1"))
        XCTAssertNil(Model.Layout.french.shiftedLetter("'"))
        XCTAssertEqual(Model.Layout.ukrainian.shiftedLetter("є"), "Є")
    }

    func testLongPressListsFollowApple() {
        func list(_ layout: Model.Layout, _ text: String, shifted: Bool = false) -> [String]? {
            layout.variants(for: text, shifted: shifted)
        }
        XCTAssertEqual(list(.us, "e")?.first, "e")
        XCTAssertEqual(list(.french, "e")?.first, "é")
        XCTAssertEqual(list(.german, "a")?.first, "ä")
        XCTAssertEqual(list(.romanian, "s")?.first, "ș")
        XCTAssertEqual(list(.portuguese, "c"), ["ç", "c", "č", "ć"])
        XCTAssertEqual(list(.brazilianPortuguese, "c"), ["ç", "c"])
        XCTAssertEqual(list(.brazilianPortuguese, "1"), ["1º", "1ª", "1"])
        XCTAssertEqual(list(.portuguese, "1"), ["1.º", "1.ª", "1"])
        // Languages don't inherit English letters, as on Apple's keyboards.
        XCTAssertNil(list(.german, "z"))
        XCTAssertNil(list(.us, "q"))
        XCTAssertEqual(list(.englishQWERTZ, "a"), list(.us, "a"))
        // Capitals use Apple's own order where it differs.
        XCTAssertEqual(list(.us, "s", shifted: true), ["S", "ẞ", "Ś", "Š", "Ş", "Ș"])
        XCTAssertEqual(list(.us, "e", shifted: true)?.first, "E")
        XCTAssertEqual(list(.turkish, "i", shifted: true)?.contains("İ"), true)
        // Punctuation falls back to the shared lists.
        XCTAssertEqual(list(.spanish, "?"), ["¿", "?"])
        XCTAssertEqual(list(.us, "$"), ["$", "¢"])
        XCTAssertEqual(list(.german, "\"")?.first, "„")
        for layout in Model.Layout.allCases {
            let keys = Model.Page.allCases.flatMap { Model.rows(page: $0, layout: layout).flatMap { $0 } }
            for case .text(let text) in keys.map(\.action) {
                for shifted in [false, true] {
                    guard let choices = list(layout, text, shifted: shifted) else { continue }
                    XCTAssertEqual(Set(choices).count, choices.count, "\(layout) \(text) repeats a choice")
                    XCTAssertFalse(choices.contains(""), "\(layout) \(text)")
                }
            }
        }
    }

    /// Production row frames for the three typing rows plus the bottom row.
    private func rowFrames(_ rows: [[Model.Key]], width: Double, top: Double) -> [[CGRect]] {
        let columns = Model.columns(rows)
        return rows.enumerated().map { index, row in
            let inset = index < 3 ? Model.rowInset(weight: row.reduce(0) { $0 + $1.weight }, columns: columns, width: width) : 2
            return Model.frames(keys: row, width: width, y: top + Double(index) * 54, height: 54, inset: inset)
        }
    }

    private func context(_ document: TerminalCorrectionContext) -> Model.SuggestionContext? {
        Model.SuggestionContext(document: document.document, eligibleCount: document.eligibleUTF16Count,
                                generation: document.generation, documentGeneration: document.documentGeneration)
    }

    // MARK: Two-finger swipes

    private func swipe(_ first: CGVector, _ second: CGVector) -> Model.TwoFingerSwipe {
        let origins = [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 110)]
        var swipe = Model.TwoFingerSwipe(first: origins[0], second: origins[1], began: 0)
        for (finger, travel) in [first, second].enumerated() {
            swipe.move(finger: finger, to: CGPoint(x: origins[finger].x + travel.dx, y: origins[finger].y + travel.dy))
        }
        return swipe
    }

    func testTwoFingersMovingAlikeSwipe() {
        XCTAssertEqual(swipe(CGVector(dx: -20, dy: 2), CGVector(dx: -18, dy: -3)).direction, .left)
        XCTAssertEqual(swipe(CGVector(dx: 24, dy: 6), CGVector(dx: 14, dy: 0)).direction, .right)
        XCTAssertEqual(swipe(CGVector(dx: 4, dy: -22), CGVector(dx: -2, dy: -18)).direction, .up)
        XCTAssertEqual(swipe(CGVector(dx: 0, dy: 18), CGVector(dx: 0, dy: 18)).direction, .down)
    }

    func testTypingAndPinchingAreNotTwoFingerSwipes() {
        // Finger roll on two keys, one thumb flicking while the other rests, a pinch, and a twist.
        XCTAssertNil(swipe(CGVector(dx: 6, dy: 5), CGVector(dx: 7, dy: 4)).direction)
        XCTAssertNil(swipe(CGVector(dx: 8, dy: 0), CGVector(dx: 0, dy: 0)).direction)
        XCTAssertNil(swipe(CGVector(dx: 0, dy: -60), CGVector(dx: 1, dy: -2)).direction)
        XCTAssertNil(swipe(CGVector(dx: 30, dy: 0), CGVector(dx: -30, dy: 0)).direction)
        XCTAssertNil(swipe(CGVector(dx: 30, dy: 0), CGVector(dx: 0, dy: 30)).direction)
    }

    func testTwoFingerRowsDoNotAccelerate() {
        func rows(travel: CGFloat, over duration: TimeInterval) -> Int {
            var drag = Model.CursorDrag(at: .zero, time: 0, speedScale: 1,
                                        rowHeight: Model.TwoFingerSwipe.rowHeight, acceleratesRows: false)
            return (1...10).reduce(0) { total, step in
                let share = Double(step) / 10
                return total + (drag.move(to: CGPoint(x: 0, y: -travel * share), at: duration * share)?.count ?? 0)
            }
        }
        XCTAssertEqual(rows(travel: 84, over: 0.05), 3)
        XCTAssertEqual(rows(travel: 84, over: 2), 3)
    }

    func testTwoFingerArrowsRoundTrip() {
        for direction in Model.TwoFingerSwipe.Direction.allCases {
            XCTAssertEqual(Model.TwoFingerSwipe.Direction(arrow: direction.arrow), direction)
        }
        XCTAssertNil(Model.TwoFingerSwipe.Direction(arrow: "x"))
    }

    func testAbbreviationContextCoversExactlyTheAbbreviation() {
        let context = Model.SuggestionContext(document: "sudo ;up", abbreviation: ";up", eligibleCount: 8,
                                              generation: 1, documentGeneration: 1)
        XCTAssertEqual(context?.word, ";up")
        XCTAssertEqual(context?.range, NSRange(location: 5, length: 3))
        // Text typed before the context began cannot be erased.
        XCTAssertNil(Model.SuggestionContext(document: "sudo ;up", abbreviation: ";up", eligibleCount: 2,
                                             generation: 1, documentGeneration: 1))
    }
}
