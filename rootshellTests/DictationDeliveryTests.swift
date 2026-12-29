import XCTest

/// Stands in for a terminal: records what reached it.
@MainActor
private final class FakeTarget: DictationTarget {
    var log: [String] = []
    var line = ""
    var generation: UInt64 = 0
    var own: UInt64 = 0
    var canReceive = true
    /// What the text belongs to; a text field outlives the target made for it.
    weak var field: NSObject?
    var keepsDraft = true

    var dictationCanReceive: Bool { canReceive }
    var dictationAgentName: String? { nil }
    var dictationScreenText: String? { nil }
    var dictationInputGeneration: UInt64 { generation }
    var dictationExternalGeneration: UInt64 { generation - own }
    var dictationDraftOwner: AnyObject? { keepsDraft ? field ?? self : nil }
    func dictationInsert(_ text: String) { sent(); line += text }
    func dictationSubmit() { sent(); log.append(line); line = "" }
    func dictationSend(_ key: DictationKey) { sent() }
    func dictationDeleteBackward(_ count: Int) { sent(); line.removeLast(count) }
    private func sent() { generation += 1; own += 1 }
    /// The user types something.
    func type(_ text: String) { generation += 1; line += text }
}

@MainActor
final class DictationDeliveryTests: XCTestCase {
    private struct Failure: Error {}
    private var target = FakeTarget()
    private var requests: [String] = []
    private var contexts: [String] = []
    private var waiting: [CheckedContinuation<String, any Error>] = []
    private var cleanupOn = true

    override func setUp() async throws {
        target = FakeTarget()
        requests = []
        contexts = []
        waiting = []
        cleanupOn = true
    }

    private func make(_ mode: DictationCommitMode, _ style: DictationFormatter.Style = .command) -> DictationDelivery {
        let delivery = DictationDelivery(
            mode: mode,
            cleans: { [unowned self] style, mode in cleanupOn && !(style == .command && mode == .handsFree) },
            clean: { [unowned self] job in
                requests.append(job.raw)
                contexts.append(job.preceding)
                return try await withCheckedThrowingContinuation { self.waiting.append($0) }
            })
        delivery.begin(target: target, style: style, mode: mode)
        return delivery
    }

    /// Speaks one utterance the way the recognizer reports it.
    private func say(_ phrase: String, to delivery: DictationDelivery, started: Bool = true) {
        if started { delivery.speechStarted() }
        let formatter = DictationFormatter(.init(style: delivery.style, voiceCommands: true))
        delivery.receive(formatter.steps(for: phrase))
        delivery.utteranceEnded()
    }

    private func reply(_ text: String?) async {
        for _ in 0..<20 where waiting.isEmpty { await Task.yield() }
        guard !waiting.isEmpty else { return XCTFail("no request") }
        let next = waiting.removeFirst()
        if let text { next.resume(returning: text) } else { next.resume(throwing: Failure()) }
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: - Commands never run unseen

    func testLiveHoldsAnEditedCommandThatWasToldToRun() async {
        let delivery = make(.live)
        say("get status and press enter", to: delivery)
        await reply("git status")
        XCTAssertEqual(target.log, [])
        XCTAssertEqual(target.line, "")
        XCTAssertEqual(delivery.previewText, "git status")
        XCTAssertEqual(delivery.notice, .reviewCommand)
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["git status"])
        XCTAssertFalse(delivery.showsPreview)
    }

    func testLiveRunsAnUnchangedCommand() async {
        let delivery = make(.live)
        say("git status and press enter", to: delivery)
        await reply("git status")
        XCTAssertEqual(target.log, ["git status"])
    }

    func testSpokenReturnRunsOnlyAfterTheEditWasShown() async {
        let delivery = make(.live)
        say("get status", to: delivery)
        delivery.speechStarted()
        await reply("git status")
        XCTAssertEqual(target.line, "git status")
        say("press enter", to: delivery, started: false)
        XCTAssertEqual(target.log, [], "spoken before the edit appeared")
        XCTAssertEqual(delivery.notice, .reviewCommand)
        say("press enter", to: delivery)
        XCTAssertEqual(target.log, ["git status"])
    }

    func testSpokenReturnReleasesAHeldCommand() async {
        let delivery = make(.live)
        say("get status and press enter", to: delivery)
        await reply("git status")
        say("press enter", to: delivery)
        XCTAssertEqual(target.log, ["git status"])
    }

