#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import CryptoKit
import Compression

#if ENABLE_WASM
#error("Disable ROOTSHELL_ENABLE_WASM before enabling restricted developer tools")
#endif

nonisolated enum WasmTool: String, CaseIterable, Sendable {
    case esbuild, typescript, llvm, python, go, swift, rust, editor

    var commands: [String] {
        switch self {
        case .editor: []
        case .esbuild: ["esbuild"]
        case .typescript: ["tsc"]
        case .llvm: ["clang", "clang++", "wasm-ld"]
        case .python: ["python-check", "py_compile"]
        case .go: ["go"]
        case .swift: ["swiftc"]
        case .rust: ["rustc"]
        }
    }
    var command: String { self == .editor ? "editor" : commands.joined(separator: ", ") }
    var sdkName: String? {
        switch self {
        case .editor, .esbuild: nil
        case .typescript: "sdk.json"
        default: "sdk.bin"
        }
    }
    var summary: String {
        switch self {
        case .editor: "Zig, shell, Lua, Ruby, JSON/JSONC, HTML, CSS, TOML and YAML editor services"
        case .typescript: "TypeScript compiler and language server"
        case .esbuild: "JavaScript, TypeScript and CSS bundler"
        case .llvm: "Clang C/C++ and LLD for WASI"
        case .python: "Python syntax checks and bytecode compilation"
        case .go: "Package-aware Go checking and single-package WASI builds"
        case .swift: "Swift, Foundation, XCTest and WASI linker"
        case .rust: "Rust compiler and WASI standard library"
        }
    }
    var linkerDigest: String? {
        switch self {
        case .go: "2e22aeec20665c9477917e418c281cdbdfd9a06e63be5cf389ce02efb06a4cec"
        case .swift: "00a8d674564664c694dbdc958b915744862a7751a9b1ed48fd68ac2b3c41ec12"
        default: nil
        }
    }
    var checkerDigest: String? {
        self == .go ? "6281bc8531c10d427448668cfef0ab73531b331000d858969c34bbe368031e39" : nil
    }
    var file: URL { URL.applicationSupportDirectory.appending(path: "WasmTools/\(rawValue).plist") }
    var installed: Bool { FileManager.default.fileExists(atPath: file.path) }

    // Only reviewed module bytes can execute, even with a different development catalog.
    var moduleDigest: String {
        switch self {
        case .editor: "7130c0a26b2e3db101d1c1ea06a6e0ae3206b71e805a3ab463076432c3a0f7aa"
        case .swift: "5e0b98037d684cf8c336d806021f82c4be69c7b992016d49c260c99efe4ca427"
        case .rust: "7fd87263b969ea907aff9876860ba6adfad226dbe2fc62237f62cfd524935a53"
        case .llvm: "543493113384141ee3a5a0007ed1064b9bce7e2db9636d0286c601d7d2c6af60"
        case .python: "2b7e7e868a882c0ab926ff1c08ac0928c1185764267a56076588e6bdbac7c091"
        case .go: "662fca430e8b355578ebfa746ba329809a9317b373050c9c854a2d68ae7b788f"
        case .esbuild: "ef695441267511cc3b2fb3eac5edba363a8d284e0389c9756ab4df0c3af56f77"
        case .typescript: "7ced7522c4c085a939ae98c8ebc0c5ca4b182f05f56bf33eba8f71b797c7c8ed"
        }
    }
}

nonisolated struct WasmPackage: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let offset, length, size: Int
        let digest: String
    }
    let version, digest: String
    let size: Int
    let entries: [String: Entry]

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // Read only the exact deflate ranges described by the authenticated index.
    // No archive paths or symlinks ever reach the filesystem.
    func extract(_ name: String, from zip: Data) throws -> Data {
        guard let e = entries[name], (1...160_000_000).contains(e.size),
              e.offset >= 0, e.length > 0, e.offset <= zip.count - e.length else {
            throw ToolError("Invalid package entry \(name)")
        }
        var output = Data(count: e.size)
        let count = output.withUnsafeMutableBytes { dst in
            zip.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, e.size,
                                          src.bindMemory(to: UInt8.self).baseAddress! + e.offset,
                                          e.length, nil, COMPRESSION_ZLIB)
            }
        }
        guard count == e.size, Self.hash(output) == e.digest else { throw ToolError("Damaged \(name)") }
        return output
    }
}

