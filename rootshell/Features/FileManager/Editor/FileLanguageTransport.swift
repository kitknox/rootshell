#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os

/// The same private socket transport used by Helix. Keep both blocking
/// directions off the cooperative executor and bound pending writes.
nonisolated final class FileLanguageTransport: Sendable {
    private let peer: EditorConnection
    private let writer = DispatchQueue(label: "rootshell.file-editor.send")
    private let queued = OSAllocatedUnfairLock(initialState: 0)
    private let shutdownID = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private let scratch: EditorScratchDirectory?
    let file: URL
    /// What the server can see: the folder holding the file, or its Swift or Rust module.
    let root: URL

    init(server: String, local: URL?, basename: String) throws {
        if let local, WasmToolRunner.allowedWorkspace(local.resolvingSymlinksInPath()),
           WasmToolRunner.allowedWorkspace(local.deletingLastPathComponent()) {
            scratch = nil
            file = local
            let module = server == "swift" ? SwiftModule.packageTarget(of: local) :
                server == "rust" ? RustCrate.sources(of: local) : nil
            root = module ?? local.deletingLastPathComponent()
        } else {
            // A unique empty workspace gives remote buffers an identity without
            // writing their contents or exposing the user's local project.
            guard !basename.isEmpty, basename != ".", basename != "..",
                  !basename.contains("/"), !basename.contains("\0") else { throw ToolError("Invalid editor filename") }
            let workspace = try EditorScratchDirectory()
            scratch = workspace
            file = workspace.url.appendingPathComponent(basename, isDirectory: false)
            root = workspace.url
        }
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ToolError("Cannot open editor transport") }
        peer = EditorConnection(pair[0])
        guard startEditorServer(server, workspace: root, descriptor: pair[1]) else {
            throw ToolError("Couldn’t start the language server.")
        }
    }

    deinit { peer.finish() }

    func listen(_ receive: @escaping @MainActor @Sendable (Data?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [peer, shutdownID] in
            var frames = LSPFrames()
            defer {
                peer.finish()
                DispatchQueue.main.async { receive(nil) }
            }
            do {
                while let data = peer.read() {
                    for packet in try frames.append(data) {
                        if let id = shutdownID.withLock({ $0 }), packet["method"] == nil, packet["id"] as? Int == id {
                            peer.write(try LSPFrames.encode(["jsonrpc": "2.0", "method": "exit"]))
                            return
                        }
                        let bytes = try JSONSerialization.data(withJSONObject: packet)
                        DispatchQueue.main.sync { receive(bytes) }
                    }
                }
            } catch { return }
        }
    }

    func send(_ packet: [String: Any]) {
        guard let data = try? LSPFrames.encode(packet), queued.withLock({ size in
            guard size + data.count <= 2 * LSPFrames.limit else { return false }
            size += data.count
            return true
        }) else { peer.finish(); return }
        writer.async { [peer, queued] in
            peer.write(data)
            queued.withLock { $0 -= data.count }
        }
    }

    func close(id: Int) {
        shutdownID.withLock { $0 = id }
        send(["jsonrpc": "2.0", "method": "shutdown", "id": id, "params": NSNull()])
        // Keep the peer alive for the shutdown reply. Bound the wait even
        // when a server is stuck initializing or has stopped reading.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in peer.finish() }
    }
}

/// Track only directories this app created. Documents also contains user files,
/// so matching a hidden filename alone is insufficient for recursive removal.
nonisolated final class EditorScratchDirectory: Sendable {
    private static let key = "FileEditorScratchDirectories"
    private static let registry = OSAllocatedUnfairLock(initialState: [String: UInt64]())
    private let id = UUID().uuidString
    let url: URL

    private static func directory(_ id: String) -> URL {
        URL.documentsDirectory.appendingPathComponent(".editor-\(id)", isDirectory: true)
    }

    private static func inode(_ url: URL) -> UInt64? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return UInt64(info.st_ino)
    }

    /// Run once before the first workspace opens. Never follow replaced links.
    static func recover() {
        registry.withLock { records in
            let previous = UserDefaults.standard.dictionary(forKey: key) as? [String: UInt64] ?? [:]
            for (id, number) in previous where UUID(uuidString: id) != nil {
                let url = directory(id)
                guard inode(url) == number else { continue }
                do { try FileManager.default.removeItem(at: url) }
                catch { records[id] = number }
            }
            UserDefaults.standard.set(records, forKey: key)
        }
    }

    init() throws {
        url = Self.directory(id)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        guard let number = Self.inode(url) else { throw ToolError("Cannot prepare editor workspace") }
        Self.registry.withLock { records in
            records[id] = number
            UserDefaults.standard.set(records, forKey: Self.key)
        }
    }

    deinit {
        Self.registry.withLock { records in
            if let number = records[id], Self.inode(url) == number {
                do { try FileManager.default.removeItem(at: url) }
                catch { return }
            }
            records[id] = nil
            UserDefaults.standard.set(records, forKey: Self.key)
        }
    }
}
#endif
