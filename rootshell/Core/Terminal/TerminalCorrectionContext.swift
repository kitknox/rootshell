import Foundation

/// The UIKit document is not a terminal screen. Only its explicitly attributed
/// suffix may be rewritten by direct keyboard assistance. Dictation owns a
/// separate suffix region for the bytes it sent itself. IME retains its own
/// document responsibilities. Eligibility ends at explicit input boundaries or
/// suffix truncation, never merely because typing pauses.
nonisolated struct TerminalCorrectionContext {
    enum Mutation {
        case text(String, eligible: Bool)
        case backspace(eligible: Bool)
        case legacyDocument(String)
        case correction(Replacement)
        case reset
        case invalidate
        case dictationBegan
        case dictationText(String)
        case dictationSettling
        case dictationEnded
        /// Live dictation may deliver with no signal at all: a plain insert,
        /// then a replace of exactly that inserted range. Adopt it.
        case dictationAdopt(NSRange)
        /// Offsets past either end step through shell text the document never saw.
        case moveCaret(to: Int)
    }

    /// Dictation authority is a session id stamped into UIKit positions plus a
    /// suffix region. No clock participates; lifecycle callbacks are async.
    struct DictationSession: Equatable {
        enum Phase: Equatable { case receiving, settling }
        let id: UInt64
        var phase: Phase
        var regionStart: Int
    }

    struct Replacement {
        let payload: Data
        let document: String
        let replayRange: NSRange
        let eligibleUTF16Count: Int
        let generation: UInt64
        let documentGeneration: UInt64
        let dictationID: UInt64?
    }

    private(set) var document = ""
    private(set) var generation: UInt64 = 0
    private(set) var documentGeneration: UInt64 = 0
    private(set) var eligibleUTF16Count = 0
    private(set) var dictation: DictationSession?
    /// Range written by the latest append or correction; any other edit clears it.
    private(set) var recentEditRange: NSRange?
    /// While text follows the caret, neither QuickType nor dictation owns a suffix.
    private(set) var textAfterCaretUTF16Count = 0
    private var dictationCounter: UInt64 = 0

    var caret: Int { document.utf16.count - textAfterCaretUTF16Count }
    var textBeforeCaret: String { String(document[..<String.Index(utf16Offset: caret, in: document)]) }

    // Bound the arrows a keyboard can send beyond known text in one move.
    static let caretSlack = 256

    static func inputOffsets(documentLength: Int, allowsCaretMoves: Bool) -> ClosedRange<Int> {
        let slack = allowsCaretMoves ? caretSlack : 0
        return -slack...(min(documentLength, Int.max - slack) + slack)
    }

    /// Only a step from the caret may go before the known text: that moves the
    /// caret into shell text the document never saw. Any other step stops at the
    /// start, which is how EFKey finds where its correction ends.
    static func inputOffset(from offset: Int, by delta: Int, documentLength: Int, caret: Int,
                            allowsCaretMoves: Bool) -> Int? {
        let (target, overflow) = offset.addingReportingOverflow(delta)
        guard !overflow, inputOffsets(documentLength: documentLength, allowsCaretMoves: allowsCaretMoves).contains(target),
              target >= 0 || offset == caret else { return nil }
        return target
    }

    func needsRequery(after mutation: Mutation, generation previousGeneration: UInt64,
                      documentGeneration previousDocumentGeneration: UInt64, clearedSelection: Bool) -> Bool {
        // UIKit reads back its own caret moves, and a new document makes old positions stale.
        if case .moveCaret = mutation { return documentGeneration != previousDocumentGeneration }
        return generation != previousGeneration || documentGeneration != previousDocumentGeneration || clearedSelection
    }

    var dictationRegion: NSRange? {
        dictation.map { NSRange(location: $0.regionStart, length: document.utf16.count - $0.regionStart) }
    }

    var isReceivingDictation: Bool { dictation?.phase == .receiving }

    /// Adoption has no signal behind it, so the erased tail keeps the
    /// QuickType deletion safeguards. Length and replay stay unbounded:
    /// hypotheses run long and may replay a newline.
    func canAdoptDictation(in range: NSRange) -> Bool {
        guard dictation == nil, let recent = recentEditRange, range.length > 0,
              range.location >= recent.location, NSMaxRange(range) <= NSMaxRange(recent),
              let indices = Self.range(range, in: document) else { return false }
        let erased = document[indices.lowerBound...]
        return erased.allSatisfy({ $0.unicodeScalars.count == 1 }) && Self.isPrintable(String(erased))
    }

    static func range(_ range: NSRange, in text: String) -> Range<String.Index>? {
        guard range.location >= 0, range.length >= 0,
              range.location <= text.utf16.count,
              range.length <= text.utf16.count - range.location,
              let result = Range(range, in: text),
              (result.lowerBound == text.endIndex || text.indices.contains(result.lowerBound)),
              (result.upperBound == text.endIndex || text.indices.contains(result.upperBound)) else { return nil }
        return result
    }

    static func isPrintable(_ text: String) -> Bool {
        !text.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator:
                return true
            case .format:
                // Joiners and emoji tag sequences participate in legitimate
                // graphemes. Other invisible formatting controls are unsafe.
                return scalar.value != 0x200C && scalar.value != 0x200D
                    && !(0xE0020...0xE007F).contains(scalar.value)
            default:
                return false
            }
        }
    }

    /// Only the final IME candidate can name a toolbar key. Never trim or
    /// split it: a separator or another letter makes the whole commit text.
    func isToolbarChordCommit(_ text: String, hasShortcutModifier: Bool, dictationDeliveryDepth: Int) -> Bool {
        guard hasShortcutModifier, dictation == nil, dictationDeliveryDepth == 0,
              text.utf8.count == 1, let letter = text.first else { return false }
        return letter.isASCII && letter.isLetter
    }

    /// Plain typing ends a settling session; explicit deliveries never do.
    /// Non-printable input is a boundary in either phase.
    func plainTextClosesDictation(_ text: String) -> Bool {
        guard let dictation else { return false }
        if !Self.isPrintable(text) { return true }
        return dictation.phase == .settling && text.count == 1
    }

    /// Count Characters to the UTF-16 target, rounding away from the caret
    /// inside a grapheme. Past the document, each unit is one step.
    func caretSteps(to target: Int) -> Int { caretWalk(to: target).steps }

    private func caretWalk(to target: Int) -> (steps: Int, caret: Int, uncertain: Bool) {
        var offset = caret
        var index = String.Index(utf16Offset: offset, in: document)
        var steps = 0
        var uncertain = false
        let left = target < offset
        let direction = left ? -1 : 1
        let boundary = left ? document.startIndex : document.endIndex
        while index != boundary && (left ? offset > target : offset < target) {
            let next = left ? document.index(before: index) : document.index(after: index)
            let character = document[left ? next : index]
            let text = String(character)
            // Some line editors move by scalar instead of grapheme.
            if character.unicodeScalars.count != 1 || !Self.isPrintable(text) { uncertain = true }
            offset += direction * text.utf16.count
            index = next
            steps += direction
        }
        let extra: Int
        if target < 0 {
            extra = max(target, -Self.caretSlack)
        } else {
            extra = min(max(target - document.utf16.count, 0), Self.caretSlack)
        }
        return (steps + extra, offset, uncertain || extra != 0)
    }

    @discardableResult
    mutating func apply(_ mutation: Mutation) -> Bool {
        switch mutation {
        case .correction(let replacement):
            return commit(replacement)
        case .invalidate:
            invalidate()
        case .reset:
            resetDocument()
        case .moveCaret(let target):
            let walk = caretWalk(to: target)
            guard walk.steps != 0 else { return false }
            if walk.uncertain {
                // Keep empty positions valid while sliding through unseen text.
                if !document.isEmpty || dictation != nil { resetDocument() }
            } else {
                endDictation()
                recentEditRange = nil
                textAfterCaretUTF16Count = document.utf16.count - walk.caret
                invalidate()
            }
        case .legacyDocument(let text):
            endDictation()
            recentEditRange = nil
            textAfterCaretUTF16Count = 0
            document = text
            documentGeneration &+= 1
            invalidate()
        case .text(let text, let eligible):
            if text == "\r" || text == "\n" {
                resetDocument()
            } else if textAfterCaretUTF16Count > 0 {
                // Tab or control bytes can rewrite the line around the caret.
                if Self.isPrintable(text) {
                    insertAtCaret(text)
                } else {
                    resetDocument()
                }
            } else {
                if plainTextClosesDictation(text) { endDictation() }
                append(text, eligible: eligible && dictation == nil)
            }
        case .dictationText(let text):
            if text == "\r" || text == "\n" {
                resetDocument()
            } else {
                if dictation == nil { beginDictation() }
                append(text, eligible: false)
            }
        case .dictationBegan:
            beginDictation()
        case .dictationSettling:
            dictation?.phase = .settling
        case .dictationEnded:
            recentEditRange = nil
            endDictation()
        case .dictationAdopt(let range):
            guard canAdoptDictation(in: range), let recent = recentEditRange else { return false }
            beginDictation(regionStart: recent.location)
        case .backspace(let eligible):
            recentEditRange = nil
            if textAfterCaretUTF16Count > 0 {
                deleteBeforeCaret()
            } else if let last = document.last {
                let text = String(last)
                guard last.unicodeScalars.count == 1, Self.isPrintable(text) else {
                    resetDocument()
                    break
                }
                let removed = text.utf16.count
                document.removeLast()
                documentGeneration &+= 1
                if let session = dictation, document.utf16.count < session.regionStart {
                    endDictation()
                }
                if eligible, removed <= eligibleUTF16Count {
                    eligibleUTF16Count -= removed
                    generation &+= 1
                } else {
                    invalidate()
                }
            } else {
                invalidate()
            }
        }
        boundDocument()
        return true
    }

    private mutating func insertAtCaret(_ text: String) {
        let index = String.Index(utf16Offset: caret, in: document)
        document.insert(contentsOf: text, at: index)
        // Offsets after the caret shifted.
        documentGeneration &+= 1
        recentEditRange = nil
        invalidate()
        resetIfCaretSplitsCharacter()
    }

    private mutating func deleteBeforeCaret() {
        let index = String.Index(utf16Offset: caret, in: document)
        guard index > document.startIndex else { invalidate(); return }
        let previous = document.index(before: index)
        let character = document[previous]
        guard character.unicodeScalars.count == 1, Self.isPrintable(String(character)) else {
            resetDocument()
            return
        }
        document.remove(at: previous)
        documentGeneration &+= 1
        invalidate()
        resetIfCaretSplitsCharacter()
    }

    private mutating func resetIfCaretSplitsCharacter() {
        // Regional indicators or variation selectors can merge across the caret.
        if Self.range(NSRange(location: caret, length: 0), in: document) == nil { resetDocument() }
    }

    private mutating func append(_ text: String, eligible: Bool) {
        let previousCount = document.utf16.count
        document += text
        let printable = Self.isPrintable(text)
        recentEditRange = printable ? NSRange(location: previousCount, length: document.utf16.count - previousCount) : nil
        if eligible && printable {
            eligibleUTF16Count += document.utf16.count - previousCount
        } else {
            invalidate()
        }
    }

    private mutating func resetDocument() {
        dictation = nil
        recentEditRange = nil
        document = ""
        textAfterCaretUTF16Count = 0
        documentGeneration &+= 1
        invalidate()
    }

    private mutating func beginDictation(regionStart: Int? = nil) {
        if dictation != nil {
            dictation?.phase = .receiving
            return
        }
        if textAfterCaretUTF16Count > 0 {
            document = textBeforeCaret
            textAfterCaretUTF16Count = 0
            documentGeneration &+= 1
        }
        dictationCounter &+= 1
        dictation = DictationSession(id: dictationCounter, phase: .receiving,
                                     regionStart: regionStart ?? document.utf16.count)
        invalidate()
    }

    /// Closing changes document identity so every session-era position fails
    /// closed and the view re-reads the document.
    private mutating func endDictation() {
        guard dictation != nil else { return }
        dictation = nil
        documentGeneration &+= 1
        generation &+= 1
    }

    private mutating func invalidate() {
        guard eligibleUTF16Count > 0 else { return }
        eligibleUTF16Count = 0
        generation &+= 1
    }

    private mutating func boundDocument() {
        if document.utf16.count > 4096 {
            let suffix = Self.suffix(document, maxUTF16: 2048)
            guard textAfterCaretUTF16Count <= suffix.utf16.count else {
                resetDocument()
                return
            }
            document = suffix
            generation &+= 1
            documentGeneration &+= 1
            dictation = nil
            recentEditRange = nil
        }
        let bounded = Self.suffix(document, maxUTF16: min(128, eligibleUTF16Count)).utf16.count
        if bounded != eligibleUTF16Count { generation &+= 1 }
        eligibleUTF16Count = bounded
    }

    private static func suffix(_ text: String, maxUTF16: Int) -> String {
        var start = text.endIndex
        var count = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            let units = text[previous..<start].utf16.count
            guard count + units <= maxUTF16 else { break }
            start = previous
            count += units
        }
        return String(text[start...])
    }

    func replacement(in range: NSRange, with text: String, generation expected: UInt64) -> Replacement? {
        guard textAfterCaretUTF16Count == 0, expected == generation, eligibleUTF16Count > 0,
              let indices = Self.range(range, in: document) else { return nil }
        let erased = String(document[indices.lowerBound...])
        let replay = text + document[indices.upperBound...]
        guard range.location >= document.utf16.count - eligibleUTF16Count,
              erased.count + replay.count <= 64,
              // Remote editors disagree on scalar-vs-grapheme deletion.
              // Only rewrite a suffix where both counts agree. Inserting
              // complex graphemes is fine; erasing them is not portable.
              erased.allSatisfy({ $0.unicodeScalars.count == 1 }),
              Self.isPrintable(erased), Self.isPrintable(replay) else { return nil }
        var payload = Data(repeating: 0x7F, count: erased.count)
        payload.append(contentsOf: replay.utf8)
        let updated = String(document[..<indices.lowerBound]) + replay
        return Replacement(payload: payload, document: updated,
                           replayRange: NSRange(location: range.location, length: replay.utf16.count),
                           eligibleUTF16Count: eligibleUTF16Count - erased.utf16.count + replay.utf16.count,
                           generation: generation, documentGeneration: documentGeneration, dictationID: nil)
    }

    /// Dictation may only erase bytes it sent since the session opened.
    func dictationReplacement(in range: NSRange, with text: String, session id: UInt64) -> Replacement? {
        guard textAfterCaretUTF16Count == 0, let dictation, dictation.id == id,
              range.location >= dictation.regionStart,
              let indices = Self.range(range, in: document) else { return nil }
        let erased = String(document[indices.lowerBound...])
        let replay = text + document[indices.upperBound...]
        var payload = Data(repeating: 0x7F, count: erased.count)
        payload.append(contentsOf: replay.replacingOccurrences(of: "\n", with: "\r").utf8)
        let updated = String(document[..<indices.lowerBound]) + replay
        return Replacement(payload: payload, document: updated,
                           replayRange: NSRange(location: range.location, length: replay.utf16.count),
                           eligibleUTF16Count: 0,
                           generation: generation, documentGeneration: documentGeneration, dictationID: id)
    }

    @discardableResult
    mutating func commit(_ replacement: Replacement) -> Bool {
        guard replacement.generation == generation,
              replacement.documentGeneration == documentGeneration,
              replacement.dictationID == nil || replacement.dictationID == dictation?.id else { return false }
        document = replacement.document
        textAfterCaretUTF16Count = 0
        documentGeneration &+= 1
        eligibleUTF16Count = replacement.eligibleUTF16Count
        generation &+= 1
        recentEditRange = replacement.replayRange
        // A non-dictation authority rewrote the document.
        if replacement.dictationID == nil { endDictation() }
        boundDocument()
        return true
    }

    static func keyboardExtensionInput(_ text: String, allowsText: Bool) -> (data: Data, mutation: Mutation)? {
        // UIKit also sends LF for Return. Keep its usual newline handling.
        if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0.value != 0x0A }) {
            return (Data(text.utf8), .reset)
        }
        guard allowsText, text.count > 1 || text.utf16.count > 1 else { return nil }
        let normalized = text.precomposedStringWithCanonicalMapping
        let bytes = Data(normalized.replacingOccurrences(of: "\n", with: "\r").utf8)
        // A keyboard's correction walk steps in UTF-16 units and would land inside
        // wider characters, so forget the line and let the next walk stop after them.
        guard isPrintable(normalized), normalized.allSatisfy({ $0.utf16.count == 1 }) else {
            return (bytes, .reset)
        }
        return (bytes, .text(normalized, eligible: false))
    }

    /// A keyboard extension deletes a selection ending at the caret, as EFKey
    /// does one or two characters at a time while correcting. That is the same
    /// as one backspace per character.
    func keyboardExtensionDeletionCount(_ range: NSRange) -> Int? {
        guard range.length > 0, let indices = Self.range(range, in: document),
              NSMaxRange(range) == caret else { return nil }
        return document[indices].count
    }
}
