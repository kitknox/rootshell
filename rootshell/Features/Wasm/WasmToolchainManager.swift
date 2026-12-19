#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
import Foundation
import CryptoKit
import Compression

#if ENABLE_WASM
#error("Disable ROOTSHELL_ENABLE_WASM before enabling restricted developer tools")
#endif

nonisolated enum WasmTool: String, CaseIterable, Sendable {
    case esbuild, typescript

    var command: String { self == .typescript ? "tsc" : "esbuild" }
    var summary: String {
        self == .typescript ? "TypeScript compiler and language server" : "JavaScript, TypeScript and CSS bundler"
    }
    var file: URL { URL.applicationSupportDirectory.appending(path: "WasmTools/\(rawValue).plist") }
    var installed: Bool { FileManager.default.fileExists(atPath: file.path) }

    // Only reviewed module bytes can execute, even with a different development catalog.
    var moduleDigest: String {
        switch self {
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
        guard let e = entries[name], (1...80_000_000).contains(e.size),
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

    private var repository: URL {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["ROOTSHELL_DEVTOOLS_URL"],
           let url = URL(string: override), ["http", "https"].contains(url.scheme) { return url }
        return URL(string: "http://127.0.0.1:8080/wasm/")!
        #else
        return URL(string: "https://www.rootshell.com/wasm/")!
        #endif
    }

    private func fetch(_ path: String, limit: Int) async throws -> Data {
        let (url, response) = try await session.download(from: repository.appending(path: path))
        defer { try? FileManager.default.removeItem(at: url) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= limit else { throw ToolError("Invalid download for \(path)") }
        return try Data(contentsOf: url)
    }

    private nonisolated struct Catalog: Codable, Sendable {
        let json, signature: Data

        func verified() throws -> [String: WasmPackage] {
            #if DEBUG
            let keyName = "devtools-debug"
            #else
            // Deliberately absent until production distribution is approved.
            let keyName = "devtools-release"
            #endif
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
                  metadata.entries["module.wasm"]?.digest == tool.moduleDigest else {
                throw ToolError("Unapproved or damaged \(tool.rawValue) package")
            }
            return metadata
        }
    }

    private func downloadCatalog() async throws -> Catalog {
        let json = try await fetch("catalog.json", limit: 256_000)
        let signature = try await fetch("catalog.sig", limit: 64)
        return Catalog(json: json, signature: signature)
    }

    #if DEBUG && targetEnvironment(simulator)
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
        try await downloadCatalog().verified()
    }

    func install(_ tool: WasmTool) async throws -> String {
        guard installing.insert(tool).inserted else { throw ToolError("Installation already in progress") }
        defer { installing.remove(tool) }
        let catalog = try await downloadCatalog()
        guard let meta = try catalog.verified()[tool.rawValue],
              meta.version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              (1...40_000_000).contains(meta.size),
              meta.entries["module.wasm"]?.digest == tool.moduleDigest else { throw ToolError("No approved version") }
        let data = try await fetch("\(tool.rawValue)/\(meta.version)/package.zip", limit: meta.size)
        let install = Installation(catalog: catalog, archive: data)
        _ = try install.package(tool)
        _ = try meta.extract("module.wasm", from: data)
        if tool == .typescript { _ = try meta.extract("sdk.json", from: data) }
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

    func load(_ tool: WasmTool) throws -> (module: Data, sdk: Data?) {
        let installation = try read(tool)
        let meta = try installation.package(tool)
        return (try meta.extract("module.wasm", from: installation.archive),
                tool == .typescript ? try meta.extract("sdk.json", from: installation.archive) : nil)
    }
}
#endif