nonisolated struct ToolError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private nonisolated final class ToolDownloadPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor WasmToolchainManager {
    static let shared = WasmToolchainManager()
    private var installing = Set<WasmTool>()
    private let session = URLSession(configuration: .ephemeral, delegate: ToolDownloadPolicy(), delegateQueue: nil)

    private static let production = URL(string: "https://www.rootshell.com/wasm/")!

    private var repository: URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["ROOTSHELL_DEVTOOLS_URL"],
           let url = URL(string: override), ["http", "https"].contains(url.scheme) { return url }
        #if targetEnvironment(simulator)
        return URL(string: "http://127.0.0.1:8080/wasm/")!
        #else
        return Self.production
        #endif
        #else
        return Self.production
        #endif
    }

    private func fetch(_ path: String, from origin: URL, limit: Int) async throws -> Data {
        var request = URLRequest(url: origin.appending(path: path))
        request.timeoutInterval = origin == Self.production ? 60 : 4
        let (url, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: url) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= limit else { throw ToolError("Invalid download for \(path)") }
        return try Data(contentsOf: url)
    }

    // Retry the whole operation against one origin. Signature, pin and integrity
    // errors are not transport failures and must remain visible to the caller.
    private func withOrigin<T: Sendable>(_ operation: (URL) async throws -> T) async throws -> T {
        let primary = repository
        do { return try await operation(primary) }
        catch let error as URLError where primary != Self.production && error.code != .cancelled {
            try Task.checkCancellation()
            return try await operation(Self.production)
        }
    }

    private nonisolated struct Catalog: Codable, Sendable {
        let json, signature: Data

        func verified() throws -> [String: WasmPackage] {
            let keyName = "devtools-catalog"
            guard let url = Bundle.main.url(forResource: keyName, withExtension: "pub", subdirectory: "Wasm") else {
                throw ToolError("No trusted catalog key in this build")
            }
            let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(contentsOf: url))
            guard key.isValidSignature(signature, for: json) else { throw ToolError("Invalid catalog signature") }
            return try JSONDecoder().decode([String: WasmPackage].self, from: json)
        }
    }

    private nonisolated struct Installation: Codable {
        let catalog: Catalog
        let archive: Data

        func package(_ tool: WasmTool) throws -> WasmPackage {
            guard let metadata = try catalog.verified()[tool.rawValue], metadata.size == archive.count,
                  metadata.digest == WasmPackage.hash(archive),
                  tool != .editor || EditorLanguage.pins.allSatisfy({ metadata.entries[$0.key]?.digest == $0.value }),
                  metadata.entries["module.wasm"]?.digest == tool.moduleDigest,
                  metadata.entries["link.wasm"]?.digest == tool.linkerDigest else {
                throw ToolError("Unapproved or damaged \(tool.rawValue) package")
            }
            return metadata
        }
    }

    private func downloadCatalog(_ origin: URL) async throws -> Catalog {
        let json = try await fetch("catalog.json", from: origin, limit: 256_000)
        let signature = try await fetch("catalog.sig", from: origin, limit: 64)
        return Catalog(json: json, signature: signature)
    }

    #if DEBUG
    func checkIntegrityRejection(_ tool: WasmTool) throws {
        let stored = try read(tool)
        var archive = stored.archive
        archive[0] ^= 1
        guard (try? Installation(catalog: stored.catalog, archive: archive).package(tool)) == nil else {
            throw ToolError("Accepted a modified archive")
        }
        var signature = stored.catalog.signature
        signature[0] ^= 1
        guard (try? Catalog(json: stored.catalog.json, signature: signature).verified()) == nil else {
            throw ToolError("Accepted a modified signature")
        }
    }
    #endif

    func available() async throws -> [String: WasmPackage] {
        try await withOrigin { try await downloadCatalog($0).verified() }
    }

    /// Use one signed catalog snapshot for the whole batch. An individual
    /// package can fail without losing any previously verified installation.
    func installAll(report: @Sendable (String) async -> Void) async throws -> String {
        let (origin, catalog) = try await withOrigin { url in
            (url, try await downloadCatalog(url))
        }
        let metadata = try catalog.verified()
        let tools = WasmTool.allCases
        var installed = 0
        var current = 0
        var failures = [String]()
        for (index, tool) in tools.enumerated() {
            try Task.checkCancellation()
            let name = tool.rawValue
            let label = "[\(index + 1)/\(tools.count)] \(name)"
            do {
                guard let remote = metadata[name], remote.entries["module.wasm"]?.digest == tool.moduleDigest,
                      remote.entries["link.wasm"]?.digest == tool.linkerDigest,
                      remote.entries["check.wasm"]?.digest == tool.checkerDigest else {
                    throw ToolError("No approved version in catalog")
                }
                if let local = try? info(tool), local.digest == remote.digest {
                    current += 1
                    await report("\(label) \(remote.version) already installed\n")
                    continue
                }
                guard installing.insert(tool).inserted else { throw ToolError("Installation already in progress") }
                defer { installing.remove(tool) }
                await report("\(label) Installing \(remote.version)…\n")
                try Task.checkCancellation()
                do {
                    _ = try await install(tool, from: origin, catalog: catalog)
                } catch let error as URLError where origin != Self.production && error.code != .cancelled {
                    try Task.checkCancellation()
                    _ = try await install(tool, from: Self.production)
                }
                installed += 1
            } catch {
                try Task.checkCancellation()
                failures.append(name)
                await report("\(label) Failed: \(error.localizedDescription)\n")
            }
        }
        let summary = "\(installed) installed, \(current) already current"
        guard failures.isEmpty else {
            throw ToolError(summary + ". Failed: " + failures.joined(separator: ", "))
        }
        return summary + "\n"
    }

    func install(_ tool: WasmTool) async throws -> String {
        guard installing.insert(tool).inserted else { throw ToolError("Installation already in progress") }
        defer { installing.remove(tool) }
        return try await withOrigin { try await install(tool, from: $0) }
    }

    private func install(_ tool: WasmTool, from origin: URL, catalog snapshot: Catalog? = nil) async throws -> String {
        let catalog: Catalog
        if let snapshot { catalog = snapshot }
        else { catalog = try await downloadCatalog(origin) }
        guard let meta = try catalog.verified()[tool.rawValue],
              meta.version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              (1...(tool == .swift ? 115_000_000 : 80_000_000)).contains(meta.size),
              meta.entries["module.wasm"]?.digest == tool.moduleDigest else { throw ToolError("No approved version") }
        let data = try await fetch("\(tool.rawValue)/\(meta.version)/package.zip", from: origin, limit: meta.size)
        let install = Installation(catalog: catalog, archive: data)
        _ = try install.package(tool)
        _ = try meta.extract("module.wasm", from: data)
        if tool == .editor {
            for file in EditorLanguage.pins.keys { _ = try meta.extract(file, from: data) }
        }
        if let sdk = tool.sdkName { _ = try meta.extract(sdk, from: data) }
        if tool.linkerDigest != nil { _ = try meta.extract("link.wasm", from: data) }
        if tool == .swift && meta.entries["link-sdk.bin"] != nil {
            _ = try meta.extract("link-sdk.bin", from: data)
        }
        if let expected = tool.checkerDigest {
            guard meta.entries["check.wasm"]?.digest == expected else { throw ToolError("No approved checker in this package") }
            _ = try meta.extract("check.wasm", from: data)
        }
        var root = tool.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        let bytes = try PropertyListEncoder().encode(install)
        try Task.checkCancellation()
        try bytes.write(to: tool.file, options: .atomic)
        return meta.version
    }

    func remove(_ tool: WasmTool) throws {
        guard !installing.contains(tool) else { throw ToolError("Installation in progress") }
        try FileManager.default.removeItem(at: tool.file)
    }

    private func read(_ tool: WasmTool) throws -> Installation {
        guard tool.installed else { throw ToolError("Install with: toolchain install \(tool.rawValue)") }
        return try PropertyListDecoder().decode(Installation.self, from: Data(contentsOf: tool.file))
    }

    func info(_ tool: WasmTool) throws -> WasmPackage {
        try read(tool).package(tool)
    }

    func editorAssets(_ language: EditorLanguage) throws -> (script: String, binary: String, std: String) {
        let installation = try read(.editor)
        let meta = try installation.package(.editor)
        func data(_ file: String) throws -> Data { try meta.extract(file, from: installation.archive) }
        let script = String(decoding: try data("server.js"), as: UTF8.self)
        let binary = try language.module.map { try data($0).base64EncodedString() } ?? ""
        let std = language == .zig ? try data("std.zip").base64EncodedString() : ""
        return (script, binary, std)
    }

    func load(_ tool: WasmTool, linker: Bool, checker: Bool) throws -> (module: Data, digest: String, sdk: Data?, splitSDK: Bool) {
        let installation = try read(tool)
        let meta = try installation.package(tool)
        if linker && tool.linkerDigest == nil { throw ToolError("Unsupported linker") }
        let name = checker ? "check.wasm" : linker ? "link.wasm" : "module.wasm"
        let expected = checker ? tool.checkerDigest : linker ? tool.linkerDigest : tool.moduleDigest
        guard let expected, meta.entries[name]?.digest == expected else {
            throw ToolError("Update the installed tool with: toolchain update \(tool.rawValue)")
        }
        let splitSDK = tool == .swift && meta.entries["link-sdk.bin"] != nil
        let sdkName = linker && splitSDK ? "link-sdk.bin" : tool.sdkName
        // An SDK-only update must also invalidate the worker's cached SDK.
        return (try meta.extract(name, from: installation.archive), expected + ":" + meta.digest,
                try sdkName.map { try meta.extract($0, from: installation.archive) }, splitSDK)
    }
}
#endif
