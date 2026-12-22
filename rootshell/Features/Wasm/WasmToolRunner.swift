#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os
import UIKit

/// Same argv and redirected byte streams for terminal, script and Merry processes.
nonisolated enum WasmToolRunner {
    static let names = Set(["toolchain"] + WasmTool.allCases.flatMap(\.commands))
    static var commands: Set<String> {
        Set(["toolchain"] + WasmTool.allCases.filter(\.installed).flatMap(\.commands))
    }

    static func handles(_ argv: [String]) -> Bool {
        guard let first = argv.first else { return false }
        if names.contains(first) { return true }
        let query = first == "which" ? 1 : (argv.starts(with: ["command", "-v"]) ? 2 : 0)
        return query > 0 && argv.dropFirst(query).contains(where: names.contains)
    }

    static func allowedWorkspace(_ url: URL) -> Bool {
        let root = WasmPathSandbox.canonical(url.resolvingSymlinksInPath())
        let docs = WasmPathSandbox.canonical(URL.documentsDirectory.resolvingSymlinksInPath())
        return root.path == docs.path || root.path.hasPrefix(docs.path + "/")
    }

    static func dispatch(_ argv: [String], environment: ShellEnvironment, io: ShellCommandIO) -> Int32 {
        if argv[0] == "command" || argv[0] == "which" {
            var found = true
            for name in argv.dropFirst(argv[0] == "which" ? 1 : 2) {
                if commands.contains(name) || ShellBuiltins.lookup(name) != nil ||
                    environment.getFunction(name) != nil || ios_executable(name) != 0 {
                    io.stdout(Data((name + "\n").utf8))
                } else { found = false }
            }
            return found ? 0 : 1
        }
        let cwd = URL(fileURLWithPath: environment.workingDirectory, isDirectory: true)
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<Int32>(initialState: 130)
        let task = Task.detached {
            defer { done.signal() }
            do {
                let status: Int32
                if argv[0] == "toolchain" {
                    let output = try await manage(Array(argv.dropFirst())) { message in
                        await io.deliver(Data(message.utf8), to: io.stdout)
                    }
                    await io.deliver(Data(output.utf8), to: io.stdout)
                    status = 0
                } else {
                    guard let tool = WasmTool.allCases.first(where: { $0.commands.contains(argv[0]) }) else { return }
                    let root = WasmPathSandbox.canonical(cwd)
                    guard allowedWorkspace(root) else {
                        throw ToolError("Change to a project inside Documents")
                    }
                    let args = Array(argv.dropFirst())
                    let server = tool == .typescript && args.contains("--lsp")
                    if server && args != ["--lsp", "--stdio"] && args != ["--lsp"] {
                        throw ToolError("Use tsc --lsp --stdio")
                    }
                    guard !args.contains(where: { $0.hasPrefix("--service") || $0.hasPrefix("--serve") ||
                        $0.hasPrefix("--watch") || $0 == "-w" || $0.hasPrefix("--api") }) else {
                        throw ToolError("Unsupported background mode")
                    }
                    let input = server ? Data() : try await collect(io)
                    let plan = try CompilerPlan(tool, argv, root)
                    defer { plan.clean() }
                    var last: Int32 = 0
                    for step in plan.steps {
                        try Task.checkCancellation()
                        last = try await WasmToolHost.shared.run(tool, step, root, input, server, io)
                        if last != 0 { break }
                    }
                    status = last
                }
                result.withLock { $0 = status }
            } catch {
                await io.deliver(Data("\(argv[0]): \(error.localizedDescription)\n".utf8), to: io.stderr)
                result.withLock { $0 = Task.isCancelled ? 130 : 1 }
            }
        }
        while done.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if io.isCancelled() || io.stdoutReaderClosed?.isCancelled == true { task.cancel() }
        }
        return result.withLock { $0 }
    }

    private static func collect(_ io: ShellCommandIO) async throws -> Data {
        guard let input = io.stdin else { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                var bytes = Data()
                while !io.isCancelled(), let chunk = input.readChunk(), !chunk.isEmpty {
                    if bytes.count + chunk.count > 8 * 1024 * 1024 {
                        continuation.resume(throwing: ToolError("Input exceeds 8 MiB"))
                        return
                    }
                    bytes.append(chunk)
                }
                continuation.resume(returning: bytes)
            }
        }
    }

    static func manage(_ args: [String], report: @Sendable (String) async -> Void = { _ in }) async throws -> String {
        let manager = WasmToolchainManager.shared
        let verb = args.first ?? "help"
        let all = WasmTool.allCases
        let names = args.dropFirst()
        if verb == "install", names.count == 1, let first = names.first, ["--all", "all"].contains(first) {
            return try await manager.installAll(report: report)
        }
        if verb == "servers" { return EditorServices.report }
        if verb == "search" {
            let needle = names.joined(separator: " ")
            return all.map { "\($0.rawValue)  \($0.command)  \($0.summary)\n" }
                .filter { needle.isEmpty || $0.localizedCaseInsensitiveContains(needle) }.joined()
        }
        if verb == "available" {
            let catalog = try await manager.available()
            return all.compactMap { tool in
                guard let p = catalog[tool.rawValue], p.entries["module.wasm"]?.digest == tool.moduleDigest else { return nil }
                return "\(tool.rawValue) \(p.version)  \(p.size) bytes  \(tool.summary)\n"
            }.joined()
        }
        let usage = "toolchain available | list | search TEXT | info NAME | install --all | install NAME... | update [NAME...] | remove NAME... | doctor | servers\n"
        if ["help", "--help", "-h"].contains(verb) { return usage }
        guard ["list", "doctor", "info", "install", "update", "remove"].contains(verb) else { throw ToolError(usage) }
        let selected = try names.map { name in
            guard let tool = WasmTool(rawValue: name) else { throw ToolError("Unknown tool \(name)") }
            return tool
        }
        guard !selected.isEmpty || ["list", "doctor", "update"].contains(verb) else { throw ToolError(usage) }
        var text = ""
        for tool in selected.isEmpty ? all.filter(\.installed) : selected {
            let name = tool.rawValue
            switch verb {
            case "install", "update":
                text += "Installed \(name) \(try await manager.install(tool))\n"
            case "remove":
                try await manager.remove(tool)
                await WasmToolHost.shared.evict(tool)
                text += "Removed \(name)\n"
            default:
                let p = try await manager.info(tool)
                text += "\(name) \(p.version)  \(tool.command)  \(p.size) bytes  verified\n"
            }
        }
        return text.isEmpty ? "No tools installed. Try toolchain available\n" : text
    }
}

