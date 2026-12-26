//
//  SCPTransfer.swift
//  rootshell
//
//  SFTP-based file transfer implementation for the native SCP command
//

import Foundation
import Citadel
import NIOCore
import NIOFoundationCompat
import NIOSSH
import os.log

/// Progress state for SCP transfers
struct SCPTransferProgress: Sendable {
    enum State: Sendable {
        case connecting
        case authenticating
        case enumerating
        case transferring(currentFile: String)
        case completed
        case failed(Error)
    }

    var state: State
    var currentFile: String = ""
    var currentFileIndex: Int = 0
    var totalFiles: Int = 0
    var bytesTransferred: Int64 = 0
    var totalBytes: Int64 = 0
    var startTime: Date = Date()

    var percentComplete: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(bytesTransferred) / Double(totalBytes) * 100
    }

    var throughput: Double {  // bytes/second
        let elapsed = Date().timeIntervalSince(startTime)
        guard elapsed > 0 else { return 0 }
        return Double(bytesTransferred) / elapsed
    }

    static var initial: SCPTransferProgress {
        SCPTransferProgress(state: .connecting)
    }
}

/// Error types for SCP transfers
enum SCPError: LocalizedError {
    case connectionFailed(host: String, underlying: Error?)
    case authenticationFailed(host: String)
    case fileNotFound(path: String)
    case permissionDenied(path: String)
    case directoryNotEmpty(path: String)
    case transferFailed(file: String, reason: String)
    case invalidPath(String)
    case remoteGlobFailed(pattern: String)
    case recursiveRequiredForDirectory(path: String)
    case localIOError(path: String, underlying: Error?)
    case noMatchingFiles(pattern: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .connectionFailed(let host, _):
            return "Failed to connect to \(host)"
        case .authenticationFailed(let host):
            return "Authentication failed for \(host)"
        case .fileNotFound(let path):
            return "No such file or directory: \(path)"
        case .permissionDenied(let path):
            return "Permission denied: \(path)"
        case .directoryNotEmpty(let path):
            return "Directory not empty: \(path)"
        case .transferFailed(let file, let reason):
            return "Transfer failed for \(file): \(reason)"
        case .invalidPath(let path):
            return "Invalid path: \(path)"
        case .remoteGlobFailed(let pattern):
            return "Failed to expand pattern: \(pattern)"
        case .recursiveRequiredForDirectory(let path):
            return "\(path) is a directory (use -r flag)"
        case .localIOError(let path, _):
            return "I/O error for \(path)"
        case .noMatchingFiles(let pattern):
            return "No files match pattern: \(pattern)"
        case .cancelled:
            return "Transfer cancelled"
        }
    }

    /// Whether this error should show failure animation
    var showsFailureAnimation: Bool {
        switch self {
        case .cancelled: return false
        default: return true
        }
    }

    /// Map from SFTP error to SCPError
    static func from(sftpError: Error, path: String) -> SCPError {
        let description = String(describing: sftpError).lowercased()

        if description.contains("no such file") || description.contains("enoent") || description.contains("not found") {
            return .fileNotFound(path: path)
        } else if description.contains("permission denied") || description.contains("eacces") {
            return .permissionDenied(path: path)
        } else if description.contains("not empty") {
            return .directoryNotEmpty(path: path)
        } else if description.contains("is a directory") {
            return .recursiveRequiredForDirectory(path: path)
        }

        return .transferFailed(file: path, reason: sftpError.localizedDescription)
    }
}

/// Handles file transfers using SFTP (used by native SCP command)
@MainActor
final class SCPTransfer {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SCPTransfer")

    /// Progress emission throttling
    private let progressEmitInterval: TimeInterval = 0.1  // 100ms minimum between updates
    private let progressEmitBytesInterval: Int64 = 512 * 1024  // Or every 512KB
    private var lastProgressEmit: Date = .distantPast
    private var lastProgressBytes: Int64 = 0

    let command: SCPParsedCommand
    let config: SSHConfig
    /// Relative local paths resolve here. The process cwd is not the pane's.
    let localWorkingDirectory: String

    private var sshClient: SSHClient?
    private var jumpClient: SSHClient?
    private var sftpClient: SFTPClient?
    private var isCancelled = false
    private var transferTask: Task<Void, Never>?
    private var progress: SCPTransferProgress = .initial

