#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os

/// Rust runs outside the ios_system session and cannot use process HOME.
/// Give it the same base as shell tilde expansion without changing other tabs.
@_cdecl("rootshell_helix_home")
nonisolated func rootshellHelixHome() -> UnsafeMutablePointer<CChar>? {
    strdup(ShellTilde.defaultHome)
}

/// Entry point for the iOS Helix transport. The Unix socket is a private
/// socketpair endpoint, never a listener. Ownership transfers on every call.
@_cdecl("rootshell_start_language_server")
nonisolated func rootshellStartLanguageServer(_ name: UnsafePointer<CChar>, _ path: UnsafePointer<CChar>, _ descriptor: Int32) -> Bool {
    guard let tool = WasmTool(rawValue: String(cString: name)) else { close(descriptor); return false }
    return startEditorServer(tool, workspace: URL(fileURLWithPath: String(cString: path), isDirectory: true), descriptor: descriptor)
}

#if DEBUG && targetEnvironment(simulator)
nonisolated func rootshellStartTypeScriptLSP(_ path: UnsafePointer<CChar>, _ descriptor: Int32) -> Bool {
    startEditorServer(.typescript, workspace: URL(fileURLWithPath: String(cString: path), isDirectory: true), descriptor: descriptor)
}
#endif

nonisolated func startEditorServer(_ tool: WasmTool, workspace: URL, descriptor: Int32) -> Bool {
    let connection = EditorConnection(descriptor)
    guard tool != .esbuild, tool.installed else {
        EditorServices.rejected(tool, "Install with toolchain install \(tool.rawValue)")
        return false
    }
    guard WasmToolRunner.allowedWorkspace(workspace) else {
        EditorServices.rejected(tool, "Rejected workspace outside Documents")
        return false
    }
    connection.register(tool, workspace)
    if tool != .typescript {
        CompilerLanguageServer.serve(tool, workspace, connection)
        return true
    }
    Task { @MainActor in
        defer { connection.finish() }
        let io = ShellCommandIO(stdin: ShellInput(next: connection.read),
                                stdout: connection.write, stderr: { _ in },
                                isCancelled: { connection.closed })
        do {
            let code = try await WasmToolHost.shared.run(.typescript, ["--lsp", "--stdio"], workspace, Data(), true, io)
            if !connection.closed { connection.status("TypeScript exited (\(code))") }
        } catch {
            connection.status(error.localizedDescription)
            HelixCommand.logger.error("TypeScript LSP startup failed: \(error.localizedDescription)")
        }
    }
    return true
}

/// Track editor transports, including those that only start WASI workers on edits.
/// Keep only a summary per connection and the last event per tool.
nonisolated enum EditorServices {
    struct Entry {
        let tool: WasmTool
        let folder: String
        var file = ""
        var state = "starting"
        var summary: String { [folder, file, state].filter { !$0.isEmpty }.joined(separator: " · ") }
    }
    private struct State {
        var active = [UUID: Entry]()
        var previous = [WasmTool: String]()
    }
    private static let records = OSAllocatedUnfairLock(initialState: State())
    static func rejected(_ tool: WasmTool, _ message: String) {
        records.withLock { $0.previous[tool] = message }
    }
    static func open(_ id: UUID, _ entry: Entry) {
        records.withLock { $0.active[id] = entry }
    }
    static func update(_ id: UUID, file: String?, message: String) {
        records.withLock {
            if let file { $0.active[id]?.file = file }
            $0.active[id]?.state = message
        }
    }
    static func close(_ id: UUID) {
        records.withLock {
            if let entry = $0.active.removeValue(forKey: id) { $0.previous[entry.tool] = entry.summary }
        }
    }
    static var report: String {
        let snapshot = records.withLock { $0 }
        return WasmTool.allCases.filter { $0 != .esbuild }.map { tool in
            let entries = snapshot.active.values.filter { $0.tool == tool }
            let detail = entries.isEmpty
                ? snapshot.previous[tool].map { "last: " + $0 } ?? (tool.installed ? "installed, no editor requests" : "not installed")
                : entries.map(\.summary).sorted().joined(separator: "; ")
            let safe = detail.components(separatedBy: .controlCharacters).joined(separator: " ")
            return "\(tool.rawValue)  \(entries.count) active  \(safe)\n"
        }.joined()
    }
}

nonisolated final class EditorConnection: Sendable {
    private let id = UUID()
    private let observeTypeScript = OSAllocatedUnfairLock(initialState: false)
    private let incoming = OSAllocatedUnfairLock(initialState: LSPFrames())
    private let outgoing = OSAllocatedUnfairLock(initialState: LSPFrames())

    func register(_ tool: WasmTool, _ workspace: URL) {
        EditorServices.open(id, .init(tool: tool, folder: workspace.lastPathComponent))
        observeTypeScript.withLock { $0 = tool == .typescript }
    }

    func status(_ message: String, file: String? = nil) {
        EditorServices.update(id, file: file, message: message)
    }

    private func observe(_ data: Data, fromEditor: Bool) {
        guard observeTypeScript.withLock({ $0 }) else { return }
        let framer = fromEditor ? incoming : outgoing
        guard let packets = try? framer.withLockUnchecked({ try $0.append(data) }) else { return }
        for packet in packets {
            if fromEditor {
                let params = packet["params"] as? [String: Any]
                let doc = params?["textDocument"] as? [String: Any]
                if let uri = doc?["uri"] as? String, let file = URL(string: uri)?.lastPathComponent {
                    status("document received", file: file)
                }
            } else if let error = packet["error"] as? [String: Any], let code = error["code"] as? Int {
                status("LSP error \(code)")
            } else if let result = packet["result"] as? [String: Any] {
                if result["capabilities"] != nil { status("initialized") }
                if result["kind"] as? String == "full", let items = result["items"] as? [Any] {
                    status("\(items.count) diagnostics")
                }
            }
        }
    }

    let fd: Int32
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    var closed: Bool { stopped.withLock { $0 } }

    init(_ fd: Int32) {
        self.fd = fd
        var enabled: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    }

    deinit { EditorServices.close(id); close(fd) }

    func finish() {
        EditorServices.close(id)
        stopped.withLock { $0 = true }
        shutdown(fd, SHUT_RDWR)
    }

    func read() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16384)
        var n: Int
        repeat { n = recv(fd, &bytes, bytes.count, 0) } while n < 0 && errno == EINTR
        guard n > 0 else { finish(); return nil }
        let data = Data(bytes.prefix(n))
        observe(data, fromEditor: true)
        return data
    }

    func write(_ data: Data) {
        observe(data, fromEditor: false)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count && !closed {
                let n = send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { finish(); return }
                offset += n
            }
        }
    }
}
#endif
