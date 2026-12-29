//
//  DictationDelivery.swift
//  rootshell
//
//  Carries dictated phrases to the terminal in the order they were spoken,
//  through the preview or straight in, with an optional AI cleanup on the way.
//  Two rules hold throughout: a command a model changed never runs before it
//  was on screen, and text that waited for a model is never typed into input
//  the user has changed since. Free of UIKit and audio so it can be unit tested.
//

import Foundation
import Observation

@MainActor
@Observable
final class DictationDelivery {
    /// Dictated text waiting in the preview.
    struct Phrase: Identifiable {
        let id = UUID()
        var text: String
        /// The words as recognized while AI Cleanup still has to edit them.
        var raw: String?
        var style: DictationFormatter.Style
        /// What a cleanup replaced, for Undo.
        var original: [Phrase] = []
        /// Return was asked for after this phrase, so the next one starts a new line.
        var endsLine = false
        /// Already sent to the cleanup model, so it may go again as context for the next phrase.
        var wasSent = false
    }

    enum Notice: Equatable {
        /// The words were kept as recognized.
        case cleanupFailed(String)
        /// Cleanup changed a command that was about to run.
        case reviewCommand
        /// The user typed while the text waited for cleanup.
        case inputChanged
    }

    struct CleanupJob {
        var raw: String
        var style: DictationFormatter.Style
        var preceding: String
        var mode: DictationCommitMode
        weak var target: DictationTarget?
    }

    private struct LiveItem {
        enum Kind { case step(DictationStep), utteranceEnded }
        var kind: Kind
        /// Undo takes back an utterance's text together with its Return.
        var utterance: UUID

        var text: String? {
            if case .step(let step) = kind, case .text(let text) = step.action { return text }
            return nil
        }
        var isSubmit: Bool {
            if case .step(let step) = kind { return step.action == .submit }
            return false
        }
    }

    private struct Commit {
        var submit: Bool
        /// The last phrase it covers.
        var through: UUID
        var generation: UInt64?
    }

    private struct Chunk {
        var text: String
        var wasSent: Bool
    }

    private final class Draft {
        let phrases: [Phrase]
        init(_ phrases: [Phrase]) { self.phrases = phrases }
    }

    /// Phrases waiting for Insert or Run.
    private(set) var phrases: [Phrase] = []
    private(set) var isCleaning = false
    private(set) var notice: Notice?
    private(set) var mode: DictationCommitMode
    private(set) var style: DictationFormatter.Style = .command
    /// Phrases inserted directly since the last Return, for Undo.
    private(set) var insertedCount = 0
    /// Live input has stopped behind a phrase the user has to look at first.
    private(set) var isHolding = false
    /// Live and Hands-Free input in order behind the phrase being cleaned.
    private var liveQueue: [LiveItem] = []

    @ObservationIgnored private(set) weak var target: DictationTarget?
    /// Outlives a target that is replaced while its text field or terminal stays.
    @ObservationIgnored private weak var draftOwner: AnyObject?
    /// Asked when a phrase arrives and again just before it is sent, so switching cleanup off takes effect at once.
    @ObservationIgnored private let cleans: @MainActor (DictationFormatter.Style, DictationCommitMode) -> Bool
    @ObservationIgnored private let clean: @MainActor (CleanupJob) async throws -> String
    @ObservationIgnored private let drafts = NSMapTable<AnyObject, Draft>.weakToStrongObjects()
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?
    /// The preview phrases being cleaned.
    @ObservationIgnored private var cleaningIDs: Set<UUID> = []
    /// The target's outside input when the live phrase being cleaned was sent off.
    @ObservationIgnored private var cleaningGeneration: UInt64?
    /// Inserts and Runs waiting for cleanup, oldest first.
    @ObservationIgnored private var commits: [Commit] = []
    @ObservationIgnored private var utterance = UUID()
    /// A command cleanup changed was shown after the current utterance began.
    @ObservationIgnored private var unseenEdit = false
    /// The current utterance began with the held phrase already on screen.
    @ObservationIgnored private var heardWhileHolding = false
    @ObservationIgnored private var insertedChunks: [Chunk] = []
    /// Hands-Free: the current utterance typed text that still needs its Return.
    @ObservationIgnored private var utteranceTyped = false
    /// Target input generation after our last delivery; any other input invalidates Undo.
    @ObservationIgnored private var deliveredGeneration: UInt64?

    init(mode: DictationCommitMode,
         cleans: @escaping @MainActor (DictationFormatter.Style, DictationCommitMode) -> Bool,
         clean: @escaping @MainActor (CleanupJob) async throws -> String) {
        self.mode = mode
        self.cleans = cleans
        self.clean = clean
    }

