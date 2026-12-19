#!/usr/bin/env python3
"""Exercise the launch command builder without starting the app or loading user settings."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell/App/AppCommands.swift"
commands = app.read_text()
builder = commands[commands.index("struct AppCommands: Commands"):commands.index("// MARK: - File Commands")]

# SwiftUI evaluates the commands before a window exists. Count the groups created
# by the real builder without dispatching actions through UIKit.
source = """
import SwiftUI

@MainActor final class MenuShortcutState: ObservableObject {
    static let shared = MenuShortcutState()
    @Published var shortcuts: [String: KeyboardShortcut]?
}

struct CommandProbe: Commands {
    @MainActor static var count = 0
    @MainActor init(shortcutState: MenuShortcutState) { Self.count += 1 }
    var body: some Commands { EmptyCommands() }
}

typealias FileCommands = CommandProbe
typealias EditCommands = CommandProbe
typealias AppViewCommands = CommandProbe
typealias TerminalCommands = CommandProbe
typealias ShellCommands = CommandProbe
typealias WindowCommands = CommandProbe
""" + builder + """
@MainActor func check(_ shortcuts: [String: KeyboardShortcut]?, expected: Int) {
    MenuShortcutState.shared.shortcuts = shortcuts
    CommandProbe.count = 0
    _ = AppCommands().body
    precondition(CommandProbe.count == expected)
}

check(nil, expected: 0)                             // Waiting for protected data
check([:], expected: 6)                            // No bindings configured
check(["newTab": KeyboardShortcut("t")], expected: 6)
check([:], expected: 6)                            // Recording a shortcut
check(["newTab": KeyboardShortcut("y")], expected: 6)
"""

with tempfile.TemporaryDirectory() as directory:
    script = Path(directory) / "main.swift"
    script.write_text(source)
    executable = script.with_suffix("")
    subprocess.run(["swiftc", "-swift-version", "6", str(script), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
