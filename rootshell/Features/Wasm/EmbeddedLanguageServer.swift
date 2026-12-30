#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import WebKit
import os

nonisolated enum EditorLanguage: String, Sendable {
    case zig, shell, ruby, lua, json, html, css, yaml, toml

    var module: String? {
        switch self {
        case .zig: "module.wasm"
        case .shell: "shell.wasm"
        case .ruby: "ruby.wasm"
        default: nil
        }
    }

    // Materialize only the source or local schemas needed for this service.
    // Never follow links, read special files, or hand the guest a host path API.
    func snapshot(_ root: URL) -> [String: String] {
        guard self == .zig || self == .json || self == .yaml else { return [:] }
        let suffix = self == .zig ? ".zig" : ".schema.json"
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let sandbox = WasmPathSandbox(root: root, cwd: root)
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        var files = [String: String]()
        var remaining = 4 * 1024 * 1024
        for case let url as URL in entries.prefix(4096) {
            if files.count >= 256 || remaining == 0 { break }
            if ["zig-out", "zig-cache", "node_modules"].contains(url.lastPathComponent) {
                entries.skipDescendants()
                continue
            }
            guard url.lastPathComponent.hasSuffix(suffix),
                  let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, let size = info.fileSize, size <= remaining,
                  sandbox.virtualPath(for: url.resolvingSymlinksInPath()) != nil else { continue }
            let fd = open(WasmPathSandbox.canonical(url).path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { continue }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            guard let bytes = try? file.read(upToCount: remaining + 1), bytes.count <= remaining,
                  let text = String(data: bytes, encoding: .utf8) else { continue }
            files[url.absoluteString] = text
            remaining -= bytes.count
        }
        return files
    }

    // The ZLS entry point uses WasmTool.moduleDigest. Pin every additional
    // executable independently of the catalog signature.
    static let pins = [
        "server.js": "c4da7cc60a8ff72aaf3f14ba0cc4af3e6b3ac92e689b9eed1f3fc5a3e0f28a86",
        "shell.wasm": "5f746c7d6f4be3e326b69de572c9b38613ed7e1b5f4f76db0bd3be089866550b",
        "ruby.wasm": "6db6850132e788a9c52193a24af1f41120e8ee7d0fcb4e4add440bd294812a73",
        "std.zip": "54ed65c1c7334f4da8cf1dc30d4dfaad48a32f62083cb3021924ed4506f1e40c"
    ]
}

/// One isolated, persistent JS environment per connection. No page navigation,
/// script message handlers, host filesystem or process APIs. Document text
/// crosses the bridge as data, never as JavaScript source.
@MainActor
private final class EditorContext {
    private var view: WKWebView?
    private var pending: CheckedContinuation<String?, any Error>?

    init(_ language: EditorLanguage, files: [String: String]) async throws {
        let assets = try await WasmToolchainManager.shared.editorAssets(language)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: .zero, configuration: config)
        _ = try await call(assets.script + """

            globalThis.receive = await Editor.start(language, binary, std, files);
            return '';
            """, ["language": language.rawValue, "binary": assets.binary, "std": assets.std, "files": files])
    }

    /// Releasing the view ends its page, even one stuck in a synchronous call.
    private func close() {
        view = nil
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<String?, any Error>) {
        pending?.resume(with: result)
        pending = nil
    }

    private func call(_ script: String, _ arguments: [String: Any]) async throws -> String? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard let view, !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending = continuation
                view.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { [weak self] result in
                    self?.finish(result.map { $0 as? String })
                }
            }
        } onCancel: {
            Task { @MainActor in self.close() }
        }
    }

    func exchange(_ input: Data) async throws -> Data {
        let response = try await call("""
            const request = JSON.parse(payload);
            try {
                return JSON.stringify(await receive(request));
            } catch (error) {
                if (request.id === undefined) throw error;
                return JSON.stringify([{jsonrpc:'2.0', id:request.id,
                    error:{code:-32603, message:String(error)}}]);
            }
            """, ["payload": String(decoding: input, as: UTF8.self)])
        guard let json = response, json.utf8.count <= LSPFrames.limit else {
            throw ToolError("Invalid editor response")
        }
        return Data(json.utf8)
    }
}

nonisolated enum EmbeddedLanguageServer {
    static func serve(_ language: EditorLanguage, _ workspace: URL, _ pipe: EditorConnection) {
        // Keep blocking socket operations off both the main actor and Swift's
        // cooperative executor. Reading continues during a request, so closing
        // the connection interrupts a server that never answers it.
        let queue = DispatchQueue(label: "rootshell.editor.\(language.rawValue)", qos: .userInitiated)
        let reader = DispatchQueue(label: "rootshell.editor.\(language.rawValue).read", qos: .userInitiated)
        let (chunks, input) = AsyncStream<Data>.makeStream()
        let queued = OSAllocatedUnfairLock(initialState: 0)
        let work = Task {
            defer { pipe.finish() }
            do {
                let files = language.snapshot(workspace)
                let context = try await EditorContext(language, files: files)
                var frames = LSPFrames()
                for await data in chunks {
                    queued.withLock { $0 -= data.count }
                    for message in try frames.append(data) {
                        if message["method"] as? String == "exit" { return }
                        let input = try JSONSerialization.data(withJSONObject: message)
                        let response = try await context.exchange(input)
                        guard let packets = try JSONSerialization.boundedObject(with: response) as? [[String: Any]] else {
                            throw ToolError("Invalid editor packet")
                        }
                        for packet in packets.map(withoutRemoteSchemaWarnings) {
                            let bytes = try LSPFrames.encode(packet)
                            await withCheckedContinuation { result in
                                queue.async {
                                    pipe.write(bytes)
                                    result.resume()
                                }
                            }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { pipe.status("\(language.rawValue): \(error.localizedDescription)") }
            }
        }
        reader.async {
            while let data = pipe.read() {
                let size = queued.withLock { $0 += data.count; return $0 }
                guard size <= 2 * LSPFrames.limit else { break }
                input.yield(data)
            }
            input.finish()
            work.cancel()
        }
    }

    /// Remote schemas are never fetched, so a document naming one is not at fault.
    private static func withoutRemoteSchemaWarnings(_ packet: [String: Any]) -> [String: Any] {
        guard var params = packet["params"] as? [String: Any],
              let entries = params["diagnostics"] as? [[String: Any]] else { return packet }
        params["diagnostics"] = entries.filter {
            ($0["message"] as? String)?.hasPrefix("Unable to load schema from 'http") != true
        }
        var result = packet
        result["params"] = params
        return result
    }
}
#endif