@MainActor
final class WasmToolHost {
    static let shared = WasmToolHost()
    private var warm: (tool: WasmTool, runtime: WasmRuntime)?
    private var servers: [UUID: WasmRuntime] = [:]
    private var eviction: Task<Void, Never>?
    private var warning: NSObjectProtocol?

    private init() {
        warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.discardWarmRuntime() }
        }
    }

    func discardWarmRuntime() {
        eviction?.cancel()
        eviction = nil
        warm?.runtime.terminate()
        warm = nil
    }

    func evict(_ tool: WasmTool) {
        if tool == .typescript {
            for runtime in servers.values { runtime.terminate() }
        }
        if warm?.tool == tool { discardWarmRuntime() }
    }

    func run(_ tool: WasmTool, _ args: [String], _ workspace: URL, _ input: Data,
             _ server: Bool, _ io: ShellCommandIO, overlay: [String: String] = [:]) async throws -> Int32 {
        let runtime: WasmRuntime
        if !server, let cached = warm, cached.tool == tool {
            runtime = cached.runtime
            warm = nil
        } else {
            if !server { discardWarmRuntime() }
            runtime = WasmRuntime()
        }
        let id = UUID()
        if server { servers[id] = runtime }
        var keep = false
        defer {
            servers.removeValue(forKey: id)
            if keep && !server && warm == nil && tool.installed {
                warm = (tool, runtime)
                eviction?.cancel()
                eviction = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(45))
                    if !Task.isCancelled { self?.discardWarmRuntime() }
                }
            } else { runtime.terminate() }
        }

        // Servers live as long as their connection. Only commands have limits.
        let deadline = server ? nil : ContinuousClock.now.advanced(by: .seconds(120))
        var timedOut = false
        let monitor = Task {
            while !Task.isCancelled {
                timedOut = deadline.map { ContinuousClock.now >= $0 } ?? false
                if io.isCancelled() || io.stdoutReaderClosed?.isCancelled == true || timedOut {
                    runtime.terminate()
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { monitor.cancel() }
        // Pipe writes can block. Preserve stream order off the main actor.
        let queue = DispatchQueue(label: "rootshell.tools.output")
        var count = 0
        var exceeded = false
        // Output waiting for a slow reader. WebKit cannot be paused, so stop a server that outruns it.
        let unread = OSAllocatedUnfairLock(initialState: 0)
        func emit(_ bytes: Data, _ sink: @escaping @Sendable (Data) -> Void) {
            let waiting = unread.withLock { $0 += bytes.count; return $0 }
            count = server ? waiting : count + bytes.count
            if count > 32 * 1024 * 1024 { exceeded = true }
            if exceeded { runtime.terminate(); return }
            queue.async {
                if !io.isCancelled() { sink(bytes) }
                unread.withLock { $0 -= bytes.count }
            }
        }
        if server {
            runtime.onListening = { [weak runtime] pid in
                DispatchQueue.global().async { [weak runtime] in
                    while !io.isCancelled() {
                        let data = io.stdin?.readChunk() ?? Data()
                        let active = DispatchQueue.main.sync { () -> Bool in
                            guard let runtime, runtime.current?.id == pid else { return false }
                            runtime.write(stdin: data, processID: pid)
                            return true
                        }
                        if !active || data.isEmpty { break }
                    }
                }
            }
        }
        let status = try await runtime.runTool(tool, arguments: args, workspace: workspace, input: input, server: server, overlay: overlay,
                                               stdout: { emit($0, io.stdout) }, stderr: { emit($0, io.stderr) })
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
        if timedOut {
            await io.deliver(Data("Tool timed out\n".utf8), to: io.stderr)
            return 124
        }
        if exceeded {
            await io.deliver(Data("Tool output limit exceeded\n".utf8), to: io.stderr)
            return 1
        }
        keep = status != 130 && runtime.reusable
        return status
    }
}
#endif
