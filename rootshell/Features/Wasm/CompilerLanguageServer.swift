#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os

/// A diagnostics-only LSP server for languages whose full upstream server
/// cannot run as a WASI command. Run the installed frontend on unsaved text.
nonisolated enum CompilerLanguageServer {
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
        switch tool {
        case .llvm:
            let cpp = !path.hasSuffix(".c") && !path.hasSuffix(".h")
            argv = [cpp ? "clang++" : "clang", "-fsyntax-only", path]
        case .swift: argv = ["swiftc", "-typecheck", path]
        case .rust: argv = ["rustc", "--crate-type=lib", "--emit=metadata", path]
        case .go: argv = ["go", "check", path]
        case .python: argv = ["python-check", path]
        default: throw ToolError("No compiler for document")
        }
        let plan = try CompilerPlan(tool, argv, workspace)
        defer { plan.clean() }
        let output = OSAllocatedUnfairLock(initialState: Data())
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let collect: @Sendable (Data) -> Void = { data in output.withLock { $0.append(data) } }
        let io = ShellCommandIO(stdin: nil, stdout: collect, stderr: collect,
                                isCancelled: { connection.closed || cancelled.withLock { $0 } })
        func invoke(_ step: [String]) async throws -> Int32 {
            try await withTaskCancellationHandler {
                try await WasmToolHost.shared.run(tool, step, workspace, Data(), false, io, overlay: [path: source])
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
        }
        var status = try await invoke(plan.steps[0])
        try Task.checkCancellation()
        let lines = source.components(separatedBy: "\n")
        var log = output.withLock { String(decoding: $0, as: UTF8.self) }
        if tool == .swift && status != 0 {
            // Swift stops semantic analysis when the target lacks a framework.
            // Ask the real parser for syntax diagnostics, leaving CLI failures intact.
            let frameworks = ["SwiftUI", "UIKit", "AppKit", "WatchKit", "Combine", "CoreData", "SwiftData",
                              "CoreGraphics", "CoreLocation", "AVFoundation", "MapKit", "Metal", "Photos",
                              "CloudKit", "StoreKit", "WidgetKit", "SwiftCharts", "Charts", "WebKit",
                              "Security", "CryptoKit", "OSLog", "Darwin", "Network", "Dispatch", "CoreML"]
            if let framework = frameworks.first(where: { log.contains("no such module '\($0)'") }) {
                let row = lines.firstIndex(where: { $0.contains("import " + framework) }).map { $0 + 1 } ?? 1
                let parse = try CompilerPlan(.swift, ["swiftc", "-parse", path], workspace)
                defer { parse.clean() }
                output.withLock { $0.removeAll(keepingCapacity: true) }
                status = try await invoke(parse.steps[0])
                try Task.checkCancellation()
                log = "\(path):\(row):1: warning: Syntax only. \(framework) requires an Apple SDK for type checking.\n"
                    + output.withLock { String(decoding: $0, as: UTF8.self) }
            }
        }
        var result = [[String: Any]]()
        var siblingDiagnostic = false
        for line in log.split(separator: "\n") {
            let fields = line.split(separator: ":", maxSplits: 3)
            guard fields.count == 4, let row = Int(fields[1]), row > 0, let column = Int(fields[2]) else { continue }
            guard fields[0] == path || fields[0] == "/" + path else {
                if tool == .go && fields[0].hasSuffix(".go") { siblingDiagnostic = true }
                continue
            }
            guard row <= lines.count else { continue }
            let text = lines[row - 1]
            let offset = max(0, column - 1)
            let prefix = tool == .python ? String(text.unicodeScalars.prefix(offset)) :
                String(decoding: text.utf8.prefix(offset), as: UTF8.self)
            let start = ["line": row - 1, "character": prefix.utf16.count]
            let end = ["line": row - 1, "character": min(text.utf16.count, prefix.utf16.count + 1)]
            let message = fields[3].trimmingCharacters(in: .whitespaces)
            result.append(["range": ["start": start, "end": end], "message": message,
                           "source": argv[0], "severity": message.hasPrefix("warning:") ? 2 : 1])
        }
        if result.isEmpty && status != 0 && !siblingDiagnostic {
            throw ToolError("Compiler could not check this buffer (status \(status))")
        }
        return result
    }
}
#endif
