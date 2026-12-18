//
//  RexFileTransfer.swift
//  rootshell
//
//  Files to and from the server's machine: uploads a terminal types the
//  paths of, single-file downloads from a terminal (cached by version),
//  directory listings, a local server's file access, and trees copied
//  through a temporary fs block for `rex cp`.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CryptoKit
import Foundation
import os

/// Hold access across the confirmation sheet, directory walk and upload.
/// Cancellation or dismissal releases the last reference too.
nonisolated final class RexFolderAccess: Sendable {
    let url: URL
    init?(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return nil }
        self.url = url
    }
    deinit { url.stopAccessingSecurityScopedResource() }
}

/// One file to send to a terminal.
nonisolated enum RexUploadSource: Sendable {
    case file(URL, name: String)
    case data(Data, name: String)
    case directory(URL, access: RexFolderAccess? = nil)

    var name: String {
        switch self {
        case .file(_, let name), .data(_, let name): return name
        case .directory(let url, _): return url.lastPathComponent
        }
    }

    var isDirectory: Bool {
        if case .directory = self { return true }
        return false
    }

    @concurrent func dropPlan() async throws -> RexTarPlan {
        let root = RexFileTransfer.safeFileName(name)
        switch self {
        case .file(let url, _):
            // Measure and read the same resolved file. A symlink's own size
            // says nothing about how much content its target contains.
            let plan = try RexTarPlan.make(sources: [url], recursive: false, rootName: root)
            guard case .file = plan.entries.first?.kind else { throw RexTarError.changed(url.path) }
            return plan
        case .directory(let url, _):
            let plan = try RexTarPlan.make(sources: [url], recursive: true, rootName: root)
            guard plan.entries.first?.kind == .directory else { throw RexTarError.changed(url.path) }
            return plan
        case .data(let data, _):
            let entry = RexTarEntry(name: root, kind: .data(data), mode: 0o600,
                                    modified: Date(), size: Int64(data.count))
            return RexTarPlan(entries: [entry], roots: 1)
        }
    }

    var size: Int {
        switch self {
        case .directory: return 0
        case .data(let data, _): return data.count
        case .file(let url, _):
            return ((try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.size] as? NSNumber)?.intValue ?? 0
        }
    }
}

/// How far a transfer has got, for a banner or a progress line.
nonisolated struct RexTransferProgress: Sendable {
    var fileIndex = 0
    var fileCount = 1
    var fileName = ""
    var bytes: Int64 = 0
    var total: Int64 = 0

    var fraction: Double { total > 0 ? min(1, Double(bytes) / Double(total)) : 0 }
}

