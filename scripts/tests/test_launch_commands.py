#!/usr/bin/env python3
"""Exercise the launch command builder without starting the app or loading user settings."""
from pathlib import Path
import re
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell/App/AppCommands.swift"
commands = app.read_text()
builder = commands[commands.index("struct AppCommands: Commands"):commands.index("// MARK: - File Commands")]

# Native macOS takes the non-Catalyst path. Compile a second copy with simulated
# Catalyst availability so one host can exercise both sides of each OS check.
catalyst = builder.replace("struct AppCommands:", "struct CatalystCommands:")
catalyst = catalyst.replace("#if targetEnvironment(macCatalyst)", "#if true")
catalyst = re.sub(r"#available\(macCatalyst (\d+)\.0,[^)]*\)", r"CommandProbe.version >= \1", catalyst)

source = """
import SwiftUI

@MainActor final class LaunchReadiness {
    static let shared = LaunchReadiness()
    var isReady = false
}

@MainActor final class MenuShortcutState: ObservableObject {
    static let shared = MenuShortcutState()
    @Published var shortcuts: [String: KeyboardShortcut] = [:]
}

struct CommandProbe: Commands {
    @MainActor static var version = 0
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
""" + builder + catalyst + r"""
@MainActor func check(_ version: Int, expected: Int) {
    CommandProbe.version = version
    CommandProbe.count = 0
    _ = CatalystCommands().body
    precondition(CommandProbe.count == expected, "Unexpected group count for Catalyst \(version)")

    CommandProbe.count = 0
    _ = AppCommands().body
    precondition(CommandProbe.count == 6, "Non-Catalyst commands must not wait for launch")
}

check(18, expected: 0)  // UIKit alone builds the menus
check(26, expected: 6)
check(27, expected: 0)

LaunchReadiness.shared.isReady = true
check(18, expected: 0)
check(26, expected: 6)
check(27, expected: 6)  // No bindings configured
MenuShortcutState.shared.shortcuts = ["newTab": KeyboardShortcut("t")]
check(27, expected: 6)
MenuShortcutState.shared.shortcuts = [:]  // Recording a shortcut
check(27, expected: 6)
MenuShortcutState.shared.shortcuts = ["newTab": KeyboardShortcut("y")]
check(27, expected: 6)
"""

with tempfile.TemporaryDirectory() as directory:
    script = Path(directory) / "main.swift"
    script.write_text(source)
    executable = script.with_suffix("")
    subprocess.run(["swiftc", "-swift-version", "6", str(script), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