    // MARK: - State

    /// Insert and Run apply, rather than Return.
    var showsPreview: Bool { mode == .preview || isHolding }
    var previewText: String { showsPreview ? joined(phrases) : "" }
    /// Live phrases as recognized, not typed yet.
    var pendingLiveText: String {
        liveQueue.compactMap(\.text).reduce("") { DictationFormatter.joining($0, $1, style: style) }
    }
    var canUndo: Bool {
        showsPreview ? !phrases.isEmpty : insertedCount > 0 || liveQueue.contains { $0.text != nil }
    }
    /// The end of the preview was edited by AI Cleanup, and Undo brings back the original words.
    var showsCleanedText: Bool { showsPreview && phrases.last?.original.isEmpty == false }

    // MARK: - Session

    /// Points delivery at the pane in front. Unsent text never follows: it waits where it was dictated.
    func adopt(_ next: DictationTarget?) {
        guard let next, next !== target, !listening else { return }
        moveHeldInputToPreview()
        endCleanup()
        keepLinesApart()
        if let draftOwner {
            if phrases.isEmpty { drafts.removeObject(forKey: draftOwner) } else { drafts.setObject(Draft(phrases), forKey: draftOwner) }
        }
        phrases = []
        notice = nil
        unseenEdit = false
        target = next
        draftOwner = next.dictationDraftOwner
        resetInsertions()
        if let draftOwner, let draft = drafts.object(forKey: draftOwner) {
            drafts.removeObject(forKey: draftOwner)
            phrases = draft.phrases
        }
        if !phrases.isEmpty { mode = .preview }
        advance()
    }

    /// `mode` waits while there is unsent text, which only the preview can show.
    func begin(target next: DictationTarget, style: DictationFormatter.Style, mode: DictationCommitMode) {
        adopt(next)
        moveHeldInputToPreview()
        let mode = phrases.isEmpty ? mode : .preview
        if self.mode != mode {
            settle()
            resetInsertions()
        }
        self.mode = mode
        self.style = style
        notice = nil
        if liveQueue.isEmpty { utteranceTyped = false }
        utterance = UUID()
        listening = true
    }

    func speechStarted() {
        unseenEdit = false
        heardWhileHolding = isHolding
    }

    func receive(_ steps: [DictationStep]) {
        var steps = steps
        // Spoken with cleanup off: never sent, even if it is switched on before these words settle.
        if !cleans(style, mode) {
            for index in steps.indices { steps[index].raw = nil }
        }
        guard mode != .preview else { return receiveInPreview(steps) }
        if isHolding, heardWhileHolding, steps.count == 1, let action = steps.first?.action {
            if action == .submit { return insert(submit: true) }
            if action == .scratchThat { return undo() }
        }
        liveQueue += steps.map { LiveItem(kind: .step($0), utterance: utterance) }
        drainLiveQueue()
    }

    func utteranceEnded() {
        defer { utterance = UUID() }
        guard mode != .preview else { return }
        liveQueue.append(LiveItem(kind: .utteranceEnded, utterance: utterance))
        drainLiveQueue()
    }

    /// Listening ended. `commit` is an Insert or Run tapped while it was still going.
    func finished(commit submit: Bool? = nil) {
        listening = false
        if let submit { queueCommit(submit: submit) } else { advance() }
    }

    /// Settles everything waiting for cleanup on the words as recognized. A waiting Insert or
    /// Run is dropped; Live text is typed.
    func settle() {
        let interrupted = cleaningGeneration.map { $0 != target?.dictationExternalGeneration } ?? false
        endCleanup()
        keepLinesApart()
        for index in phrases.indices { phrases[index].raw = nil }
        for index in liveQueue.indices {
            if case .step(var step) = liveQueue[index].kind {
                step.raw = nil
                liveQueue[index].kind = .step(step)
            }
        }
        if interrupted, let text = liveQueue.first?.text {
            liveQueue.removeFirst()
            hold(text, original: text, notice: .inputChanged)
        }
        drainLiveQueue()
    }

    // MARK: - Actions

    /// Sends the preview. Waits for a running cleanup; asking again sends the words as shown.
    func insert(submit: Bool) {
        if isHolding { return releaseHeld(submit: submit) }
        if !commits.isEmpty, isCleaning {
            endCleanup()
            for index in phrases.indices { phrases[index].raw = nil }
            commits[commits.count - 1].submit = submit
            advance()
        } else {
            queueCommit(submit: submit)
        }
    }

