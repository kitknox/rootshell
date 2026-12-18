import Foundation
import UIKit

@MainActor
final class MarkdownDocument {
    nonisolated static let limit = 5 * 1024 * 1024
    let path: String
    let key: String
    let endpoint: FileEndpoint?
    private(set) var prompts = FileManagerPrompts()
    weak var controller: RexController?
    let session: String?
    var block: String?
    private let principal: EditPrincipal?
    private(set) var needsReload = false
    var scopedURL: URL?
    private var signature: String?
    private var checked = Date.distantPast

    static func accepts(_ path: String) -> Bool {
        ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }

    init(path: String, endpoint: FileEndpoint, scopedURL: URL? = nil) {
        let docs = URL.documentsDirectory.path
        #if targetEnvironment(macCatalyst)
            let location = path
        #else
            let location =
                endpoint.isLocal
                ? LocalShellSession.resolveContainerPath(path, currentDocumentsPath: docs) ?? path : path
        #endif
        self.path = location
        // A local terminal link is independent of its originating terminal.
        // Use the same persistent identity as a local File Manager preview.
        let endpoint: FileEndpoint = endpoint.isLocal && !endpoint.isSudo ? .local : endpoint
        self.endpoint = endpoint
        self.scopedURL = scopedURL
        let expected = FileConnectionPool.shared.expectedPrincipal(for: endpoint)
        principal = expected
        let identity = endpoint.isSudo ? "sudo:" + expected.key : expected.key
        let stablePath =
            endpoint.isLocal && location.hasPrefix(docs + "/")
            ? "Documents" + String(location.dropFirst(docs.count)) : location
        key = identity + "\n" + stablePath
        session = nil
        block = nil
    }

    init(path: String, controller: RexController, session: String, block: String) {
        self.path = path
        self.controller = controller
        self.session = session
        self.block = block
        endpoint = nil
        principal = nil
        key = "rex:" + controller.endpoint.storeKey + "\n" + path
    }

    func resetPrompts() {
        prompts.cancelAll()
        prompts = FileManagerPrompts()
    }

    func allowRetry() { needsReload = false }

    // Failed authentication can surface as an opaque transport error (including
    // EOF). Only retry known transient network failures during connection setup.
    private func fileSystem(_ endpoint: FileEndpoint) async throws -> FileSystemEndpoint {
        try Task.checkCancellation()
        guard !needsReload else { throw FileManagerConnectionError.cancelled }
        do {
            let connection = try await FileConnectionPool.shared.fileSystemAndPrincipal(
                for: endpoint, purpose: .browse, prompts: prompts)
            try Task.checkCancellation()
            guard connection.principal == principal else {
                throw RexActionFailure.refused(String(localized: "Account changed. Reopen this preview."))
            }
            return connection.fs
        } catch {
            if !Task.isCancelled, !endpoint.isLocal {
                switch error {
                case let network as URLError
                where [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(network.code):
                    break
                case SSHError.connectionTimeout:
                    break
                default: needsReload = true
                }
            }
            throw error
        }
    }

    func read(force: Bool) async throws -> Data? {
        if let controller, let session, let block {
            return try await controller.fileTransfer().previewData(
                path: path, sessionID: session, blockID: block, maxSize: Self.limit)
        }
        guard let endpoint else { throw RexError.closed }
        let fs = try await fileSystem(endpoint)
        let info = try await fs.info(path)
        let token = "\(info.size)-\(info.modified?.timeIntervalSince1970 ?? 0)"
        if !force, token == signature, Date.now.timeIntervalSince(checked) < 20 { return nil }
        let data = try await Self.contents(fs, path: path)
        signature = token
        checked = .now
        return data
    }

    nonisolated static func contents(_ fs: FileSystemEndpoint, path: String) async throws -> Data {
        let reader = try await fs.openReader(path)
        do {
            var data = Data()
            while true {
                try Task.checkCancellation()
                let chunk = try await reader.read(at: UInt64(data.count), length: 32768)
                if chunk.isEmpty { break }
                guard data.count + chunk.count <= limit else {
                    throw RexActionFailure.refused("Preview exceeds 5 MiB")
                }
                data.append(chunk)
            }
            try await reader.close()
            return data
        } catch {
            try? await reader.close()
            throw error
        }
    }

    func image(_ name: String) async throws -> String? {
        guard !name.hasPrefix("/"), !name.contains(":"), !name.contains("\\"),
            !name.split(separator: "/").contains(".."),
            let type = ["png": "png", "jpg": "jpeg", "jpeg": "jpeg", "gif": "gif", "webp": "webp"][
                (name as NSString).pathExtension.lowercased()]
        else { return nil }
        if let controller, let session, let block {
            let bytes = try await controller.fileTransfer().previewData(
                path: name, sessionID: session, blockID: block, maxSize: Self.limit, relativeTo: path)
            return "data:image/\(type);base64," + bytes.base64EncodedString()
        }
        guard let endpoint else { return nil }
        // Images should never start another interactive sign-in.
        guard FileConnectionPool.shared.isConnected(endpoint) else { return nil }
        let fs = try await fileSystem(endpoint)
        let parent = try await fs.realPath((path as NSString).deletingLastPathComponent)
        let file = try await fs.realPath((parent as NSString).appendingPathComponent(name))
        guard file.hasPrefix(parent == "/" ? "/" : parent + "/") else { return nil }
        let data = try await Self.contents(fs, path: file)
        return "data:image/\(type);base64," + data.base64EncodedString()
    }
}

// The user opts in to a specific origin. Never forward that consent to a redirect.
private nonisolated final class PreviewImageDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

extension MarkdownDocument {
    nonisolated enum ImageResponse: Sendable {
        case image(String)
        case redirect(URL)
    }

    nonisolated static func remoteImage(_ path: String) async throws -> ImageResponse {
        guard let url = URL(string: path), url.scheme == "https", url.host != nil,
            url.user == nil, url.password == nil
        else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(
            configuration: config, delegate: PreviewImageDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [301, 302, 303, 307, 308].contains(http.statusCode),
            let location = http.value(forHTTPHeaderField: "Location"),
            let next = URL(string: location, relativeTo: url)?.absoluteURL,
            next.scheme == "https", next.host != nil, next.user == nil, next.password == nil
        {
            return .redirect(next)
        }
        guard http.statusCode == 200,
            response.expectedContentLength <= Self.limit, let mime = response.mimeType,
            ["image/png", "image/jpeg", "image/gif", "image/webp", "image/svg+xml"].contains(mime)
        else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < Self.limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return .image("data:" + mime + ";base64," + data.base64EncodedString())
    }
}
