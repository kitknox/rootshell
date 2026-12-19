#!/usr/bin/env python3
"""Exercise Catalyst hardware edits with a deterministic main queue."""
from pathlib import Path
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
terminal = root / "rootshell/UI/Terminal"
keyboard = (terminal / "TerminalView+Keyboard.swift").read_text()
view = (terminal / "TerminalView.swift").read_text()
writing = (terminal / "TerminalView+WritingAssistance.swift").read_text()
text_input = (terminal / "TerminalView+TextInput.swift").read_text()
context = root / "rootshell/Core/Terminal/TerminalCorrectionContext.swift"


def member(file, signature, indent=4):
    start = file.index(" " * indent + signature)
    end = "\n" + " " * indent + "}"
    return file[start:file.index(end, start) + len(end)] + "\n"


# Use the real edit, generation checks, delegate handoff and requery logic.
source = r'''
import Foundation

final class DispatchQueue {
    static let main = DispatchQueue()
    var jobs: [() -> Void] = []
    func async(_ execute: @escaping () -> Void) { jobs.append(execute) }
    func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) { jobs.append { execute.perform() } }
    func drain() {
        let pending = jobs
        jobs.removeAll()
        pending.forEach { $0() }
    }
}
enum Ghostty { static var isSecureDrawProhibitedAtomic = false }
final class Delegate {
    var events: [String] = []
    var onWillChange: (() -> Void)?
    func textWillChange(_ view: View) {
        events.append("will \(view.correctionContext.document)")
        onWillChange?()
    }
    func selectionWillChange(_ view: View) { events.append("select \(view.correctionContext.caret)") }
    func selectionDidChange(_ view: View) { events.append("selected \(view.correctionContext.caret)") }
    func textDidChange(_ view: View) { events.append("did \(view.correctionContext.document)") }
}
struct Prediction {
    func apply(_ mutation: TerminalCorrectionContext.Mutation, attributed: Bool) {}
}
struct Accessory { let usesTouchKeyboard = false }
final class View {
    let touchPredictionContext = Prediction()
    let touchKeyboardInputDepth = 0
    var keyboardAccessoryController: Accessory?
    var writingAssistanceSelection: Int?
    var keyboardExtensionSelection: Int?
    var correctionContext = TerminalCorrectionContext()
    var isFirstResponder = true
    var window: Bool? = true
    var markedTextString: String?
    var hasActiveKoreanComposition = false
    var writingAssistanceRequeryDeferred = false
    var hasLiveDictationSignal = false
    var dictationSettleDeadline: Double?
    func settleDictationSession() { mutateInputDocument(.dictationSettling) }
    func endDictationSession() { mutateInputDocument(.dictationEnded) }
    var writingAssistanceRequeryPending = false
    var writes: [String] = []
    init() { inputDelegate = Delegate() }
    func type(_ text: String, valid: () -> Bool = { true }) {
        mutateInputDocument(.dictationEnded)
        mutateInputDocument(.invalidate)
        mutateHardwareText(text) {
            guard valid() else { return }
            mutateInputDocument(text == "\u{7f}" ? .backspace(eligible: false) : .text(text, eligible: false))
            writes.append(text)
        }
    }
'''
source += member(view, "var inputDelegate:", 8).replace("(any UITextInputDelegate)?", "Delegate?")
source += next(line for line in view.splitlines() if "var pendingHardwareTextChange:" in line) + "\n"
source += member(view, "func notifyInputDelegateOfExternalChange(", 8)
source += member(writing, "func requestWritingAssistanceRequery(")
source += "@discardableResult\n" + member(writing, "func mutateInputDocument(")
source += member(keyboard, "private func mutateHardwareText(")
source += member(keyboard, "func finishHardwareTextChange(")
source += member(text_input, "func syncDictationSessionWithSignals(")
source += r'''
}
let queue = DispatchQueue.main
let view = View()
let keys = Array(repeating: ["a", "b", "b", "1"], count: 60).flatMap { $0 }
for key in keys { view.type(key) }
precondition(view.writes == keys && view.correctionContext.document == keys.joined())
precondition(view.inputDelegate!.events == ["will ", "select 0"] && queue.jobs.count == 1)
queue.drain()
precondition(view.inputDelegate!.events == ["will ", "select 0", "selected 240", "did " + keys.joined()])

// A will-change callback can release a held key before the repeat sends.
var held = true
let repeating = View()
repeating.inputDelegate!.onWillChange = { held = false }
repeating.type("x", valid: { held })
queue.drain()
precondition(repeating.writes.isEmpty && repeating.correctionContext.document.isEmpty)
precondition(repeating.inputDelegate!.events == ["will ", "select 0", "selected 0", "did "])

// Truncation still clears stale positions, without scheduling a second requery.
let long = View()
let prefix = String(repeating: "x", count: 4096)
long.mutateInputDocument(.legacyDocument(prefix), requery: false)
let generation = long.correctionContext.documentGeneration
long.type("a")
long.type("b")
precondition(long.correctionContext.documentGeneration != generation)
precondition(!long.writingAssistanceRequeryPending && queue.jobs.count == 1)
queue.drain()
precondition(long.inputDelegate!.events == ["will " + prefix, "select 4096", "selected 2049",
                                          "did " + String(prefix.prefix(2047)) + "ab"])

// A handoff completes the original pair. Its cancelled timer cannot close a new edit.
let handoff = View()
let original = handoff.inputDelegate!
handoff.type("a")
handoff.inputDelegate = Delegate()
let firstEdit = ["will ", "select 0", "selected 1", "did a"]
precondition(original.events == firstEdit && handoff.inputDelegate!.events.isEmpty)
handoff.type("b")
queue.jobs.removeFirst()()
precondition(handoff.inputDelegate!.events == ["will a", "select 1"])
queue.drain()
precondition(handoff.inputDelegate!.events == ["will a", "select 1", "selected 2", "did ab"])

let nested = View()
let previous = nested.inputDelegate!
previous.onWillChange = { nested.inputDelegate = Delegate() }
nested.type("a")
precondition(previous.events == firstEdit && nested.inputDelegate!.events.isEmpty && queue.jobs.isEmpty)

let deleting = View()
deleting.type("a")
deleting.type("\u{7f}")
precondition(deleting.inputDelegate!.events == firstEdit + ["will a", "select 1", "selected 0", "did "])
precondition(deleting.writingAssistanceRequeryPending)
deleting.type("a")
queue.drain()
precondition(deleting.inputDelegate!.events.count == 12 && !deleting.writingAssistanceRequeryPending)

// Resignation resets the document. Dictation and deletion also end a burst.
for boundary: TerminalCorrectionContext.Mutation in [.reset, .dictationBegan, .backspace(eligible: false)] {
    let terminal = View()
    terminal.type("a")
    terminal.mutateInputDocument(boundary, requery: false)
    precondition(terminal.inputDelegate!.events == firstEdit)
    queue.drain()
    precondition(terminal.inputDelegate!.events == firstEdit)
}
let composing = View()
composing.type("a")
composing.syncDictationSessionWithSignals()
precondition(composing.inputDelegate!.events == firstEdit)
composing.markedTextString = "に"
composing.type("b")
composing.markedTextString = nil
composing.type("\u{7f}")
precondition(composing.inputDelegate!.events.count == 12)
queue.drain()
let korean = View()
korean.hasActiveKoreanComposition = true
korean.type("a")
precondition(korean.inputDelegate!.events == firstEdit && queue.jobs.isEmpty)
let dictating = View()
dictating.type("a")
dictating.hasLiveDictationSignal = true
dictating.syncDictationSessionWithSignals()
precondition(dictating.inputDelegate!.events == firstEdit && dictating.correctionContext.isReceivingDictation)
dictating.type("b")
queue.drain()
precondition(dictating.inputDelegate!.events.count == 8)
let pending = View()
pending.type("a")
let locked = View()
Ghostty.isSecureDrawProhibitedAtomic = true
queue.drain()
precondition(pending.inputDelegate!.events == ["will ", "select 0"] && pending.writingAssistanceRequeryDeferred)
locked.type("c")
precondition(locked.writes == ["c"] && locked.inputDelegate!.events.isEmpty && locked.writingAssistanceRequeryDeferred)
print("Hardware writes, delegate order, cancellation, truncation, session changes and secure draw passed")
'''
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "main.swift"
    swift.write_text(source)
    exe = Path(directory) / "test"
    subprocess.run(["xcrun", "swiftc", "-target", f"{platform.machine()}-apple-ios18.0-macabi",
                    str(context), str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
