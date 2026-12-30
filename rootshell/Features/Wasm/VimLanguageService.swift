#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os

/// Vim's sandbox build has timers and system(), but no job channels. Keep
/// the socket on the host and exchange small batches of JSON-RPC messages.
nonisolated final class VimLanguageService: Sendable {
    private static let sessions = OSAllocatedUnfairLock(initialState: [String: VimLanguageService]())
    private let peer: EditorConnection
    private let output = OSAllocatedUnfairLock(initialState: [Data]())
    private let writer = DispatchQueue(label: "rootshell.vim.lsp")
    private let touched = OSAllocatedUnfairLock(initialState: Date())

    private init(_ peer: EditorConnection) {
        self.peer = peer
    }

    private func receive(_ id: String) {
        var frames = LSPFrames()
        defer {
            peer.finish()
            _ = Self.sessions.withLock { $0.removeValue(forKey: id) }
        }
        do {
            while let bytes = peer.read() {
                for message in try frames.append(bytes) {
                    if message["method"] != nil, let requestID = message["id"] {
                        let reply: [String: Any] = ["jsonrpc": "2.0", "id": requestID, "result": NSNull()]
                        try enqueue(reply)
                        continue
                    }
                    if message["method"] as? String == "window/logMessage" { continue }
                    let payload = try JSONSerialization.data(withJSONObject: message)
                    guard output.withLock({ queue -> Bool in
                        guard queue.count < 128, queue.reduce(payload.count, { $0 + $1.count }) <= LSPFrames.limit else { return false }
                        queue.append(payload)
                        return true
                    }) else { return }
                }
            }
        } catch { return }
    }

    private func enqueue(_ message: [String: Any]) throws {
        let frame = try LSPFrames.encode(message)
        writer.async { [peer] in peer.write(frame) }
    }

    private func expireIfIdle() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self else { return }
            if touched.withLock({ Date().timeIntervalSince($0) }) >= 900 { peer.finish() }
            else { expireIfIdle() }
        }
    }

    private static func exchange(_ request: [String: Any]) throws -> [String: Any] {
        if let name = request["start"] as? String,
           let file = request["file"] as? String, file.hasPrefix("/") {
            guard sessions.withLock({ $0.count < 8 }) else { throw ToolError("Too many Vim servers") }
            let document = URL(fileURLWithPath: file).standardizedFileURL
            var root = document.deletingLastPathComponent()
            // An explicitly opened parent can also contain a sibling go.mod
            // replacement. Never walk above Vim's chosen working directory.
            if name == "go", let cwd = request["cwd"] as? String, cwd.hasPrefix("/") {
                let candidate = URL(fileURLWithPath: cwd, isDirectory: true)
                if WasmToolRunner.allowedWorkspace(candidate),
                   WasmPathSandbox(root: candidate, cwd: candidate).virtualPath(for: document) != nil {
                    root = candidate
                }
            }
            var pair: [Int32] = [-1, -1]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ToolError("Cannot open editor transport") }
            let session = VimLanguageService(EditorConnection(pair[0]))
            guard startEditorServer(name, workspace: root, descriptor: pair[1]) else {
                let package = EditorLanguage(rawValue: name) == nil ? name : "editor"
                throw ToolError("Check toolchain install \(package) and the file location")
            }
            let id = UUID().uuidString
            sessions.withLock { $0[id] = session }
            DispatchQueue.global(qos: .userInitiated).async { session.receive(id) }
            session.expireIfIdle()
            return ["id": id, "uri": document.absoluteString, "root": root.absoluteString]
        }
        guard let id = request["id"] as? String, let session = sessions.withLock({ $0[id] }) else {
            throw ToolError("Server stopped. Use :LspStart to reconnect.")
        }
        if request["close"] as? Bool == true { session.peer.finish(); return [:] }
        session.touched.withLock { $0 = Date() }
        for packet in request["send"] as? [[String: Any]] ?? [] { try session.enqueue(packet) }
        let queue = session.output.withLock { packets in
            defer { packets.removeAll(keepingCapacity: true) }
            return packets
        }
        return ["messages": try queue.map { try JSONSerialization.boundedObject(with: $0) }]
    }

    static func command() -> Int32 {
        do {
            guard let stream = ios_get_thread_stdin(), isatty(fileno(stream)) == 0 else { throw ToolError("Expected editor JSON") }
            var request = Data()
            var buf = [UInt8](repeating: 0, count: 8192)
            while request.count <= LSPFrames.limit {
                let n = fread(&buf, 1, 8192, stream)
                if n == 0 { break }
                request.append(contentsOf: buf.prefix(n))
            }
            guard request.count <= LSPFrames.limit,
                  let object = try JSONSerialization.boundedObject(with: request) as? [String: Any] else {
                throw ToolError("Invalid editor request")
            }
            let result = try JSONSerialization.data(withJSONObject: exchange(object))
            IOSSystemBridge.write(String(decoding: result, as: UTF8.self))
            return 0
        } catch {
            IOSSystemBridge.write(error.localizedDescription)
            return 1
        }
    }
}
#endif
