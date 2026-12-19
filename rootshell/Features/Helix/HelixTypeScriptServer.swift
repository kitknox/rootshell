#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import os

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
        Task { @MainActor in WasmToolHost.shared.lastEditorEvent = "Install with toolchain install \(tool.rawValue)" }
        return false
    }
    guard WasmToolRunner.allowedWorkspace(workspace) else {
        Task { @MainActor in
            WasmToolHost.shared.lastEditorEvent = "Rejected workspace outside Documents"
        }
        return false
    }
    if tool != .typescript {
        CompilerLanguageServer.serve(tool, workspace, connection)
        return true
    }
    Task { @MainActor in
        WasmToolHost.shared.lastEditorEvent = "Started TypeScript for \(workspace.lastPathComponent)"
        defer { connection.finish() }
        let io = ShellCommandIO(stdin: ShellInput(next: connection.read),
                                stdout: connection.write, stderr: { _ in },
                                isCancelled: { connection.closed })
        do {
            let code = try await WasmToolHost.shared.run(.typescript, ["--lsp", "--stdio"], workspace, Data(), true, io)
            WasmToolHost.shared.lastEditorEvent = "TypeScript exited (\(code))"
        } catch {
            WasmToolHost.shared.lastEditorEvent = error.localizedDescription
            HelixCommand.logger.error("TypeScript LSP startup failed: \(error.localizedDescription)")
        }
    }
    return true
}

nonisolated final class EditorConnection: Sendable {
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

    deinit { close(fd) }

    func finish() {
        stopped.withLock { $0 = true }
        shutdown(fd, SHUT_RDWR)
    }

    func read() -> Data? {
        var bytes = [UInt8](repeating: 0, count: 16384)
        var n: Int
        repeat { n = recv(fd, &bytes, bytes.count, 0) } while n < 0 && errno == EINTR
        guard n > 0 else { finish(); return nil }
        return Data(bytes.prefix(n))
    }

    func write(_ data: Data) {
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
