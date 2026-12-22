#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os

/// A diagnostics-only LSP server for languages whose full upstream server
/// cannot run as a WASI command. Run the installed frontend on unsaved text.
nonisolated enum CompilerLanguageServer {
    /// One check at a time across all editors. A compiler can use over 1 GB.
    private actor Gate {
        private var busy = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func enter() async {
            if busy { await withCheckedContinuation { waiting.append($0) } }
            busy = true
        }

        func leave() {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
    }
    private static let gate = Gate()

    static func serve(_ tool: WasmTool, _ workspace: URL, _ pipe: EditorConnection) {
        DispatchQueue.global(qos: .userInitiated).async {
            var frames = LSPFrames()
            var jobs: [String: Task<Void, Never>] = [:]
            let writes = DispatchQueue(label: "rootshell.editor.responses")
            defer {
                jobs.values.forEach { $0.cancel() }
                writes.async { pipe.finish() }
            }
            @Sendable func send(_ object: [String: Any]) {
                guard let data = try? LSPFrames.encode(object) else { return }
                writes.async { pipe.write(data) }
            }
            do {
                while let chunk = pipe.read() {
                    for message in try frames.append(chunk) {
                        guard let method = message["method"] as? String else { continue }
                        if method == "exit" { return }
                        if let id = message["id"] {
                            var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
                            if method == "initialize" { pipe.status("initialized") }
                            switch method {
                            case "initialize":
                                response["result"] = ["capabilities": ["textDocumentSync": 1, "positionEncoding": "utf-16"]]
                            case "shutdown": response["result"] = NSNull()
                            default: response["error"] = ["code": -32601, "message": "Diagnostics only"]
                            }
                            send(response)
                            continue
                        }
                        guard let params = message["params"] as? [String: Any],
                              let document = params["textDocument"] as? [String: Any],
                              let uri = document["uri"] as? String else { continue }
                        if method == "textDocument/didClose" {
                            jobs.removeValue(forKey: uri)?.cancel()
                            continue
                        }
                        guard method == "textDocument/didChange" || method == "textDocument/didOpen",
                              let url = URL(string: uri), url.isFileURL,
                              let source = document["text"] as? String ??
                                (params["contentChanges"] as? [[String: Any]])?.last?["text"] as? String else { continue }
                        guard let path = WasmPathSandbox(root: workspace, cwd: workspace).virtualPath(for: url) else {
                            pipe.status("File outside project root", file: url.lastPathComponent)
                            send(["jsonrpc": "2.0", "method": "window/showMessage",
                                  "params": ["type": 1, "message": "Open Helix from the file’s project directory"]])
                            continue
                        }
                        pipe.status("checking", file: url.lastPathComponent)
                        let version = document["version"] as? Int ?? 0
                        jobs[uri]?.cancel()
                        jobs[uri] = Task {
                            do {
                                try await Task.sleep(for: .milliseconds(350))
                                await gate.enter()
                                defer { Task { await gate.leave() } }
                                try Task.checkCancellation()
                                let diagnostics = try await check(tool, workspace, String(path.dropFirst()), source, pipe)
                                try Task.checkCancellation()
                                pipe.status("\(diagnostics.count) diagnostics", file: url.lastPathComponent)
                                let body: [String: Any] = ["uri": uri, "version": version, "diagnostics": diagnostics]
                                send(["jsonrpc": "2.0", "method": "textDocument/publishDiagnostics", "params": body])
                            } catch {
                                if !Task.isCancelled {
                                    pipe.status(error.localizedDescription, file: url.lastPathComponent)
                                    send(["jsonrpc": "2.0", "method": "window/showMessage",
                                          "params": ["type": 1, "message": error.localizedDescription]])
                                }
                            }
                        }
                    }
                }
            } catch { return }
        }
    }

    static func check(_ tool: WasmTool, _ workspace: URL, _ path: String, _ source: String,
                      _ connection: EditorConnection) async throws -> [[String: Any]] {
        let argv: [String]
        var module: SwiftModule?
        switch tool {
        case .llvm:
            let cpp = !path.hasSuffix(".c") && !path.hasSuffix(".h")
            argv = [cpp ? "clang++" : "clang", "-fsyntax-only", path]
        case .swift:
            argv = ["swiftc"]
            module = SwiftModule(workspace: workspace, path: path)
        case .rust: argv = ["rustc"]
        case .go: argv = ["go", "check", path]
        case .python: argv = ["python-check", path]
        default: throw ToolError("No compiler for document")
        }
        let output = OSAllocatedUnfairLock(initialState: (all: Data(), stdout: Data()))
        // Stopping a compiler costs a cold start, so let a check the user typed over
        // finish unless it is slow. Closing the connection stops it at once.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let started = ContinuousClock.now
        let io = ShellCommandIO(stdin: nil,
                                stdout: { data in output.withLock { $0.all.append(data); $0.stdout.append(data) } },
                                stderr: { data in output.withLock { $0.all.append(data) } },
                                isCancelled: {
                                    connection.closed || (cancelled.withLock { $0 } && started.duration(to: .now) > .seconds(5))
                                })
        func invoke(_ argv: [String]) async throws -> Outcome {
            let plan = try CompilerPlan(tool, argv, workspace)
            defer { plan.clean() }
            output.withLock { $0 = (Data(), Data()) }
            let status = try await withTaskCancellationHandler {
                try await WasmToolHost.shared.run(tool, plan.steps[0], workspace, Data(), false, io, overlay: [path: source])
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
            try Task.checkCancellation()
            let (all, stdout) = output.withLock { $0 }
            return Outcome(status: status, log: String(decoding: all, as: UTF8.self), stdout: String(decoding: stdout, as: UTF8.self))
        }
        let lines = source.components(separatedBy: "\n")
        let file = WasmPathSandbox(root: workspace, cwd: workspace).root.appending(path: path)
        var outcome: Outcome
        if let module {
            let checked = try await typecheck(module, path, source, invoke)
            outcome = checked.outcome
            if let limit = checked.limit {
                // Without its dependencies a file is full of false errors. Report syntax only.
                outcome = try await invoke(["swiftc", "-parse", path])
                var notice = "\(path):1:1: warning: Syntax only. \(limit.reason)\n"
                if let name = limit.module, let row = lines.firstIndex(where: { SwiftModule.imports($0).contains(name) }) {
                    notice = "\(path):\(row + 1):1: warning: Syntax only. \(limit.reason)\n"
                    if !SwiftModule.isKnown(name, for: file) {
                        let column = lines[row].range(of: name).map { lines[row][..<$0.lowerBound].utf8.count + 1 } ?? 1
                        notice = "\(path):\(row + 1):\(column): error: no such module '\(name)'\n" + notice
                    }
                }
                outcome.log = notice + outcome.log
            }
        } else if tool == .rust {
            outcome = try await checkRust(RustCrate.roots(workspace: workspace, path: path), path, file, invoke)
        } else {
            outcome = try await invoke(argv)
        }
        let (status, log) = (outcome.status, outcome.log)
        var result = [[String: Any]]()
        var siblingDiagnostic = false
        for line in log.split(separator: "\n") {
            let fields = line.split(separator: ":", maxSplits: 3)
            guard fields.count == 4, let row = Int(fields[1]), row > 0, let column = Int(fields[2]) else { continue }
            guard fields[0] == path || fields[0] == "/" + path else {
                if (tool == .go && fields[0].hasSuffix(".go")) || (tool == .rust && fields[0].hasSuffix(".rs")) { siblingDiagnostic = true }
                continue
            }
            guard row <= lines.count else { continue }
            let text = lines[row - 1]
            let offset = max(0, column - 1)
            // Python and rustc count characters. The others count UTF-8 bytes.
            let prefix = tool == .python || tool == .rust ? String(text.unicodeScalars.prefix(offset)) :
                String(decoding: text.utf8.prefix(offset), as: UTF8.self)
            let start = ["line": row - 1, "character": prefix.utf16.count]
            let end = ["line": row - 1, "character": min(text.utf16.count, prefix.utf16.count + 1)]
            let message = fields[3].trimmingCharacters(in: .whitespaces)
            result.append(["range": ["start": start, "end": end], "message": message,
                           "source": argv[0], "severity": severity(message)])
        }
        if result.isEmpty && status != 0 && !siblingDiagnostic {
            throw ToolError("Compiler could not check this buffer (status \(status))")
        }
        return result
    }

    private static func severity(_ message: String) -> Int {
        if message.hasPrefix("warning:") { return 2 }
        return message.hasPrefix("note:") || message.hasPrefix("remark:") ? 3 : 1
    }

    private struct Outcome {
        var status: Int32 = 0
        var log = ""
        var stdout = ""
    }

    /// Checks the crate that contains the file. rustc lists what it read, so a file no crate
    /// declares is never mistaken for a clean one.
    private static func checkRust(_ roots: [String], _ path: String, _ file: URL,
                                  _ invoke: ([String]) async throws -> Outcome) async throws -> Outcome {
        func run(_ root: String, library: Bool, test: Bool = false) async throws -> Outcome {
            try await invoke(["rustc"] + (test ? ["--test"] : library ? ["--crate-type=lib"] : [])
                             + ["--emit=metadata,dep-info", root])
        }
        func notice(_ text: String) -> String { "\(path):1:1: warning: \(text)\n" }
        func isOwn(_ line: Substring) -> Bool { line.hasPrefix(path + ":") || line.hasPrefix("/" + path + ":") }
        var crateIsBroken = false
        for root in roots {
            // Test modules exist only in a test build.
            for test in [false, true] {
                let outcome = try await run(root, library: root.hasSuffix("lib.rs"), test: test)
                let inputs = RustCrate.inputs(outcome.stdout)
                if inputs.contains(path) || outcome.log.split(separator: "\n").contains(where: isOwn) { return outcome }
                guard inputs.isEmpty else { continue }
                // A timeout or a crash says nothing about the crate.
                guard outcome.log.contains(#/\.rs:\d+:\d+: error/#) else {
                    return Outcome(log: notice(outcome.status == 124 ? "Not checked. The compiler timed out." :
                                                "Not checked. The compiler stopped unexpectedly."))
                }
                crateIsBroken = true
                break
            }
        }

        var alone = try await run(path, library: file.lastPathComponent == "lib.rs", test: RustCrate.isTest(file))
        // Only the compiler can tell a program from a library in a loose file.
        if !RustCrate.isProgram(file), alone.log.contains("error[E0601]") { alone = try await run(path, library: true) }
        // Without the crate, only syntax errors are certain.
        if roots.isEmpty || RustCrate.inputs(alone.stdout).isEmpty { return alone }
        if crateIsBroken { return Outcome(log: notice("Not checked. Another file in this crate has errors.")) }
        alone.log = notice("This file is not part of the crate as built here, so it was checked on its own.") + alone.log
        return alone
    }

    private struct SwiftLimit {
        let reason: String
        var module: String?
    }

    /// Modules reported missing, for one workspace and one installed toolchain. The compiler
    /// stops at the first one, so remembering them saves a run each.
    private struct Missing {
        var workspace: URL?
        var installed: Date?
        var modules = Set<String>()
    }
    private static let missing = OSAllocatedUnfairLock(initialState: Missing())

    private static func typecheck(_ context: SwiftModule, _ path: String, _ source: String,
                                  _ invoke: ([String]) async throws -> Outcome) async throws -> (outcome: Outcome, limit: SwiftLimit?) {
        if context.isTooLarge { return (Outcome(), SwiftLimit(reason: "This module is too large to type check here.")) }
        func unavailable(_ name: String) -> SwiftLimit {
            SwiftLimit(reason: "\(name) is not available for type checking here.", module: name)
        }
        func ownErrors(_ log: String) -> [Substring] {
            log.split(separator: "\n").filter {
                ($0.hasPrefix(path + ":") || $0.hasPrefix("/" + path + ":")) && $0.contains(" error: ")
            }
        }
        let installed = (try? FileManager.default.attributesOfItem(atPath: WasmTool.swift.file.path))?[.modificationDate] as? Date
        var module = context
        module.omit(importing: missing.withLock {
            if $0.workspace != context.root || $0.installed != installed {
                $0 = Missing(workspace: context.root, installed: installed)
            }
            return $0.modules
        })
        func run(_ module: SwiftModule? = nil) async throws -> Outcome {
            var arguments = ["swiftc", "-typecheck", "-primary-file", path] + (module?.siblings ?? [])
            if let module, module.isPackageTarget { arguments += ["-module-name", module.name, "-package-name", module.name] }
            let outcome = try await invoke(arguments)
            // The compiler takes a single file for a script, which cannot have @main.
            guard module?.siblings.isEmpty != false,
                  outcome.log.contains("'main' attribute cannot be used in a module that contains top-level code") else { return outcome }
            return try await invoke(arguments + ["-parse-as-library"])
        }
        while true {
            let outcome = try await run(module)
            guard outcome.status != 0 else { return (outcome, nil) }
            if let match = outcome.log.firstMatch(of: #/(?m)^\/?([^:\n]+):\d+:\d+: error: no such module '([^']+)'/#) {
                let (file, name) = (String(match.1), String(match.2))
                if file == path { return (outcome, unavailable(name)) }
                missing.withLock { _ = $0.modules.insert(name) }
                let before = module.siblings.count
                module.omit(importing: [name])
                module.omit(file)
                if module.siblings.count < before { continue }
                return (outcome, unavailable(name))
            }
            if outcome.log.contains("external macro implementation type") {
                return (outcome, SwiftLimit(reason: "Macros cannot be expanded here."))
            }
            let errors = ownErrors(outcome.log)
            if !module.isPackageTarget, !module.siblings.isEmpty {
                // A loose folder may hold separate programs. Top-level code proves it. Clashing names
                // only suggest it, unless the file needs something its neighbors declare.
                let isScript = errors.contains { $0.contains("are not allowed at the top level") }
                let clashes = errors.isEmpty || errors.contains { error in
                    ["invalid redeclaration", "ambiguous", "'main' attribute"].contains(where: error.contains)
                }
                if isScript || clashes {
                    let alone = try await run()
                    if isScript || !module.siblingsExplain(ownErrors(alone.log), source: source) { return (alone, nil) }
                }
            }
            if errors.isEmpty {
                return (outcome, SwiftLimit(reason: "The compiler could not check this file with its module."))
            }
            guard !module.omitted.isEmpty else { return (outcome, nil) }
            var partial = outcome
            let (rest, dropped) = module.withoutOmissionErrors(outcome.log, in: path, source: source)
            if dropped {
                partial.log = "\(path):1:1: warning: Partly checked. Some names come from files that need modules missing here.\n" + rest
            }
            return (partial, nil)
        }
    }
}
#endif