    func testPreviewHoldsAnEditedCommandAfterRun() async {
        let delivery = make(.preview)
        say("get status", to: delivery)
        delivery.finished(commit: true)
        await reply("git status")
        XCTAssertEqual(target.log, [])
        XCTAssertEqual(delivery.notice, .reviewCommand)
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["git status"])
    }

    func testPreviewRunsOnlyAfterTheEditWasShown() async {
        let delivery = make(.preview)
        say("get status and press enter", to: delivery)
        delivery.speechStarted()
        await reply("git status")
        XCTAssertEqual(delivery.notice, .reviewCommand)
        say("press enter", to: delivery, started: false)
        XCTAssertEqual(target.log, [], "spoken before the edit appeared")
        say("press enter", to: delivery)
        XCTAssertEqual(target.log, ["git status"])
    }

    func testHandsFreeCommandsAreNotCleaned() {
        let delivery = make(.handsFree)
        say("git status", to: delivery)
        XCTAssertEqual(requests, [])
        XCTAssertEqual(target.log, ["git status"])
    }

    // MARK: - Turning cleanup off

    func testTurningCleanupOffKeepsWaitingPhrasesLocal() async {
        let delivery = make(.live)
        say("one thing", to: delivery)
        say("two things", to: delivery)
        cleanupOn = false
        await reply("one thing")
        XCTAssertEqual(requests, ["one thing"])
        XCTAssertEqual(target.line, "one thing two things")
    }

    func testTurningCleanupOffBeforeStoppingKeepsPreviewLocal() {
        let delivery = make(.preview)
        say("git status", to: delivery)
        cleanupOn = false
        delivery.finished()
        XCTAssertFalse(delivery.isCleaning)
        XCTAssertEqual(delivery.previewText, "git status")
    }

    func testTextDictatedWithCleanupOffIsNeverContext() async {
        for mode in [DictationCommitMode.live, .preview] {
            try? await setUp()
            cleanupOn = false
            let delivery = make(mode, .agent)
            say("my secret words", to: delivery)
            cleanupOn = true
            say("first open", to: delivery)
            if mode == .preview { delivery.finished() }
            await reply("First open.")
            if mode == .preview { delivery.begin(target: target, style: .agent, mode: mode) }
            say("second open", to: delivery)
            if mode == .preview { delivery.finished() }
            await reply("Second open.")
            XCTAssertEqual(requests, ["first open", "second open"])
            XCTAssertEqual(contexts.map { $0.trimmingCharacters(in: .whitespaces) }, ["", "First open."])
        }
    }

    // MARK: - The user types meanwhile

    func testTypingWhileCleaningHoldsTheTextAndItsReturn() async {
        let delivery = make(.handsFree, .agent)
        say("fix the test", to: delivery)
        target.type("rm ")
        await reply("Fix the test.")
        XCTAssertEqual(target.line, "rm ")
        XCTAssertEqual(target.log, [])
        XCTAssertEqual(delivery.previewText, "Fix the test.")
        XCTAssertEqual(delivery.notice, .inputChanged)
        delivery.insert(submit: false)
        XCTAssertEqual(target.line, "rm Fix the test.")
        XCTAssertEqual(target.log, [], "Insert is not Run")
    }

    func testTypingWhilePreviewCleansTurnsDownTheRun() async {
        let delivery = make(.preview, .agent)
        say("fix the test", to: delivery)
        delivery.finished(commit: true)
        target.type("x")
        await reply("Fix the test.")
        XCTAssertEqual(target.log, [])
        XCTAssertEqual(delivery.previewText, "Fix the test.")
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["xFix the test."])
    }

    func testOwnInputIsNotTheUsers() async {
        let delivery = make(.handsFree, .agent)
        say("first one", to: delivery)
        say("second one", to: delivery)
        await reply("First one.")
        await reply("Second one.")
        XCTAssertEqual(target.log, ["First one.", "Second one."])
    }

    // MARK: - Undo

    func testUndoTakesTheReturnWithTheText() async {
        let delivery = make(.live)
        say("first thing", to: delivery)
        say("git status and press enter", to: delivery)
        delivery.undo()
        await reply("first thing")
        XCTAssertEqual(target.line, "first thing")
        XCTAssertEqual(target.log, [])
    }

    func testUndoOfTheOnlyWaitingUtterance() {
        let delivery = make(.live)
        say("git status and press enter", to: delivery)
        delivery.undo()
        XCTAssertEqual(target.log, [])
        XCTAssertFalse(delivery.isCleaning)
        XCTAssertFalse(delivery.canUndo)
    }

    func testUndoRestoresWordsThenRemovesThem() async {
        let delivery = make(.preview, .agent)
        say("feature log in fix", to: delivery)
        delivery.finished()
        await reply("feature/login-fix")
        XCTAssertTrue(delivery.showsCleanedText)
        delivery.undo()
        XCTAssertEqual(delivery.previewText, "feature log in fix")
        delivery.undo()
        XCTAssertEqual(delivery.previewText, "")
    }

    // MARK: - Order

    func testSpokenSubmissionsStaySeparate() async {
        let delivery = make(.preview, .agent)
        say("first one and press enter", to: delivery)
        say("second one and press enter", to: delivery)
        await reply("First one.")
        await reply("Second one.")
        XCTAssertEqual(target.log, ["First one.", "Second one."])
    }

    func testReviewKeepsLaterLinesSeparate() async {
        let delivery = make(.preview)
        say("get status and press enter", to: delivery)
        say("git log and press enter", to: delivery)
        await reply("git status")
        delivery.finished()
        await reply("git log")
        XCTAssertEqual(delivery.previewText, "git status\ngit log")
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["git status"])
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["git status", "git log"])
    }

    func testFailureKeepsTheWords() async {
        let delivery = make(.live)
        say("git status", to: delivery)
        await reply(nil)
        XCTAssertEqual(target.line, "git status")
        guard case .cleanupFailed = delivery.notice else { return XCTFail("no notice") }
    }

    func testReturnSendsWhatIsShown() {
        let delivery = make(.live)
        say("git status", to: delivery)
        delivery.submitLine()
        XCTAssertEqual(target.log, ["git status"])
    }

    // MARK: - Moving between panes

    func testEachTerminalKeepsItsOwnText() async {
        let delivery = make(.preview, .agent)
        say("for the first", to: delivery)
        delivery.finished()
        let second = FakeTarget()
        delivery.adopt(second)
        XCTAssertEqual(delivery.previewText, "")
        delivery.begin(target: second, style: .command, mode: .preview)
        say("ls", to: delivery)
        delivery.finished(commit: true)
        for _ in 0..<20 where waiting.count < 2 { await Task.yield() }
        waiting.last?.resume(returning: "ls")
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(second.log, ["ls"])
        XCTAssertEqual(target.log, [])
        delivery.adopt(target)
        XCTAssertEqual(delivery.previewText, "for the first")
        waiting.first?.resume(throwing: Failure())
    }

    func testTextNeverFollowsToAnotherTarget() {
        cleanupOn = false
        target.keepsDraft = false
        let delivery = make(.preview, .agent)
        say("only for here", to: delivery)
        delivery.finished()
        XCTAssertEqual(delivery.previewText, "only for here")
        let other = FakeTarget()
        delivery.adopt(other)
        XCTAssertEqual(delivery.previewText, "")
    }

    func testTextGoesWithAClosedTerminal() {
        cleanupOn = false
        let delivery = make(.preview, .agent)
        say("only for here", to: delivery)
        delivery.finished()
        target = FakeTarget()
        XCTAssertNil(delivery.target)
        delivery.adopt(target)
        XCTAssertEqual(delivery.previewText, "")
    }

    func testATextFieldKeepsItsTextAcrossTargets() {
        cleanupOn = false
        let field = NSObject()
        target.field = field
        let delivery = make(.preview, .agent)
        say("for the field", to: delivery)
        delivery.finished()
        target = FakeTarget()
        target.field = field
        let other = FakeTarget()
        delivery.adopt(other)
        XCTAssertEqual(delivery.previewText, "")
        delivery.adopt(target)
        XCTAssertEqual(delivery.previewText, "for the field")
    }

    func testLeavingKeepsSpokenLinesSeparate() async {
        let delivery = make(.preview, .agent)
        say("first one and press enter", to: delivery)
        say("second one and press enter", to: delivery)
        delivery.finished()
        let other = FakeTarget()
        delivery.adopt(other)
        cleanupOn = false
        delivery.adopt(target)
        XCTAssertEqual(delivery.previewText, "first one\nsecond one")
        delivery.insert(submit: true)
        XCTAssertEqual(target.log, ["first one"])
    }

    func testSettlingKeepsSpokenLinesSeparate() {
        let delivery = make(.preview, .agent)
        say("first one and press enter", to: delivery)
        say("second one and press enter", to: delivery)
        delivery.settle()
        XCTAssertEqual(target.log, [])
        XCTAssertEqual(delivery.previewText, "first one\nsecond one")
    }

    func testLeavingALivePaneKeepsWaitingWords() {
        let delivery = make(.live)
        say("git status and press enter", to: delivery)
        delivery.finished()
        let other = FakeTarget()
        delivery.adopt(other)
        XCTAssertEqual(target.log, [])
        delivery.adopt(target)
        XCTAssertEqual(delivery.previewText, "git status")
        XCTAssertEqual(delivery.mode, .preview)
    }
}