    /// Return from the pane or HUD. Sends what is shown, without waiting for cleanup.
    func submitLine() {
        if !liveQueue.isEmpty {
            settle()
            // Held for the user to look at, or its own Return is already sent.
            if isHolding || insertedChunks.isEmpty { return }
        }
        target?.dictationSubmit()
        resetInsertions()
    }

    func clear() {
        endCleanup()
        commits = []
        notice = nil
        phrases = []
        if isHolding {
            isHolding = false
            liveQueue = []
        }
    }

    /// Replaces the preview with hand-edited text.
    func replacePreview(with text: String) {
        guard text != previewText else { return }
        let phrase = Phrase(text: text, style: style)
        if isHolding, !text.isEmpty {
            notice = nil
            phrases = [phrase]
            return
        }
        clear()
        if !text.isEmpty { phrases = [phrase] }
    }

    func clearNotice() { notice = nil }

    /// Takes back one step: a running cleanup, then its edit, then the phrase.
    func undo() {
        notice = nil
        if showsPreview {
            guard let last = phrases.last else { return }
            if cleaningIDs.contains(last.id) {
                for index in phrases.indices where cleaningIDs.contains(phrases[index].id) { phrases[index].raw = nil }
                endCleanup()
            } else {
                phrases.removeLast()
                phrases += last.original
                if isHolding, phrases.isEmpty {
                    isHolding = false
                    drainLiveQueue()
                }
            }
            commits.removeAll { $0.through == last.id }
            advance()
            return
        }
        if let index = liveQueue.lastIndex(where: { $0.text != nil }) {
            if index == 0 { endCleanup() }
            let undone = liveQueue[index].utterance
            // Its Return, spoken or Hands-Free's own, goes with it.
            let rest = liveQueue[index...].filter { $0.utterance != undone }
            if rest.count < liveQueue[index...].count - 1 { utteranceTyped = false }
            liveQueue.replaceSubrange(index..., with: rest)
            drainLiveQueue()
            return
        }
        undoInsertion()
    }

    private func undoInsertion() {
        discardStaleInsertions()
        guard let target, let chunk = insertedChunks.popLast() else { return }
        target.dictationDeleteBackward(chunk.text.count)
        deliveredGeneration = target.dictationInputGeneration
        insertedCount = insertedChunks.count
        if insertedChunks.isEmpty { utteranceTyped = false }
    }

    // MARK: - Preview

    private func receiveInPreview(_ steps: [DictationStep]) {
        for step in steps {
            switch step.action {
            case .text(let text):
                phrases.append(Phrase(text: text, raw: step.raw, style: style))
            case .submit:
                // Lines already waiting for a look keep their turn; this one joins them.
                if steps.count > 1, phrases.dropLast().contains(where: \.endsLine) {
                    phrases[phrases.count - 1].endsLine = true
                } else if steps.count == 1, unseenEdit {
                    // Spoken before the edited command appeared.
                    unseenEdit = false
                    notice = .reviewCommand
                } else {
                    queueCommit(submit: true)
                }
            case .scratchThat:
                undo()
            case .key(let key):
                target?.dictationSend(key)
                resetInsertions()
            }
        }
    }

    private func queueCommit(submit: Bool) {
        let start = commits.last.flatMap { commit in phrases.firstIndex { $0.id == commit.through } }.map { $0 + 1 } ?? 0
        let waiting = phrases[start...]
        guard let through = waiting.first(where: \.endsLine) ?? waiting.last else {
            // Nothing new to send: Return alone.
            if submit, commits.isEmpty {
                target?.dictationSubmit()
                resetInsertions()
            }
            return
        }
        commits.append(Commit(submit: submit, through: through.id, generation: target?.dictationExternalGeneration))
        advance()
    }

    /// Cleans finished phrases, then performs waiting Inserts and Runs in order.
    private func advance() {
        while mode == .preview, cleanupTask == nil {
            var end = phrases.count
            if let commit = commits.first {
                guard let index = phrases.firstIndex(where: { $0.id == commit.through }) else {
                    commits.removeFirst()
                    continue
                }
                end = index + 1
            } else if listening {
                // The whole passage gives better context than single phrases.
                return
            }
            if let start = phrases[..<end].firstIndex(where: { $0.raw != nil }) {
                guard cleans(phrases[start].style, .preview) else {
                    phrases[start].raw = nil
                    continue
                }
                cleanPreview(from: start, before: end)
                return
            }
            guard let commit = commits.first else { return }
            guard deliver(commit, count: end) else { return }
        }
    }

