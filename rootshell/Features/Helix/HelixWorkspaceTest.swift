#if DEBUG && ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os

/// Opt-in end-to-end check for the embedded editor, including the physical
/// device's sandbox. Only the newly created project receives a trust decision.
@MainActor
enum HelixWorkspaceTest {
    static func run() async {
        let fm = FileManager.default
        let root = URL.documentsDirectory.appending(path: "helix-test-\(UUID())", directoryHint: .isDirectory)
        let log = URL.cachesDirectory.appending(path: "helix-workspace-test.log")
        let trust = URL.documentsDirectory.appending(path: ".local/share/helix/trusted_workspaces")
        var lines = ""
        func report(_ line: String) {
            lines += line + "\n"
            try? lines.write(to: log, atomically: true, encoding: .utf8)
        }
        func saved() -> Bool {
            guard let data = try? String(contentsOf: trust, encoding: .utf8) else { return false }
            return data.split(separator: "\n").contains { $0.split(separator: "/").last == Substring(root.lastPathComponent) }
        }
        let screen = OSAllocatedUnfairLock(initialState: Data())
        let exited = OSAllocatedUnfairLock(initialState: false)
        func text() -> String {
            let bytes = screen.withLock { $0 }
            return String(decoding: bytes, as: UTF8.self)
                .replacingOccurrences(of: #"\x1b\[[0-9;?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
        }
        func wait(_ seconds: Int, for condition: () -> Bool) async -> Bool {
            for _ in 0..<(seconds * 5) {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return condition()
        }
        var editor: HelixCommand?
        func start(_ name: String) {
            screen.withLock { $0.removeAll() }
            exited.withLock { $0 = false }
            let config = HelixLaunchConfig(args: ["hx", "-w", root.path, root.appending(path: name).path],
                                           workingDirectory: root.path)
            editor = HelixCommand(config: config, cols: 128, rows: 32, onOutput: { data in
                screen.withLock { if $0.count < 512 * 1024 { $0.append(data) } }
            }, onComplete: { exited.withLock { $0 = true } })
            editor?.start()
        }
        func send(_ keys: String) { editor?.sendInput(Data(keys.utf8)) }
        func close() async {
            guard let editor, !exited.withLock({ $0 }) else { return }
            send(":qa!\r")
            if !(await wait(4, for: { exited.withLock { $0 } })) { editor.cancel() }
        }
        report("Started")
        let completion = CompletionProvider()
        #if CHINA_BUILD
        for name in ["merry", "vpn"] {
            if completion.getMatches(line: name, cursorPosition: name.count).contains(name) {
                report("FAIL unexpected China shell command \(name)")
            }
        }
        #endif
        for (prefix, match) in [("toolch", "toolchain"), ("toolchain ins", "install"),
                                ("toolchain install g", "go"), ("tsc", "tsc"), ("go ch", "check")] {
            if !completion.getMatches(line: prefix, cursorPosition: prefix.count).contains(match) {
                report("FAIL no completion for \(prefix)")
            }
        }
        report("Checked shell completions")
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            try fm.createDirectory(at: root.appending(path: ".helix"), withIntermediateDirectories: false)
            try "package main\nvar sample = missingName\n".write(to: root.appending(path: "main.go"), atomically: true, encoding: .utf8)
            try "const value: number = false;\n".write(to: root.appending(path: "test.ts"), atomically: true, encoding: .utf8)
            let testEditor = ProcessInfo.processInfo.environment["ROOTSHELL_TEST_EDITOR"] == "1"
            if testEditor {
                try "const x = ;\n".write(to: root.appending(path: "main.zig"), atomically: true, encoding: .utf8)
                try "a = ]\n".write(to: root.appending(path: "test.toml"), atomically: true, encoding: .utf8)
            }
            start(testEditor ? "main.zig" : "main.go")
            guard await wait(8, for: { text().contains("Trust this workspace") }) else { throw ToolError("Missing trust prompt") }
            send("\r")
            try await Task.sleep(for: .milliseconds(450))
            send(":workspace-trust\r")
            guard await wait(5, for: saved) else { throw ToolError("Decision missing from shell home") }
            report("Trust saved")
            let first = testEditor ? "expected expression" : "undefined: missingName"
            let name = testEditor ? "main.zig" : "main.go"
            guard await wait(30, for: { text().contains(first) }) else { throw ToolError("Missing \(name) diagnostic") }
            guard EditorServices.report.contains("\(name) · 1 diagnostics") else {
                throw ToolError("\(name) missing in toolchain servers")
            }
            report("\(name) diagnostic visible and reported")
            await close()
            start(testEditor ? "test.toml" : "test.ts")
            let second = testEditor ? "invalid value" : "not assignable"
            guard await wait(30, for: { text().contains(second) || text().contains("Trust this workspace") }),
                  !text().contains("Trust this workspace") else { throw ToolError("Second diagnostic missing or trust lost") }
            report("Reopened without a trust prompt and displayed the second diagnostic")
        } catch {
            report("FAIL \(error.localizedDescription)")
            report(EditorServices.report)
        }
        if saved(), !exited.withLock({ $0 }) {
            send(":workspace-untrust\r")
            if !(await wait(4, for: { !saved() })) { report("FAIL could not revoke test workspace") }
        }
        await close()
        try? fm.removeItem(at: root)
        if !lines.contains("FAIL") && !saved() { report("PASS") }
    }
}
#endif