/// The file methods over one connection to a server.
nonisolated struct RexFileTransfer: Sendable {
    let channel: RexControlChannel
    let transport: any RexTransport
    /// Names the server in cache keys.
    let serverKey: String
    /// Only a server on this Mac's own socket may grant file access.
    let isLocalSocket: Bool
    /// A session this client is attached to, to hold `rex cp`'s block.
    let sessionID: String?

    // MARK: - Uploads into a terminal

    /// Sends files to the terminal's machine. Once all have arrived the
    /// terminal types their paths, in order, as one paste.
    @discardableResult
    func upload(
        _ sources: [RexUploadSource],
        sessionID: String,
        blockID: String,
        useDrop: Bool,
        supportsTerminalFiles: Bool = false,
        progress: @escaping @Sendable (RexTransferProgress) -> Void
    ) async throws -> [String] {
        guard !sources.isEmpty else { return [] }
        defer { withExtendedLifetime(sources) {} }
        let refs: [Int: String]?
        var plans: [RexTarPlan] = []
        if useDrop, channel.revision >= 49,
           try RexDrop.useDrop(count: sources.count, includesDirectory: sources.contains(where: \.isDirectory),
                               supportsTerminalFiles: supportsTerminalFiles) {
            // Prepare before requesting short-lived references. The advertised
            // size and name must be those of the archive we actually write.
            var items: [RexDrop.Item] = []
            for source in sources {
                try Task.checkCancellation()
                let plan = try await source.dropPlan()
                guard let root = plan.entries.first else { throw RexTarError.missing(source.name) }
                items.append(.init(kind: source.isDirectory ? "directory" : "file",
                                   name: root.name, size: source.isDirectory ? nil : Int(root.size)))
                plans.append(plan)
            }
            let call = RexBlockCall(sessionId: sessionID, blockId: blockID, args: RexDrop(items: items), method: "drop")
            let result = try await Self.remote {
                try await channel.request("block.method", call, as: RexDropResult.self).value
            }
            refs = try result.references(count: items.count)
        } else {
            if let folder = sources.first(where: \.isDirectory) { throw RexTarError.directoryNeedsRecursive(folder.name) }
            refs = nil
        }
        // A target may already have some or all of the content.
        let indices = sources.indices.filter { refs == nil || refs?[$0] != nil }
        guard !indices.isEmpty else { return [] }
        let count = indices.count
        let batch = count > 1 ? UUID().uuidString.lowercased() : nil
        let totalBytes = indices.reduce(Int64(0)) {
            $0 + (refs == nil ? Int64(sources[$1].size) : plans[$1].size)
        }
        // A file's stream ends only when the whole batch has arrived, so
        // its result is collected after the last file is sent.
        let failure = OSAllocatedUnfairLock<Error?>(initialState: nil)
        var results: [Task<Void, Error>] = []
        // Cancelling drops them, which also wakes a write or a wait on one.
        let streams = OSAllocatedUnfairLock<[RexDataStream]>(initialState: [])
        var sentBefore: Int64 = 0
        do {
            try await withTaskCancellationHandler {
                // Redeem every requested ref before writing the first archive.
                // A reader services each stream while the others are opened.
                var opened: [RexDataStream] = []
                for index in indices {
                    try Task.checkCancellation()
                    if let early = failure.withLock({ $0 }) { throw early }
                    let source = sources[index]
                    let ticket = try await Self.remote {
                        if let ref = refs?[index] {
                            let connect = RexDataConnect(sessionId: sessionID, blockId: blockID,
                                                         dataRefId: ref, subprotocol: RexBytes.subprotocol)
                            return try await channel.request("data.connect", connect, as: RexTransferTicket.self).value
                        }
                        let begin = RexUploadBegin(
                            ref: RexTransferRef.upload(), name: source.name, size: source.size,
                            batch: batch, index: batch == nil ? nil : index, count: batch == nil ? nil : count
                        )
                        return try await channel.request(
                            RexTerminalMethod.uploadBegin, RexBlockCall(sessionId: sessionID, blockId: blockID, args: begin),
                            as: RexTransferTicket.self
                        ).value
                    }
                    let stream = try await RexDataStream.open(transport: transport, ticket: ticket.ticket, subprotocol: RexBytes.subprotocol)
                    streams.withLock { $0.append(stream) }
                    try Task.checkCancellation()
                    results.append(Task.detached {
                        do { try await stream.awaitBytesResult() } catch {
                            failure.withLock { if $0 == nil { $0 = error } }
                            throw error
                        }
                    })
                    opened.append(stream)
                }
                for (position, index) in indices.enumerated() {
                    try Task.checkCancellation()
                    if let early = failure.withLock({ $0 }) { throw early }
                    let stream = opened[position]
                    let source = sources[index]
                    let name = source.name
                    let base = sentBefore
                    let report: @Sendable (Int64) -> Void = { sent in
                        progress(RexTransferProgress(fileIndex: position, fileCount: count, fileName: name, bytes: base + sent, total: totalBytes))
                    }
                    report(0)
                    if refs != nil {
                        let plan = plans[index]
                        try await RexTarWriter.write(plan, to: { try await stream.write($0) }, progress: report)
                    } else {
                        try await Self.send(source, over: stream, progress: report)
                    }
                    sentBefore += refs == nil ? Int64(source.size) : plans[index].size
                    stream.endInput()
                }
                for result in results { try await result.value }
            } onCancel: {
                streams.withLock { $0.forEach { $0.drop() } }
            }
        } catch {
            streams.withLock { $0.forEach { $0.drop() } }
            results.forEach { $0.cancel() }
            // The server's code says more than a write that failed after it.
            if let early = failure.withLock({ $0 }) { throw early }
            throw error
        }
        return indices.map { sources[$0].name }
    }

    @concurrent nonisolated private static func send(
        _ source: RexUploadSource,
        over stream: RexDataStream,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let chunk = RexTarWriter.messageSize
        var sent: Int64 = 0
        switch source {
        case .directory(let url, _): throw RexTarError.directoryNeedsRecursive(url.path)
        case .data(let data, _):
            var offset = data.startIndex
            while offset < data.endIndex {
                try Task.checkCancellation()
                let end = min(offset + chunk, data.endIndex)
                try await stream.write(Data(data[offset..<end]))
                sent += Int64(end - offset)
                offset = end
                progress(sent)
            }
        case .file(let url, _):
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            while let piece = try handle.read(upToCount: chunk), !piece.isEmpty {
                try Task.checkCancellation()
                try await stream.write(piece)
                sent += Int64(piece.count)
                progress(sent)
            }
        }
    }

    // MARK: - Downloads from a terminal

    /// A terminal's file on this device. With `cache`, a copy whose version
    /// the server still reports is reused. Refuses a file over `maxSize`.
    func downloadTerminalFile(
        path: String,
        sessionID: String,
        blockID: String,
        cache: Bool,
        maxSize: Int? = nil, relativeTo: String? = nil
    ) async throws -> URL {
        try await terminalDownload(path: path, sessionID: sessionID, blockID: blockID, cache: cache,
                                   maxSize: maxSize, relativeTo: relativeTo).file
    }

    func absolutePreviewPath(_ path: String, sessionID: String, blockID: String) async throws -> String {
        if path.hasPrefix("/") { return FileTransferLogic.normalize(path) }
        let parent = (path as NSString).deletingLastPathComponent
        let directory = try await listDirectory(parent.isEmpty ? "." : parent, sessionID: sessionID, blockID: blockID)
        guard directory.status == "ok", directory.path.hasPrefix("/") else {
            throw RexActionFailure.refused(String(localized: "Could not resolve the Markdown file’s directory."))
        }
        return (directory.path as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    @concurrent nonisolated func previewData(path: String, sessionID: String, blockID: String,
                                             maxSize: Int, relativeTo: String? = nil) async throws -> Data {
        let download = try await terminalDownload(path: path, sessionID: sessionID, blockID: blockID,
                                                   cache: true, maxSize: maxSize, relativeTo: relativeTo)
        defer {
            if let folder = download.temporaryFolder { try? FileManager.default.removeItem(at: folder) }
        }
        let file = try FileHandle(forReadingFrom: download.file)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxSize + 1) ?? Data()
        guard data.count <= maxSize else { throw RexActionFailure.refused(String(localized: "File is too large to preview")) }
        return data
    }

    private func terminalDownload(path: String, sessionID: String, blockID: String, cache: Bool,
                                  maxSize: Int?, relativeTo: String?) async throws -> (file: URL, temporaryFolder: URL?) {
        let cachePath = relativeTo.map { "asset:\($0)\n\(path)" } ?? path
        let cacheFolder = cache ? Self.cacheFolder(for: "\(serverKey)\n\(blockID)\n\(cachePath)") : nil
        let kept = cacheFolder.flatMap(Self.cachedCopy(in:))
        let begin = try await Self.remote {
            try await channel.request(
                RexTerminalMethod.downloadBegin,
                RexBlockCall(sessionId: sessionID, blockId: blockID, args: RexDownloadBegin(
                    ref: RexTransferRef.download(), path: path, ifNoneMatch: kept?.version, relativeTo: relativeTo)),
                as: RexDownloadTicket.self
            ).value
        }
        if begin.notModified == true, let kept {
            if let maxSize {
                guard let size = try kept.file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxSize else {
                    throw RexActionFailure.refused(String(localized: "File is too large to preview"))
                }
            }
            return (kept.file, nil)
        }
        if let maxSize, let size = begin.size, size > maxSize {
            throw RexActionFailure.refused(String(localized: "\(begin.name) is too large to preview (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))"))
        }
        guard let ticket = begin.ticket else { throw RexActionFailure.failed(String(localized: "The server sent no download ticket")) }
        let safeName = Self.safeFileName(begin.name)
        let permanent = begin.version == nil ? nil : cacheFolder
        let file = try await Self.download(
            ticket: ticket, name: safeName, cacheFolder: permanent,
            version: begin.version, expectedSize: begin.size, maxSize: maxSize, over: transport)
        return (file, permanent == nil ? file.deletingLastPathComponent().deletingLastPathComponent() : nil)
    }

    // A folder holds `meta`, the file under `file/`, and partial downloads
    // under `parts/`, so no name from the server meets the bookkeeping.
    nonisolated private static let cacheMeta = "meta"
    /// Two downloads of one file publish one at a time.
    nonisolated private static let publishing = OSAllocatedUnfairLock()

    nonisolated private static func cacheFolder(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RexFiles/\(digest)", isDirectory: true)
    }

    nonisolated private static func cachedCopy(in folder: URL) -> (version: String, file: URL)? {
        guard let meta = try? String(contentsOf: folder.appendingPathComponent(cacheMeta), encoding: .utf8) else { return nil }
        let lines = meta.split(separator: "\n", maxSplits: 1).map(String.init)
        guard lines.count == 2 else { return nil }
        let file = folder.appendingPathComponent("file").appendingPathComponent(lines[1])
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return (lines[0], file)
    }

    nonisolated static func safeFileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return cleaned.isEmpty || cleaned == "." || cleaned == ".." ? "download" : cleaned
    }

    /// Writes a bytes stream to `folder/name`, replacing an older copy only
    /// once the whole file arrived. Stops past `maxSize` bytes.
    /// Only a whole, versioned copy goes to `cacheFolder`; anything else gets
    /// a folder of its own.
    @concurrent nonisolated private static func download(
        ticket: String,
        name: String,
        cacheFolder: URL?,
        version: String?,
        expectedSize: Int?,
        maxSize: Int?,
        over transport: any RexTransport
    ) async throws -> URL {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("RexOpen", isDirectory: true)
        let parts = (cacheFolder ?? scratch).appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        let partial = parts.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw RexActionFailure.failed(String(localized: "Could not save \(name) on this device"))
        }
        defer { try? FileManager.default.removeItem(at: partial) }
        let stream = try await RexDataStream.open(transport: transport, ticket: ticket, subprotocol: RexBytes.subprotocol)
        var received = 0
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try await withTaskCancellationHandler {
                while let chunk = try await stream.nextBytes() {
                    try Task.checkCancellation()
                    received += chunk.count
                    if let maxSize, received > maxSize {
                        throw RexActionFailure.refused(String(localized: "\(name) is too large to preview"))
                    }
                    if !chunk.isEmpty { try handle.write(contentsOf: chunk) }
                }
            } onCancel: {
                stream.drop()
            }
        } catch {
            stream.drop()
            try? FileManager.default.removeItem(at: partial)
            if let refusal = error as? RexActionFailure { throw refusal }
            throw RexActionFailure.failed(String(localized: "The download of \(name) stopped: \(Self.describe(error))"))
        }
        // A stream that closed normally can still differ from the size the
        // server opened, such as a file that changed meanwhile: not shown.
        if let expectedSize, expectedSize != received {
            try? FileManager.default.removeItem(at: partial)
            throw RexActionFailure.failed(String(localized: "\(name) changed while it was downloading. Try again."))
        }
        let kept = version != nil ? cacheFolder : nil
        let folder = kept ?? scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let files = folder.appendingPathComponent("file", isDirectory: true)
        let file = files.appendingPathComponent(name)
        try publishing.withLock {
            // One file at a time; another download's partial is its own.
            try? FileManager.default.removeItem(at: files)
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: partial, to: file)
            if kept != nil, let version {
                try? Data("\(version)\n\(name)".utf8).write(to: folder.appendingPathComponent(cacheMeta))
            }
        }
        return file
    }

    // MARK: - Listings and access

    func listDirectory(_ path: String, sessionID: String, blockID: String) async throws -> RexListDirResult {
        return try await Self.remote {
            try await channel.request(
                RexTerminalMethod.listDir,
                RexBlockCall(sessionId: sessionID, blockId: blockID, args: RexListDir(path: path)),
                as: RexListDirResult.self
            ).value
        }
    }

    /// For a server on this Mac: which of `paths` it can read now. Only
    /// its own socket may ask.
    func grantFileAccess(_ paths: [String]) async throws -> Set<String> {
        guard isLocalSocket else { return [] }
        var readable = Set<String>()
        for start in stride(from: 0, to: paths.count, by: 256) {
            let slice = paths[start..<min(start + 256, paths.count)]
            let result = try await Self.remote {
                try await channel.request(
                    RexGrantFileAccess.method,
                    RexGrantFileAccess(files: slice.map { RexGrantFileAccess.File(path: $0) }),
                    as: RexGrantFileAccessResult.self
                ).value
            }
            readable.formUnion(result.files.filter(\.isReadable).map(\.path))
        }
        return readable
    }

    // MARK: - Trees through the fs block

    /// Sends local files and directories to `remote` by cp's rules.
    /// Returns the destination as the server names it.
    func copyToServer(
        _ sources: [URL],
        remote: String,
        recursive: Bool,
        progress: @escaping @Sendable (RexTransferProgress) -> Void
    ) async throws -> String {
        // A large tree takes a while to walk.
        let plan = try await Task.detached { try RexTarPlan.make(sources: sources, recursive: recursive) }.value
        return try await withFSBlock { sessionID, blockID in
            let begin = try await Self.remote {
                try await channel.request(
                    RexFSMethod.uploadBegin,
                    RexBlockCall(sessionId: sessionID, blockId: blockID, args: RexFSUploadBegin(
                        ref: RexTransferRef.upload(), path: remote, roots: plan.roots,
                        entries: plan.entries.count, size: plan.size)),
                    as: RexFSUploadTicket.self
                ).value
            }
            let stream = try await RexDataStream.open(transport: transport, ticket: begin.ticket, subprotocol: RexBytes.subprotocol)
            let result = Task.detached { try await stream.awaitBytesResult() }
            let total = plan.size
            let entries = plan.entries.count
            let destination = begin.path
            do {
                try await withTaskCancellationHandler {
                    try await RexTarWriter.write(plan, to: { try await stream.write($0) }) { sent in
                        progress(RexTransferProgress(fileCount: entries, fileName: destination, bytes: sent, total: total))
                    }
                    stream.endInput()
                    try await result.value
                } onCancel: {
                    stream.drop()
                }
            } catch {
                stream.drop()
                result.cancel()
                // The server's code says more than a write that failed after it.
                if case .failure(let ended as RexBytesStreamError) = await result.result { throw ended }
                throw error
            }
            return begin.path
        }
    }

    /// Brings server files and directories to `local` by cp's rules. Nothing
    /// appears there until the whole tar arrived and checked out.
    func copyFromServer(
        _ remote: [String],
        to local: URL,
        recursive: Bool,
        progress: @escaping @Sendable (RexTransferProgress) -> Void
    ) async throws {
        var isDirectory: ObjCBool = false
        let destinationIsDirectory = FileManager.default.fileExists(atPath: local.path, isDirectory: &isDirectory) && isDirectory.boolValue
        let holder = destinationIsDirectory ? local : local.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: holder.path) else { throw RexTarError.missing(holder.path) }

        try await withFSBlock { sessionID, blockID in
            let begin = try await Self.remote {
                try await channel.request(
                    RexFSMethod.downloadBegin,
                    RexBlockCall(sessionId: sessionID, blockId: blockID, args: RexFSDownloadBegin(
                        ref: RexTransferRef.download(), paths: remote, recursive: recursive)),
                    as: RexFSDownloadTicket.self,
                    timeout: .seconds(120)
                ).value
            }
            guard destinationIsDirectory || begin.roots == 1 else {
                throw RexActionFailure.refused(String(localized: "\(local.path) is not a directory"))
            }
            let staging = holder.appendingPathComponent(".rex-cp-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: staging) }
            let reader = RexTarReader(root: staging, maxEntries: begin.entries, maxSize: begin.size)
            let stream = try await RexDataStream.open(transport: transport, ticket: begin.ticket, subprotocol: RexBytes.subprotocol)
            // Nothing is ours to send.
            stream.endInput()
            let entries = begin.entries
            let total = begin.size
            let destination = local.path
            do {
                try await withTaskCancellationHandler {
                    try await Self.receive(stream, into: reader) { written in
                        progress(RexTransferProgress(fileCount: entries, fileName: destination, bytes: written, total: total))
                    }
                } onCancel: {
                    stream.drop()
                }
            } catch {
                stream.drop()
                throw error
            }
            // An archive that ends cleanly can still hold less than announced.
            guard reader.topLevel.count == begin.roots, reader.entryCount == begin.entries,
                  reader.bytesWritten == begin.size else {
                throw RexTarError.incomplete
            }
            let roots = reader.topLevel.map { staging.appendingPathComponent($0) }
            let targets = destinationIsDirectory
                ? roots.map { local.appendingPathComponent($0.lastPathComponent) }
                : [local]
            // Check every clash first, so a mismatch changes nothing. A copy
            // cancelled before the first merge changes nothing either.
            try Task.checkCancellation()
            for (source, target) in zip(roots, targets) { try Self.checkMerge(source, into: target) }
            // Folders already here keep their mode and time; only new ones take the archive's.
            let placed = Dictionary(firstWins: zip(reader.topLevel, targets))
            let created = reader.directories.compactMap { directory -> (URL, UInt32, Date)? in
                let parts = directory.name.split(separator: "/", maxSplits: 1).map(String.init)
                guard let base = placed[parts[0]] else { return nil }
                let destination = parts.count > 1 ? base.appendingPathComponent(parts[1]) : base
                if FileManager.default.fileExists(atPath: destination.path) { return nil }
                return (destination, directory.mode, directory.modified)
            }
            try Task.checkCancellation()
            for (source, target) in zip(roots, targets) { try Self.merge(source, into: target) }
            // Modes last, deepest first: a read-only folder could not have been filled.
            for (destination, mode, modified) in created.reversed() {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: NSNumber(value: mode), .modificationDate: modified],
                    ofItemAtPath: destination.path)
            }
        }
    }

    @concurrent nonisolated private static func receive(
        _ stream: RexDataStream,
        into reader: RexTarReader,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        while let chunk = try await stream.nextBytes() {
            try Task.checkCancellation()
            guard !chunk.isEmpty else { continue }
            try reader.consume(chunk)
            progress(reader.bytesWritten)
        }
        try reader.finish()
    }

    /// Creates the detached block `rex cp` copies through, and closes it after.
    private func withFSBlock<T>(
        _ body: (_ sessionID: String, _ blockID: String) async throws -> T
    ) async throws -> T {
        guard let sessionID else {
            throw RexActionFailure.refused(String(localized: "Attach to a session on this server first"))
        }
        let created = try await Self.remote {
            try await channel.request(
                "session.new_block",
                RexNewBlock(sessionId: sessionID, flavor: RexFSMethod.flavor, options: .init(workingDir: "~"), label: "rex cp"),
                as: RexNewBlockResult.self
            ).value
        }
        guard let blockID = created.blockId else { throw RexActionFailure.failed(String(localized: "The server made no fs block")) }
        do {
            let value = try await body(sessionID, blockID)
            _ = channel.send("block.close", RexDetachedBlockClose(sessionId: sessionID, blockId: blockID))
            return value
        } catch {
            _ = channel.send("block.close", RexDetachedBlockClose(sessionId: sessionID, blockId: blockID))
            throw error
        }
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool? {
        guard let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType else { return nil }
        return type == .typeDirectory
    }

    nonisolated private static func checkMerge(_ source: URL, into target: URL) throws {
        try Task.checkCancellation()
        guard let targetIsDirectory = isDirectory(target) else { return }
        let sourceIsDirectory = isDirectory(source) ?? false
        guard sourceIsDirectory == targetIsDirectory else {
            throw RexActionFailure.refused(sourceIsDirectory
                ? String(localized: "\(target.path) is a file, and a directory would replace it")
                : String(localized: "\(target.path) is a directory, and a file would replace it"))
        }
        guard sourceIsDirectory else { return }
        for child in try FileManager.default.contentsOfDirectory(atPath: source.path) {
            try checkMerge(source.appendingPathComponent(child), into: target.appendingPathComponent(child))
        }
    }

    /// A file replaces a file; a directory merges into one, leaving what
    /// was not sent.
    nonisolated private static func merge(_ source: URL, into target: URL) throws {
        guard let targetIsDirectory = isDirectory(target) else {
            try FileManager.default.moveItem(at: source, to: target)
            return
        }
        if targetIsDirectory, isDirectory(source) == true {
            for child in try FileManager.default.contentsOfDirectory(atPath: source.path) {
                try merge(source.appendingPathComponent(child), into: target.appendingPathComponent(child))
            }
            return
        }
        _ = try FileManager.default.replaceItemAt(target, withItemAt: source)
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
    }

    /// A server's refusal as the message it gave.
    static func remote<T>(_ call: () async throws -> T) async throws -> T {
        do { return try await call() } catch let remote as RexRemoteError {
            throw RexActionFailure.refused(remote.message)
        }
    }
}