    /// False when the commit was turned down and its text stays in the preview.
    private func deliver(_ commit: Commit, count: Int) -> Bool {
        guard let target, target.dictationCanReceive, target.dictationExternalGeneration == commit.generation else {
            keepLinesApart()
            notice = .inputChanged
            return false
        }
        commits.removeFirst()
        let text = joined(phrases.prefix(count))
        phrases.removeFirst(count)
        if notice == .reviewCommand || notice == .inputChanged { notice = nil }
        target.dictationInsert(text)
        if commit.submit { target.dictationSubmit() }
        // Our own input is not a reason to turn down the commits behind this one.
        let after = target.dictationExternalGeneration
        for index in commits.indices where commits[index].generation == commit.generation {
            commits[index].generation = after
        }
        // Live-mode chunks before this text can no longer be undone by length.
        resetInsertions()
        return true
    }

    /// Drops waiting commits, but remembers where each submitted line ended.
    private func keepLinesApart() {
        for commit in commits where commit.submit {
            if let index = phrases.firstIndex(where: { $0.id == commit.through }) { phrases[index].endsLine = true }
        }
        commits = []
    }

    private func cleanPreview(from start: Int, before end: Int) {
        let runStyle = phrases[start].style
        var run: [Phrase] = []
        for phrase in phrases[start..<end] {
            guard phrase.raw != nil, phrase.style == runStyle else { break }
            run.append(phrase)
            if phrase.endsLine { break }
        }
        cleaningIDs = Set(run.map(\.id))
        let preceding = phrases[..<start].reversed().prefix(while: \.wasSent).reversed()
        for index in start..<start + run.count { phrases[index].wasSent = true }
        startCleanup(run.compactMap(\.raw).joined(separator: " "), style: runStyle,
                     preceding: joined(Array(preceding))) { [weak self] in self?.finishPreviewCleanup($0, run: run) }
    }

    private func finishPreviewCleanup(_ result: Result<String, any Error>, run: [Phrase]) {
        cleaningIDs = []
        guard let last = run.last, let start = phrases.firstIndex(where: { $0.id == run[0].id }) else { return advance() }
        let range = start..<start + run.count
        for index in range { phrases[index].raw = nil }
        switch result {
        case .success(let text):
            let original = Array(phrases[range])
            guard text != joined(original) else { break }
            let cleaned = Phrase(text: text, style: last.style, original: original,
                                 endsLine: phrases[range.upperBound - 1].endsLine, wasSent: true)
            phrases.replaceSubrange(range, with: [cleaned])
            for index in commits.indices where original.contains(where: { $0.id == commits[index].through }) {
                commits[index].through = cleaned.id
            }
            if last.style == .command, commits.first?.submit == true {
                keepLinesApart()
                notice = .reviewCommand
                unseenEdit = true
            }
        case .failure(let error):
            notice = .cleanupFailed(error.localizedDescription)
        }
        advance()
    }

    // MARK: - Live

    /// Types held input in the order it was spoken.
    private func drainLiveQueue() {
        while cleanupTask == nil, !isHolding, let item = liveQueue.first {
            guard case .step(let step) = item.kind, let raw = step.raw, case .text(let local) = step.action,
                  cleans(style, mode) else {
                liveQueue.removeFirst()
                switch item.kind {
                case .step(let step): apply(step)
                case .utteranceEnded: endUtterance()
                }
                continue
            }
            cleaningGeneration = target?.dictationExternalGeneration
            let preceding = insertedChunks.reversed().prefix(while: \.wasSent).reversed().map(\.text).joined()
            startCleanup(raw, style: style, preceding: preceding) { [weak self] in
                self?.finishLiveCleanup($0, local: local)
            }
        }
    }

    private func finishLiveCleanup(_ result: Result<String, any Error>, local: String) {
        let interrupted = cleaningGeneration != target?.dictationExternalGeneration
        cleaningGeneration = nil
        liveQueue.removeFirst()
        if case .failure(let error) = result { notice = .cleanupFailed(error.localizedDescription) }
        let text = (try? result.get()) ?? local
        let edited = style == .command && text != local
        let submits = liveQueue.prefix { $0.text == nil }.contains(where: \.isSubmit)
        if interrupted || (edited && submits) {
            hold(text, original: local, notice: interrupted ? .inputChanged : .reviewCommand)
        } else {
            apply(DictationStep(action: .text(text)), wasSent: true)
            if edited { unseenEdit = true }
        }
        drainLiveQueue()
    }