    /// Enforce the invoking session's roots for expanded transfer paths,
    /// including members of recursive uploads and download destinations.
    var validateLocalPath: ((String) throws -> Void)?

    // Callbacks
    var onOutput: (@Sendable (String) -> Void)?
    var onComplete: ((Result<Void, Error>) -> Void)?
    var onProgress: ((SCPTransferProgress) -> Void)?
    var onHostKeyValidation: ((HostKeyValidationRequest) async -> HostKeyValidationResult)?
    /// Keyboard-interactive (RFC 4256) challenge callback (2FA/OTP/PAM). nil = cancel.
    var onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)?

    init(command: SCPParsedCommand, config: SSHConfig, localWorkingDirectory: String) {
        self.command = command
        self.config = config
        self.localWorkingDirectory = localWorkingDirectory
    }

    /// Start the file transfer with terminal callbacks.
    func start() async {
        do {
            try await run()
            onComplete?(.success(()))
        } catch {
            let failure: Error = isCancelled || error is CancellationError ? SCPError.cancelled : error
            updateProgress(.failed(failure))
            onComplete?(.failure(failure))
        }
    }

    /// Awaitable transfer for clients without a terminal or progress UI.
    func run() async throws {
        defer { cleanup() }
        try Task.checkCancellation()
        updateProgress(.connecting)
        try await connectSSH()
        try Task.checkCancellation()

        updateProgress(.authenticating)
        guard let client = sshClient else {
            throw SCPError.connectionFailed(host: config.host, underlying: nil)
        }
        sftpClient = try await client.openSFTP()
        try Task.checkCancellation()
        try await performTransfer()
        updateProgress(.completed)
    }

    /// Start the transfer asynchronously in a cancellable Task
    func startAsync() {
        transferTask = Task { @MainActor in
            await start()
        }
    }

    /// Cancel the transfer - clears callbacks and marks cancelled
    /// Note: NIO doesn't support forcible cancellation of in-flight operations.
    /// The network transfer may continue briefly but no callbacks will fire.
    func cancel() {
        Self.logger.info("SCP transfer cancel() called")

        // Mark cancelled FIRST
        isCancelled = true

        // Clear all callbacks so nothing can fire after cancel
        // This is the key - even if transfer continues, user won't see it
        onOutput = nil
        onProgress = nil
        onComplete = nil

        // Cancel the Swift Task (cooperative cancellation)
        // This will cause Task.checkCancellation() to throw on next check
        transferTask?.cancel()
        transferTask = nil

        // Don't forcibly close connections here - it causes NIO crashes
        // The cleanup() method will be called when the transfer loop exits
        // Either from checkCancellation() throwing, or from operation errors
    }

    // MARK: - SSH Connection

    private func connectSSH() async throws {
        Self.logger.info("Connecting to \(self.config.host):\(self.config.port) for SCP transfer")

        let result = try await SSHConnectionHelper.connect(
            config: config,
            onHostKeyValidation: onHostKeyValidation,
            onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
        )
        self.sshClient = result.client
        self.jumpClient = result.jumpClient
    }

    // MARK: - File Transfer

    private func performTransfer() async throws {
        guard let sftp = sftpClient else {
            throw SCPError.connectionFailed(host: config.host, underlying: nil)
        }

        // Reset progress tracking for fresh throttling state
        resetProgressTracking()

        switch command.direction {
        case .upload:
            try await performUpload(sftp: sftp)
        case .download:
            try await performDownload(sftp: sftp)
        }
    }

    private func performUpload(sftp: SFTPClient) async throws {
        guard case .remote(_, _, let rawRemotePath) = command.destination else {
            throw SCPError.invalidPath("Destination must be remote for upload")
        }

        // Expand tilde in remote path (~ -> /home/user)
        let remotePath = try await expandRemotePath(sftp: sftp, path: rawRemotePath)

        // Check if remote destination is an existing directory
        // Matches standard scp: "scp file host:/tmp" uploads to /tmp/file
        let remoteIsDirectory: Bool
        do {
            let attrs = try await sftp.getAttributes(at: remotePath)
            remoteIsDirectory = isDirectory(attrs)
        } catch {
            remoteIsDirectory = false
        }

        try Self.requireDirectory(sourceCount: command.sources.count, isDirectory: remoteIsDirectory)

        // Collect all files to upload
        var filesToUpload: [(localPath: String, remotePath: String)] = []

        for source in command.sources {
            guard case .local(let localPath) = source else { continue }

            let expandedPath = Self.expandLocalPath(localPath, relativeTo: localWorkingDirectory)
            let fileManager = FileManager.default

            // Check if source exists
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: expandedPath, isDirectory: &isDirectory) else {
                throw SCPError.fileNotFound(path: localPath)
            }

            if isDirectory.boolValue {
                guard command.recursive else {
                    throw SCPError.recursiveRequiredForDirectory(path: localPath)
                }
                // Enumerate directory recursively. Members have one slash after
                // the root, so `dir/` must lose its own to keep `dir/file`.
                var root = expandedPath
                while root.count > 1, root.hasSuffix("/") { root.removeLast() }
                let files = try Self.enumerateLocalDirectory(root, validate: validateLocalPath)
                let baseName = (root as NSString).lastPathComponent
                for file in files {
                    let relativePath = String(file.dropFirst(root.count))
                    let destPath = joinRemotePath(remotePath, baseName + relativePath)
                    filesToUpload.append((file, destPath))
                }
            } else {
                // Single file
                let fileName = (expandedPath as NSString).lastPathComponent
                let destPath = remoteIsDirectory || remotePath.hasSuffix("/") || remotePath == "." ?
                    joinRemotePath(remotePath, fileName) : remotePath
                filesToUpload.append((expandedPath, destPath))
            }
        }

        guard !filesToUpload.isEmpty else {
            throw SCPError.noMatchingFiles(pattern: command.sources.first?.path ?? "")
        }

        try Self.requireUniqueTargets(filesToUpload.map(\.remotePath))

        // Calculate total size
        let fileManager = FileManager.default
        progress.totalFiles = filesToUpload.count
        var totalSize: Int64 = 0
        for (localPath, _) in filesToUpload {
            if let attrs = try? fileManager.attributesOfItem(atPath: localPath),
               let size = attrs[.size] as? Int64 {
                totalSize += size
            }
        }
        progress.totalBytes = totalSize
        progress.startTime = Date()

        // Upload each file
        for (index, (localPath, remotePath)) in filesToUpload.enumerated() {
            try Task.checkCancellation()

            progress.currentFileIndex = index + 1
            progress.currentFile = (localPath as NSString).lastPathComponent
            updateProgress(.transferring(currentFile: progress.currentFile))

            try await uploadFile(sftp: sftp, localPath: localPath, remotePath: remotePath)
        }
    }

    private func performDownload(sftp: SFTPClient) async throws {
        guard case .local(let localPath) = command.destination else {
            throw SCPError.invalidPath("Destination must be local for download")
        }

        let expandedLocalPath = Self.expandLocalPath(localPath, relativeTo: localWorkingDirectory)

        var isDir: ObjCBool = false
        let destinationIsDirectory = FileManager.default.fileExists(atPath: expandedLocalPath, isDirectory: &isDir) && isDir.boolValue
        try Self.requireDirectory(sourceCount: command.sources.count, isDirectory: destinationIsDirectory)

        // Collect all files to download
        var filesToDownload: [(remotePath: String, localPath: String, size: UInt64)] = []

        for source in command.sources {
            guard case .remote(_, _, let remotePath) = source else { continue }

            // Expand tilde in remote path (~ -> /home/user)
            let expandedRemotePath = try await expandRemotePath(sftp: sftp, path: remotePath)

            // Expand globs if present
            let paths: [String]
            if containsGlob(expandedRemotePath) {
                updateProgress(.enumerating)
                paths = try await expandRemoteGlob(sftp: sftp, pattern: expandedRemotePath)
                guard !paths.isEmpty else {
                    throw SCPError.noMatchingFiles(pattern: remotePath)
                }
            } else {
                paths = [expandedRemotePath]
            }

            try Self.requireDirectory(sourceCount: paths.count, isDirectory: destinationIsDirectory)
            for path in paths {
                try Task.checkCancellation()

                // Get file attributes to check if directory and get size
                let attrs: SFTPFileAttributes
                do {
                    attrs = try await sftp.getAttributes(at: path)
                } catch {
                    throw SCPError.from(sftpError: error, path: path)
                }

                // Check if it's a directory using permissions (no direct type field)
                let isDir = isDirectory(attrs)

                if isDir {
                    guard command.recursive else {
                        throw SCPError.recursiveRequiredForDirectory(path: path)
                    }
                    // Enumerate directory recursively
                    updateProgress(.enumerating)
                    let files = try await enumerateRemoteDirectory(sftp: sftp, path: path)
                    let baseName = (path as NSString).lastPathComponent
                    for (filePath, fileSize) in files {
                        let relativePath = String(filePath.dropFirst(path.count))
                        let destPath = joinLocalPath(expandedLocalPath, baseName + relativePath)
                        filesToDownload.append((filePath, destPath, fileSize))
                    }
                } else {
                    // Single file
                    let fileName = (path as NSString).lastPathComponent
                    var destPath: String
                    if destinationIsDirectory || expandedLocalPath.hasSuffix("/") {
                        destPath = joinLocalPath(expandedLocalPath, fileName)
                    } else {
                        destPath = expandedLocalPath
                    }
                    filesToDownload.append((path, destPath, attrs.size ?? 0))
                }
            }
        }

        guard !filesToDownload.isEmpty else {
            throw SCPError.noMatchingFiles(pattern: command.sources.first?.path ?? "")
        }

        try Self.requireUniqueTargets(filesToDownload.map(\.localPath))
        for file in filesToDownload { try validateLocalPath?(file.localPath) }

        // Calculate total size
        progress.totalFiles = filesToDownload.count
        progress.totalBytes = filesToDownload.saturatingByteTotal { $0.size }
        progress.startTime = Date()

        // Download each file
        for (index, (remotePath, localPath, _)) in filesToDownload.enumerated() {
            try Task.checkCancellation()

            progress.currentFileIndex = index + 1
            progress.currentFile = (remotePath as NSString).lastPathComponent
            updateProgress(.transferring(currentFile: progress.currentFile))

            try await downloadFile(sftp: sftp, remotePath: remotePath, localPath: localPath)
        }
    }

    static func requireDirectory(sourceCount: Int, isDirectory: Bool) throws {
        if sourceCount > 1 && !isDirectory {
            throw SCPError.invalidPath("Multiple sources require an existing destination directory")
        }
    }

    private static func requireUniqueTargets(_ targets: [String]) throws {
        guard Set(targets).count == targets.count else {
            throw SCPError.invalidPath("Multiple sources have the same destination")
        }
    }

    // MARK: - Single File Transfer

    /// Both directions copy and preserve attributes using the same open
    /// descriptors. No second path lookup after the local path checks.
    private func copyContents(file: SFTPFile, handle: FileHandle) async throws {
        let local = PipelinedTransfer.LocalFile(descriptor: handle.fileDescriptor, ownsDescriptor: false)
        let remote = PipelinedTransfer.SendableSFTPFile(file: file)
        let base = progress.bytesTransferred
        let update: @MainActor (Int64) -> Void = { bytes in
            self.progress.bytesTransferred = base + bytes
            self.emitProgress()
        }
        switch command.direction {
        case .upload:
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else {
                throw PipelinedTransfer.LocalIOError(underlying: POSIXError.current)
            }
            try await PipelinedTransfer.copy(from: local, to: remote, size: UInt64(exactly: info.st_size),
                                             options: command.transferOptions, onProgress: update)
            if command.preserveTimestamps {
                let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
                _ = try await remote.applyAttributes(mode: UInt32(info.st_mode), modified: modified)
            }
        case .download:
            let attrs = try? await file.readAttributes()
            try await PipelinedTransfer.copy(from: remote, to: local, size: attrs?.size,
                                             options: command.transferOptions, onProgress: update)
            if command.preserveTimestamps, let attrs {
                _ = try await local.applyAttributes(mode: attrs.permissions, modified: attrs.accessModificationTime?.modificationTime)
            }
        }
    }

    private func uploadFile(sftp: SFTPClient, localPath: String, remotePath: String) async throws {
        Self.logger.info("Uploading \(localPath) -> \(remotePath)")

        // Ensure remote directory exists
        let remoteDir = (remotePath as NSString).deletingLastPathComponent
        if !remoteDir.isEmpty && remoteDir != "." && remoteDir != "/" {
            try await createRemoteDirectoryIfNeeded(sftp: sftp, path: remoteDir)
        }

        // Directory creation may have suspended since enumeration.
        try validateLocalPath?(localPath)
        let fileURL = URL(fileURLWithPath: localPath)
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw SCPError.localIOError(path: localPath, underlying: error)
        }

        defer {
            try? handle.close()
        }

        // Open remote file for writing
        let file: SFTPFile
        do {
            file = try await sftp.openFile(filePath: remotePath, flags: [.create, .write, .truncate])
        } catch {
            throw SCPError.from(sftpError: error, path: remotePath)
        }

        // Stream data in chunks (pipelined for large files)
        do {
            try await copyContents(file: file, handle: handle)
            try await file.close()
        } catch is CancellationError {
            try? await file.close()
            throw SCPError.cancelled
        } catch let error as PipelinedTransfer.LocalIOError {
            try? await file.close()
            throw SCPError.localIOError(path: localPath, underlying: error.underlying)
        } catch let error as SCPError {
            try? await file.close()
            throw error
        } catch {
            try? await file.close()
            throw SCPError.from(sftpError: error, path: remotePath)
        }

        // Force final progress update
        emitProgress(force: true)
    }

    private func downloadFile(sftp: SFTPClient, remotePath: String, localPath: String) async throws {
        Self.logger.info("Downloading \(remotePath) -> \(localPath)")

        // Ensure local directory exists
        let localDir = (localPath as NSString).deletingLastPathComponent
        if !localDir.isEmpty {
            try FileManager.default.createDirectory(atPath: localDir, withIntermediateDirectories: true)
        }

        // Do not follow a destination symlink even if the leaf changed
        // after preflight. Opening and truncating must be one operation.
        try validateLocalPath?(localPath)
        let fd = Darwin.open(localPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            throw SCPError.localIOError(path: localPath, underlying: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        defer {
            try? handle.close()
        }

        // Open remote file for reading
        let file: SFTPFile
        do {
            file = try await sftp.openFile(filePath: remotePath, flags: .read)
        } catch {
            throw SCPError.from(sftpError: error, path: remotePath)
        }

        // Stream data in chunks (pipelined for large files)
        do {
            try await copyContents(file: file, handle: handle)
            try await file.close()
        } catch is CancellationError {
            try? await file.close()
            throw SCPError.cancelled
        } catch let error as PipelinedTransfer.LocalIOError {
            try? await file.close()
            throw SCPError.localIOError(path: localPath, underlying: error.underlying)
        } catch let error as SCPError {
            try? await file.close()
            throw error
        } catch {
            try? await file.close()
            throw SCPError.from(sftpError: error, path: remotePath)
        }

        // Force final progress update
        emitProgress(force: true)
    }

    // MARK: - Directory Operations

    private func createRemoteDirectoryIfNeeded(sftp: SFTPClient, path: String) async throws {
        try await SFTPOperations.createDirectoryIfNeeded(sftp: sftp, path: path)
    }

    static func enumerateLocalDirectory(_ path: String, validate: ((String) throws -> Void)?) throws -> [String] {
        var results: [String] = []
        let fileManager = FileManager.default

        guard let enumerator = fileManager.enumerator(atPath: path) else {
            throw SCPError.fileNotFound(path: path)
        }

        while let relativePath = enumerator.nextObject() as? String {
            try Task.checkCancellation()
            let fullPath = (path as NSString).appendingPathComponent(relativePath)
            // Validate every member before following links or sending any data.
            try validate?(fullPath)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue {
                results.append(fullPath)
            }
        }

        return results
    }

    private func enumerateRemoteDirectory(sftp: SFTPClient, path: String) async throws -> [(path: String, size: UInt64)] {
        try await SFTPOperations.enumerateRemoteDirectory(sftp: sftp, path: path)
    }

    private func isDirectory(_ attrs: SFTPFileAttributes) -> Bool {
        SFTPOperations.isDirectory(attrs)
    }

    // MARK: - Glob Expansion

    private func containsGlob(_ path: String) -> Bool {
        SFTPOperations.containsGlob(path)
    }

    /// Expand glob patterns on remote path
    private func expandRemoteGlob(sftp: SFTPClient, pattern: String) async throws -> [String] {
        let (rawDirectory, filePattern) = splitPathPattern(pattern)

        // Expand tilde in directory path before listing
        let directory = try await expandRemotePath(sftp: sftp, path: rawDirectory)

        Self.logger.info("Expanding glob: dir=\(directory) pattern=\(filePattern)")

        let nameMessages: [SFTPMessage.Name]
        do {
            nameMessages = try await sftp.listDirectory(atPath: directory)
        } catch {
            throw SCPError.remoteGlobFailed(pattern: pattern)
        }

        var matchingPaths: [String] = []
        for nameMessage in nameMessages {
            for component in nameMessage.components {
                let filename = component.filename
                guard FileTransferLogic.isSingleComponent(filename) else { continue }
                if SFTPOperations.matchesGlob(filename, pattern: filePattern) {
                    matchingPaths.append(joinRemotePath(directory, filename))
                }
            }
        }

        Self.logger.info("Glob expansion found \(matchingPaths.count) matches")
        return matchingPaths
    }

    private func splitPathPattern(_ path: String) -> (directory: String, pattern: String) {
        SFTPOperations.splitGlobPattern(path)
    }

    private func matchesGlob(_ name: String, pattern: String) -> Bool {
        SFTPOperations.matchesGlob(name, pattern: pattern)
    }

    // MARK: - Path Utilities

    /// Expand remote path, resolving ~ to home directory via SFTP realpath
    private func expandRemotePath(sftp: SFTPClient, path: String) async throws -> String {
        guard path.hasPrefix("~") else { return path }

        // Get home directory using "." (current dir on fresh SFTP connection is usually home)
        let homePath = try await sftp.getRealPath(atPath: ".")
        Self.logger.debug("SFTP home directory (via '.'): \(homePath)")

        if path == "~" {
            return homePath
        } else if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))  // Remove "~/"
            if suffix.isEmpty {
                return homePath
            }
            let result = homePath + "/" + suffix
            Self.logger.debug("Expanded '\(path)' to '\(result)'")
            return result
        }

        // ~otheruser syntax - not supported
        Self.logger.warning("Unsupported tilde syntax: \(path)")
        return path
    }

    /// The shell has already expanded `~`; one that remains was quoted. Keeps a
    /// trailing slash, which makes a download destination a folder.
    static func expandLocalPath(_ path: String, relativeTo directory: String) -> String {
        path.hasPrefix("/") ? path : directory + "/" + path
    }

    private func joinLocalPath(_ base: String, _ component: String) -> String {
        if component.isEmpty { return base }
        if component.hasPrefix("/") {
            return (base as NSString).appendingPathComponent(String(component.dropFirst()))
        }
        return (base as NSString).appendingPathComponent(component)
    }

    private func joinRemotePath(_ base: String, _ component: String) -> String {
        SFTPOperations.joinPath(base, component)
    }

    // MARK: - Progress & Cleanup

    private func updateProgress(_ state: SCPTransferProgress.State) {
        progress.state = state
        onProgress?(progress)
    }

    /// Throttled progress emission to avoid overwhelming the UI during transfers
    private func emitProgress(force: Bool = false) {
        let now = Date()
        let bytesSinceLast = progress.bytesTransferred - lastProgressBytes
        if !force &&
            now.timeIntervalSince(lastProgressEmit) < progressEmitInterval &&
            bytesSinceLast < progressEmitBytesInterval {
            return
        }
        lastProgressEmit = now
        lastProgressBytes = progress.bytesTransferred
        onProgress?(progress)
    }

    /// Reset progress tracking for a new transfer
    private func resetProgressTracking() {
        lastProgressEmit = .distantPast
        lastProgressBytes = 0
    }

    private func cleanup() {
        Task { [sftpClient, sshClient, jumpClient] in
            try? await sftpClient?.close()
            try? await sshClient?.close()
            try? await jumpClient?.close()
        }
        sftpClient = nil
        sshClient = nil
        jumpClient = nil
    }

    nonisolated deinit {
        // Cannot call async cleanup from deinit
        // cleanup() should be called explicitly before deallocation
    }
}
