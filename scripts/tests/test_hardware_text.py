#!/usr/bin/env python3
"""Exercise the Mac terminal's hardware edits with a deterministic main queue."""
from pathlib import Path
import platform
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
terminal = root / "rootshell/UI/Terminal"
keyboard = (terminal / "TerminalView+Keyboard.swift").read_text()
view = (terminal / "TerminalView.swift").read_text()
context = root / "rootshell/Core/Terminal/TerminalCorrectionContext.swift"

# Use the same document, scheduling and delegate callbacks as the view.
source = r'''
import Foundation

final class DispatchQueue {
    static let main = DispatchQueue()
    var jobs: [() -> Void] = []
    func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) { jobs.append(execute) }
    func drain() {
        let pending = jobs
        jobs.removeAll()
        pending.forEach { $0() }
    }
}
enum Ghostty { static var isSecureDrawProhibitedAtomic = false }
final class Delegate {
    var events: [String] = []
    func textWillChange(_ view: View) { events.append("will") }
    func selectionWillChange(_ view: View) { events.append("select") }
    func selectionDidChange(_ view: View) { events.append("selected") }
    func textDidChange(_ view: View) { events.append(view.correctionContext.document) }
}
final class View {
    var inputDelegate: Delegate? = Delegate()
    var correctionContext = TerminalCorrectionContext()
    var isFirstResponder = true
    var window: Bool? = true
    var markedTextString: String?
    var hasActiveKoreanComposition = false
    var writingAssistanceRequeryDeferred = false
    var writes: [String] = []
    func type(_ text: String) {
        mutateHardwareText(text) {
            correctionContext.apply(.text(text, eligible: false))
            writes.append(text)
        }
    }
'''
source += next(line for line in view.splitlines() if "var pendingHardwareTextRequery:" in line) + "\n"
start = view.index("        func notifyInputDelegateOfExternalChange(")
source += view[start:view.index("\n        }", start) + len("\n        }")] + "\n"
source += keyboard[keyboard.index("    private func mutateHardwareText("):keyboard.index("    func startKeyRepeat(")]
source += r'''
}
let queue = DispatchQueue.main
let view = View()
let keys = Array(repeating: ["a", "b", "b", "1"], count: 60).flatMap { $0 }
keys.forEach(view.type)
precondition(view.writes == keys && view.correctionContext.document == keys.joined())
precondition(view.inputDelegate!.events.isEmpty && queue.jobs.count == 1)
queue.drain()
precondition(view.inputDelegate!.events == ["will", "select", "selected", keys.joined()])

// A pending refresh must never interact with a different input session.
let boundaries: [(View) -> Void] = [
    { $0.isFirstResponder = false }, { $0.window = nil }, { $0.inputDelegate = Delegate() },
    { $0.markedTextString = "に" }, { $0.hasActiveKoreanComposition = true },
    { $0.correctionContext.apply(.dictationBegan) }, { $0.correctionContext.apply(.reset) }
]
for change in boundaries {
    let terminal = View()
    let original = terminal.inputDelegate!
    terminal.type("a")
    change(terminal)
    queue.drain()
    precondition(original.events.isEmpty && terminal.inputDelegate!.events.isEmpty)
}

// A new document can schedule a refresh before the stale one drains.
let reset = View()
reset.type("a")
reset.correctionContext.apply(.reset)
reset.type("b")
queue.drain()
precondition(reset.inputDelegate!.events == ["will", "select", "selected", "b"])

let composing = View()
composing.markedTextString = "に"
composing.type("a")
composing.markedTextString = nil
composing.type("\u{7f}")
precondition(queue.jobs.isEmpty && composing.inputDelegate!.events.count == 8)
let locked = View()
locked.type("c")
Ghostty.isSecureDrawProhibitedAtomic = true
queue.drain()
precondition(locked.writes == ["c"] && locked.inputDelegate!.events.isEmpty && locked.writingAssistanceRequeryDeferred)
print("Hardware writes, delegate batching, focus, composition, document reset and secure draw passed")
'''
with tempfile.TemporaryDirectory() as directory:
    swift = Path(directory) / "main.swift"
    swift.write_text(source)
    exe = Path(directory) / "test"
    subprocess.run(["xcrun", "swiftc", "-target", f"{platform.machine()}-apple-ios18.0-macabi",
                    str(context), str(swift), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