    /// Shows a phrase in the preview instead of typing it. Its queued Return is now the user's to give.
    private func hold(_ text: String, original: String, notice: Notice?) {
        var phrase = Phrase(text: text, style: style)
        if text != original { phrase.original = [Phrase(text: original, style: style)] }
        phrases = [phrase]
        isHolding = true
        heardWhileHolding = false
        if let notice { self.notice = notice }
        let next = liveQueue.firstIndex { $0.text != nil } ?? liveQueue.count
        liveQueue = liveQueue[..<next].filter { !$0.isSubmit } + liveQueue[next...]
    }

    private func releaseHeld(submit: Bool) {
        guard let target, target.dictationCanReceive else { return }
        let text = previewText
        isHolding = false
        phrases = []
        notice = nil
        apply(DictationStep(action: .text(text)))
        // Insert is not Run, even in Hands-Free.
        utteranceTyped = false
        if submit {
            target.dictationSubmit()
            resetInsertions()
        }
        drainLiveQueue()
    }

    /// Leaving Live with input still waiting: it stays as unsent text.
    private func moveHeldInputToPreview() {
        guard isHolding || !liveQueue.isEmpty else { return }
        endCleanup()
        isHolding = false
        var line = phrases
        for item in liveQueue {
            if let text = item.text {
                line.append(Phrase(text: text, style: style))
            } else if item.isSubmit, !line.isEmpty {
                line[line.count - 1].endsLine = true
            }
        }
        phrases = line
        liveQueue = []
        mode = .preview
    }

    private func apply(_ step: DictationStep, wasSent: Bool = false) {
        guard let target, target.dictationCanReceive else {
            // The pane went out of reach; keep the words where they can be found.
            if case .text(let text) = step.action, draftOwner != nil { hold(text, original: text, notice: nil) }
            return
        }
        discardStaleInsertions()
        switch step.action {
        case .text(let text):
            let chunk = DictationFormatter.separator(insertedChunks.last?.text ?? "", text, style: style) + text
            target.dictationInsert(chunk)
            insertedChunks.append(Chunk(text: chunk, wasSent: wasSent))
            deliveredGeneration = target.dictationInputGeneration
            utteranceTyped = true
        case .submit where unseenEdit && style == .command:
            // Spoken before the edited command appeared.
            unseenEdit = false
            notice = .reviewCommand
        case .submit:
            target.dictationSubmit()
            resetInsertions()
        case .scratchThat:
            undoInsertion()
        case .key(let key):
            target.dictationSend(key)
            resetInsertions()
        }
        insertedCount = insertedChunks.count
    }

    private func endUtterance() {
        if mode == .handsFree {
            // The pending Return belongs to text still on the line.
            if utteranceTyped, !insertedChunks.isEmpty, target?.dictationInputGeneration == deliveredGeneration {
                target?.dictationSubmit()
            }
            // Hands-Free starts every utterance on a fresh line; Live keeps spacing across pauses.
            resetInsertions()
        }
        utteranceTyped = false
    }

    // MARK: - Shared

    private func joined(_ phrases: some Sequence<Phrase>) -> String {
        var text = ""
        var newLine = false
        for phrase in phrases {
            text = newLine ? text + "\n" + phrase.text : DictationFormatter.joining(text, phrase.text, style: style)
            newLine = phrase.endsLine
        }
        return text
    }

    /// Typing, pasting or Return since our last insertion moved the cursor
    /// context; deleting "the last phrase" would then remove someone else's text.
    private func discardStaleInsertions() {
        guard !insertedChunks.isEmpty, target?.dictationInputGeneration != deliveredGeneration else { return }
        resetInsertions()
    }

    /// Also drops a pending Hands-Free Return: the text it was for is gone or sent.
    private func resetInsertions() {
        insertedChunks = []
        insertedCount = 0
        utteranceTyped = false
        deliveredGeneration = target?.dictationInputGeneration
    }

    private func startCleanup(_ raw: String, style: DictationFormatter.Style, preceding: String,
                              completion: @escaping @MainActor (Result<String, any Error>) -> Void) {
        isCleaning = true
        if case .cleanupFailed = notice { notice = nil }
        let job = CleanupJob(raw: raw, style: style, preceding: preceding, mode: mode, target: target)
        cleanupTask = Task { [weak self, clean] in
            let result: Result<String, any Error>
            do { result = .success(try await clean(job)) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self else { return }
            self.cleanupTask = nil
            self.isCleaning = false
            completion(result)
        }
    }

    /// Stops the request without settling the text it was for.
    private func endCleanup() {
        cleanupTask?.cancel()
        cleanupTask = nil
        isCleaning = false
        cleaningIDs = []
        cleaningGeneration = nil
    }
}
