#if !targetEnvironment(macCatalyst)

import Foundation
import OSLog

/// Receiver-side transfer logic.
/// Port of Go's `Client.Receive()`, `Client.receiveData()`, etc.
nonisolated enum CrocReceiver {

    private nonisolated static let logger = Logger(subsystem: "com.rootshell.croc", category: "CrocReceiver")

    /// Calculate missing chunks for resume support.
    /// Matches Go's `utils.MissingChunks()`.
    /// Returns chunk ranges: [chunkSize, startPos1, count1, startPos2, count2, ...]
    static func missingChunks(at path: String, fileSize: Int64, chunkSize: Int) -> [Int64] {
        // Match Go: return empty when file doesn't exist or size differs.
        // Empty ranges → empty chunkMap on sender → sender sends all chunks.
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return []
        }
        defer { try? handle.close() }

        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let actualSize = (attrs?[.size] as? Int64) ?? 0
        guard actualSize == fileSize else {
            return []
        }

        var ranges: [Int64] = [Int64(chunkSize)]
        var pos: Int64 = 0
        var consecutiveEmpty: Int64 = 0
        var rangeStart: Int64 = -1

        while pos < fileSize {
            let readSize = min(Int(Int64(chunkSize)), Int(fileSize - pos))
            guard let data = try? handle.read(upToCount: readSize), !data.isEmpty else { return [] }

            let isEmpty = data.allSatisfy { $0 == 0 }

            if isEmpty {
                if rangeStart < 0 {
                    rangeStart = pos
                    consecutiveEmpty = 0
                }
                consecutiveEmpty += 1
            } else {
                if rangeStart >= 0 {
                    ranges.append(rangeStart)
                    ranges.append(consecutiveEmpty)
                    rangeStart = -1
                }
            }

            pos += Int64(readSize)
        }

        if rangeStart >= 0 {
            ranges.append(rangeStart)
            ranges.append(consecutiveEmpty)
        }

        return ranges
    }

    /// Convert chunk ranges to individual chunk positions.
    /// Matches Go's `utils.ChunkRangesToChunks()`.
    /// Ranges can come from the peer, and an empty result means "send everything",
    /// so a range reaching outside `0..<fileSize` throws rather than being dropped.
    static func chunkRangesToChunks(_ ranges: [Int64], fileSize: Int64) throws -> Set<UInt64> {
        // Valid shapes: [] or [chunkSize, (start, count)...].
        guard ranges.isEmpty || ranges.count % 2 == 1 else {
            throw CrocError.protocolError("incomplete chunk range list (\(ranges.count) values)")
        }
        guard ranges.count >= 3 else { return [] }

        let chunkSize = ranges[0]
        guard chunkSize > 0 else { throw CrocError.protocolError("invalid chunk size \(chunkSize)") }
        var chunks = Set<UInt64>()

        var i = 1
        while i + 1 < ranges.count {
            let start = ranges[i]
            let count = ranges[i + 1]
            i += 2
            guard start >= 0, start < fileSize, count > 0,
                  count <= (fileSize - start - 1) / chunkSize + 1 else {
                throw CrocError.protocolError("invalid chunk range \(start)+\(count)")
            }
            for j in 0..<count {
                chunks.insert(UInt64(start + j * chunkSize))
            }
        }

        return chunks
    }

    /// Validate file info for security.
    /// Matches Go's filepath.Clean + .ssh check + ValidFileName (IsGraphic, IsAbs, IsLocal).
    static func validateFileInfo(_ files: [CrocFileInfo]) throws {
        var totalSize: Int64 = 0
        for file in files {
            // Sizes come from the peer; the receive path sums them and converts to UInt64.
            guard file.size >= 0 else { throw CrocError.protocolError("invalid size for '\(file.name)'") }
            let (sum, overflow) = totalSize.addingReportingOverflow(file.size)
            guard !overflow else { throw CrocError.protocolError("total transfer size overflows") }
            totalSize = sum

            // Refuses absolute paths and any ".." (Go: utils.go:784, IsAbs and IsLocal)
            let parts = try pathComponents(of: file)

            // Check for .ssh directory (Go: croc.go:1332)
            if parts.contains(where: { $0.contains(".ssh") }) {
                throw CrocError.pathTraversalDetected(parts.joined(separator: "/"))
            }

            // Check for non-graphic unicode characters (Go: utils.go:768 — unicode.IsGraphic)
            for scalar in (file.folderRemote + file.name).unicodeScalars {
                if !scalar.properties.isEmoji && !isGraphic(scalar) {
                    throw CrocError.invalidFilename(file.name)
                }
            }
        }
    }

    /// The parts of the peer's path. Refuses an absolute path, `..` and NUL.
    private static func pathComponents(of file: CrocFileInfo) throws -> [String] {
        let path = file.folderRemote.isEmpty ? file.name : file.folderRemote + "/" + file.name
        let parts = path.slashSeparatedComponents.filter { !$0.isEmpty && $0 != "." }
        guard path.utf8.first != UInt8(ascii: "/"), !path.utf8.contains(0), !parts.contains("..") else {
            throw CrocError.pathTraversalDetected(path)
        }
        return parts
    }

    /// Where a peer's entry lands under `root`. Refuses `..` and any link below `root`,
    /// which the same sender may have planted. Call it right before touching the path.
    static func destination(for file: CrocFileInfo, in root: String) throws -> String {
        let parts = try pathComponents(of: file)
        // A nameless link would become `root` itself when that folder does not exist yet.
        guard !parts.isEmpty || file.symlink.isEmpty else { throw CrocError.invalidFilename(file.name) }

        var path = root
        for (index, part) in parts.enumerated() {
            path += "/" + part
            // Creating a link never follows one already at its own path.
            if index == parts.count - 1, !file.symlink.isEmpty { break }
            var info = stat()
            if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                throw CrocError.transferFailed("'\(parts.joined(separator: "/"))' would be written through a symbolic link")
            }
        }
        return path
    }

    /// Equivalent of Go's unicode.IsGraphic — checks if a scalar is graphic (printable).
    private static func isGraphic(_ scalar: Unicode.Scalar) -> Bool {
        // Control characters are not graphic
        if scalar.value < 32 { return false }
        // DEL is not graphic
        if scalar.value == 0x7F { return false }
        // C1 control characters
        if scalar.value >= 0x80 && scalar.value <= 0x9F { return false }
        // Unicode category check: graphic = Letter | Mark | Number | Punctuation | Symbol | Space
        // Non-graphic includes format chars, surrogates, private use, unassigned
        // For safety, reject characters in Unicode general categories Cf (format), Cc (control)
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned:
            return false
        default:
            return true
        }
    }

    /// Opens a path from `destination(for:in:)` for writing, creating it and its folders when
    /// missing. The kernel refuses a link anywhere below `root`.
    static func openFile(
        at path: String, under root: String, mode: UInt32
    ) throws -> (handle: FileHandle, created: Bool) {
        let relative = String(decoding: path.utf8.dropFirst(root.utf8.count + 1), as: UTF8.self)
        let parent = path.utf8.lastIndex(of: UInt8(ascii: "/")).map { String(path[..<$0]) } ?? root
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)

        let folder = open(root, O_SEARCH | O_CLOEXEC)
        guard folder >= 0 else { throw CrocError.transferFailed(String(cString: strerror(errno))) }
        defer { close(folder) }

        let flags = O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC
        // Go sends its own FileMode, with setuid at 1<<23.
        let permissions = mode_t(mode & 0o777)
        var fd = openat(folder, relative, flags | O_CREAT | O_EXCL, permissions)
        let created = fd >= 0
        if created {
            fchmod(fd, permissions) // past the umask
        } else if errno == EEXIST {
            fd = openat(folder, relative, flags)
        }
        guard fd >= 0 else { throw CrocError.transferFailed("'\(relative)': \(String(cString: strerror(errno)))") }
        return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), created)
    }
}

#endif
