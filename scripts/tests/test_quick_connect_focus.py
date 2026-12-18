#!/usr/bin/env python3
"""Exercise Quick Connect's responder scheduling with a deterministic main queue."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
field = (root / "rootshell/Features/QuickConnect/Views/QuickConnectField.swift").read_text()
source = """
enum DispatchQueue {
    static let main = Queue()
    final class Queue {
        var jobs: [() -> Void] = []
        func async(_ job: @escaping () -> Void) { jobs.append(job) }
        func drain() {
            let pending = jobs
            jobs.removeAll()
            pending.forEach { $0() }
        }
    }
}
enum Ghostty { static var isSecureDrawProhibitedAtomic = false }
class Responder { func didMoveToWindow() {} }
final class Field: Responder {
    var window: Bool? = true
    var isFirstResponder = true
    var changes = 0
    func resignFirstResponder() -> Bool { changes += 1; isFirstResponder = false; return true }
    func becomeFirstResponder() -> Bool { changes += 1; isFirstResponder = true; return true }
"""
source += field[field.index("    private var pendingInputViewReload"):field.index("    override init")]
source += field[field.index("    override func didMoveToWindow"):field.index("    /// `reloadInputViews()")]
source += """
}
let field = Field()
let queue = DispatchQueue.main

// Leaving SSH during updateUIView must never synchronously resign.
field.setFocusRequested(false)
field.setFocusRequested(false)
precondition(field.changes == 0 && queue.jobs.count == 1)
queue.drain()
precondition(!field.isFirstResponder && field.changes == 1)

// A tab switch can supersede either pending transition.
field.setFocusRequested(true)
field.setFocusRequested(false)
queue.drain()
precondition(field.changes == 1)
field.setFocusRequested(true)
field.window = nil
field.didMoveToWindow()
queue.drain()
precondition(field.changes == 1)
field.window = true
field.didMoveToWindow()
queue.drain()
precondition(field.isFirstResponder && field.changes == 2)
field.setFocusRequested(false)
field.setFocusRequested(true)
queue.drain()
precondition(field.changes == 2)
"""
with tempfile.TemporaryDirectory() as directory:
    test = Path(directory) / "main.swift"
    test.write_text(source)
    subprocess.run(["swift", "-module-cache-path", directory, str(test)], check=True)
