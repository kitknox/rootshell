//
//  RexTar.swift
//  rootshell
//
//  The tar the fs block copies trees in: plain PAX, relative names with
//  forward slashes, a directory before what it holds, regular files,
//  directories and symbolic links with permission bits and modification
//  times. Written while it streams; read as hostile.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexTarError: Error, LocalizedError, Equatable {
    case unsupported(String)
    case directoryNeedsRecursive(String)
    case missing(String)
    case malformed(String)
    case unsafeName(String)
    case incomplete
    case exceedsDeclared
    case changed(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let path): return String(localized: "\(path) is not a regular file, directory or symbolic link")
        case .directoryNeedsRecursive(let path): return String(localized: "\(path) is a directory (use -r)")
        case .missing(let path): return String(localized: "\(path): no such file or directory")
        case .malformed(let what): return String(localized: "The server sent a damaged tar: \(what)")
        case .unsafeName(let name): return String(localized: "The server sent an unsafe name: \(name)")
        case .incomplete: return String(localized: "The download ended before all of it arrived")
        case .exceedsDeclared: return String(localized: "The server sent more than it announced")
        case .changed(let path): return String(localized: "\(path) changed while it was being sent")
        }
    }
}

/// One entry of a tar this device writes.
nonisolated struct RexTarEntry: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case file(source: URL)
        case data(Data)
        case directory
        case symlink(target: String)
    }
    /// Relative, with forward slashes.
    let name: String
    let kind: Kind
    let mode: UInt32
    let modified: Date
    let size: Int64
}

/// What a set of local sources becomes as a tar.
nonisolated struct RexTarPlan: Sendable {
    let entries: [RexTarEntry]
    let roots: Int

    var size: Int64 { entries.reduce(0) { $0 + $1.size } }

    /// A source named here is followed if it is a link; links inside a
    /// directory stay links. Devices, FIFOs and sockets inside are skipped.
    static func make(sources: [URL], recursive: Bool, rootName: String? = nil) throws -> RexTarPlan {
        if let rootName {
            guard sources.count == 1, !rootName.isEmpty, rootName != ".", rootName != "..",
                  !rootName.contains("/"), !rootName.contains("\0") else { throw RexTarError.unsafeName(rootName) }
        }
        var entries: [RexTarEntry] = []
        var names = Set<String>()
        for source in sources {
            let resolved = source.resolvingSymlinksInPath()
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path) else {
                throw RexTarError.missing(source.path)
            }
            let name = rootName ?? resolved.lastPathComponent
            guard names.insert(name).inserted else { throw RexTarError.malformed("two sources are named \(name)") }
            switch attributes[.type] as? FileAttributeType {
            case .typeRegular:
                entries.append(entry(name: name, url: resolved, attributes: attributes, kind: .file(source: resolved)))
            case .typeDirectory:
                guard recursive else { throw RexTarError.directoryNeedsRecursive(source.path) }
                try walk(directory: resolved, name: name, attributes: attributes, into: &entries)
            default:
                throw RexTarError.unsupported(source.path)
            }
        }
        return RexTarPlan(entries: entries, roots: sources.count)
    }

    private static func walk(directory: URL, name: String, attributes: [FileAttributeKey: Any], into entries: inout [RexTarEntry]) throws {
        entries.append(entry(name: name, url: directory, attributes: attributes, kind: .directory))
        let children = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        for child in children {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(child)
            guard let childAttributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
            let childName = name + "/" + child
            switch childAttributes[.type] as? FileAttributeType {
            case .typeRegular:
                entries.append(entry(name: childName, url: url, attributes: childAttributes, kind: .file(source: url)))
            case .typeDirectory:
                try walk(directory: url, name: childName, attributes: childAttributes, into: &entries)
            case .typeSymbolicLink:
                let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) ?? ""
                entries.append(entry(name: childName, url: url, attributes: childAttributes, kind: .symlink(target: target)))
            default:
                continue
            }
        }
    }

    private static func entry(name: String, url: URL, attributes: [FileAttributeKey: Any], kind: RexTarEntry.Kind) -> RexTarEntry {
        let mode = (attributes[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
        let size: Int64
        if case .file = kind { size = (attributes[.size] as? NSNumber)?.int64Value ?? 0 } else { size = 0 }
        return RexTarEntry(
            name: name,
            kind: kind,
            mode: mode & 0o777,
            modified: attributes[.modificationDate] as? Date ?? Date(),
            size: size
        )
    }
}

// MARK: - Writing

nonisolated enum RexTarWriter {
    static let block = 512
    /// The largest message a bytes stream carries.
    static let messageSize = 64 * 1024

    /// Streams the plan as tar in messages of at most 64 KiB. `progress`
    /// hears the file bytes sent so far.
    @concurrent static func write(
        _ plan: RexTarPlan,
        to send: @escaping @Sendable (Data) async throws -> Void,
        progress: @escaping @Sendable (Int64) -> Void = { _ in }
    ) async throws {
        var pending = Data()
        func emit(_ data: Data) async throws {
            pending.append(data)
            while pending.count >= messageSize {
                try await send(Data(pending.prefix(messageSize)))
                pending.removeFirst(messageSize)
            }
        }
        var sent: Int64 = 0
        for entry in plan.entries {
            try Task.checkCancellation()
            try await emit(headers(for: entry))
            if case .data(let data) = entry.kind {
                var offset = data.startIndex
                while offset < data.endIndex {
                    try Task.checkCancellation()
                    let end = min(offset + messageSize, data.endIndex)
                    try await emit(data[offset..<end])
                    sent += Int64(end - offset)
                    progress(sent)
                    offset = end
                }
                try await emit(Data(count: (block - data.count % block) % block))
                continue
            }
            guard case .file(let source) = entry.kind else { continue }
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            func verifySize() throws {
                var info = stat()
                guard fstat(handle.fileDescriptor, &info) == 0,
                      (info.st_mode & S_IFMT) == S_IFREG, info.st_size == entry.size else {
                    throw RexTarError.changed(source.path)
                }
            }
            try verifySize()
            var remaining = entry.size
            while remaining > 0 {
                try Task.checkCancellation()
                let chunk = try handle.read(upToCount: Int(min(remaining, Int64(messageSize)))) ?? Data()
                // The header already promised the size: a file that shrank
                // fails the copy rather than arriving padded.
                guard !chunk.isEmpty else { throw RexTarError.changed(source.path) }
                let piece = chunk
                try await emit(piece)
                remaining -= Int64(piece.count)
                sent += Int64(piece.count)
                progress(sent)
            }
            try verifySize()
            let padding = (block - Int(entry.size % Int64(block))) % block
            if padding > 0 { try await emit(Data(count: padding)) }
        }
        try await emit(Data(count: block * 2))
        if !pending.isEmpty { try await send(pending) }
    }

    /// A PAX header when a field does not fit ustar, then the ustar header.
    static func headers(for entry: RexTarEntry) -> Data {
        var name = entry.name
        if entry.kind == .directory { name += "/" }
        var linkTarget = ""
        if case .symlink(let target) = entry.kind { linkTarget = target }
        var records: [(String, String)] = []
        if !fitsUstar(name, limit: 100) { records.append(("path", name)) }
        if !fitsUstar(linkTarget, limit: 100) { records.append(("linkpath", linkTarget)) }
        if entry.size > 0o77777777777 { records.append(("size", String(entry.size))) }

        var data = Data()
        if !records.isEmpty {
            let body = paxBody(records)
            let base = String(entry.name.split(separator: "/").last ?? "entry")
            data.append(ustar(
                name: ascii("PaxHeaders.0/" + base, limit: 100), mode: 0o644, size: Int64(body.count),
                modified: entry.modified, type: UInt8(ascii: "x"), link: ""
            ))
            data.append(body)
            data.append(Data(count: (block - body.count % block) % block))
        }
        let type: UInt8
        switch entry.kind {
        case .file, .data: type = UInt8(ascii: "0")
        case .directory: type = UInt8(ascii: "5")
        case .symlink: type = UInt8(ascii: "2")
        }
        data.append(ustar(
            name: ascii(name, limit: 100), mode: entry.mode, size: entry.size > 0o77777777777 ? 0 : entry.size,
            modified: entry.modified, type: type, link: ascii(linkTarget, limit: 100)
        ))
        return data
    }

    private static func fitsUstar(_ text: String, limit: Int) -> Bool {
        text.utf8.count <= limit && text.utf8.allSatisfy { $0 < 0x80 }
    }

    private static func ascii(_ text: String, limit: Int) -> String {
        String(String(text.unicodeScalars.map { $0.isASCII ? Character($0) : "_" }).utf8.prefix(limit)) ?? ""
    }

    /// Records of `length key=value\n`, where length counts itself.
    static func paxBody(_ records: [(String, String)]) -> Data {
        var body = Data()
        for (key, value) in records {
            let rest = " \(key)=\(value)\n".utf8.count
            var length = rest + 1
            while String(length).count + rest != length { length = String(length).count + rest }
            body.append(Data("\(length) \(key)=\(value)\n".utf8))
        }
        return body
    }

    private static func ustar(name: String, mode: UInt32, size: Int64, modified: Date, type: UInt8, link: String) -> Data {
        var header = [UInt8](repeating: 0, count: block)
        func put(_ text: String, at offset: Int, width: Int) {
            for (index, byte) in text.utf8.prefix(width).enumerated() { header[offset + index] = byte }
        }
        func octal(_ value: Int64, at offset: Int, width: Int) {
            put(String(String(value, radix: 8).suffix(width - 1)).leftPadded(to: width - 1), at: offset, width: width - 1)
        }
        put(name, at: 0, width: 100)
        octal(Int64(mode), at: 100, width: 8)
        octal(0, at: 108, width: 8)
        octal(0, at: 116, width: 8)
        octal(size, at: 124, width: 12)
        octal(Int64(max(0, modified.timeIntervalSince1970)), at: 136, width: 12)
        header[156] = type
        put(link, at: 157, width: 100)
        put("ustar", at: 257, width: 6)
        put("00", at: 263, width: 2)
        for index in 148..<156 { header[index] = 0x20 }
        let sum = header.reduce(0) { $0 + Int($1) }
        put(String(String(sum, radix: 8)).leftPadded(to: 6), at: 148, width: 6)
        header[154] = 0
        header[155] = 0x20
        return Data(header)
    }
}

private extension String {
    nonisolated func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}

// MARK: - Reading

/// Unpacks a tar into a directory of its own as it streams in. Refuses an
/// absolute name or one with a `..` part, a name that appears twice, an
/// entry under a link from the same tar, and a hard link. Devices, FIFOs
/// and sockets are skipped. Only a tar with its end marker is complete.
/// One reader at a time.
nonisolated final class RexTarReader: @unchecked Sendable {
    private let root: URL
    private let maxEntries: Int?
    private let maxSize: Int64?

    private var buffer = Data()
    private var state: State = .header
    private var pax: [String: String] = [:]
    private var gnuName: String?
    private var gnuLink: String?
    private var seen = Set<String>()
    private var links = Set<String>()
    /// Each directory's name, mode and time. They are written with the owner
    /// able to fill them; whoever places the tree applies these after.
    private(set) var directories: [(name: String, mode: UInt32, modified: Date)] = []
    private var current: (handle: FileHandle, url: URL, mode: UInt32, modified: Date)?
    private(set) var topLevel: [String] = []
    private(set) var entryCount = 0
    private(set) var bytesWritten: Int64 = 0

    private enum State {
        case header
        /// File content still to come, then padding.
        case content(remaining: Int64, padding: Int)
        /// A metadata entry's body, gathered whole.
        case metadata(kind: UInt8, remaining: Int, padding: Int)
        case skip(remaining: Int64)
        case firstZero
        case ended
    }

    var isComplete: Bool { if case .ended = state { return true } else { return false } }

    /// Whether the destination volume treats Makefile and makefile as one name.
    private let ignoresCase: Bool

    init(root: URL, maxEntries: Int? = nil, maxSize: Int64? = nil) {
        self.root = root
        ignoresCase = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames != true
        self.maxEntries = maxEntries
        self.maxSize = maxSize
    }

    func consume(_ data: Data) throws {
        buffer.append(data)
        while try step() {}
        if buffer.count > 1 << 20, case .ended = state { buffer.removeAll() }
    }

    /// Applies directory times last, so writing inside did not change them.
    func finish() throws {
        try? current?.handle.close()
        guard isComplete else { throw RexTarError.incomplete }
        for directory in directories.reversed() {
            try? FileManager.default.setAttributes(
                [.modificationDate: directory.modified], ofItemAtPath: root.appendingPathComponent(directory.name).path)
        }
    }

    private func step() throws -> Bool {
        switch state {
        case .ended:
            buffer.removeAll()
            return false
        case .header, .firstZero:
            guard buffer.count >= RexTarWriter.block else { return false }
            let header = [UInt8](buffer.prefix(RexTarWriter.block))
            buffer.removeFirst(RexTarWriter.block)
            if header.allSatisfy({ $0 == 0 }) {
                if case .firstZero = state { state = .ended } else { state = .firstZero }
                return true
            }
            if case .firstZero = state { throw RexTarError.malformed("an entry after the end marker began") }
            try begin(header)
            return true
        case .content(let remaining, let padding):
            if remaining == 0 {
                guard buffer.count >= padding else { return false }
                buffer.removeFirst(padding)
                try closeCurrent()
                state = .header
                return true
            }
            guard !buffer.isEmpty else { return false }
            let take = Int(min(remaining, Int64(buffer.count)))
            try current?.handle.write(contentsOf: buffer.prefix(take))
            buffer.removeFirst(take)
            bytesWritten += Int64(take)
            if let maxSize, bytesWritten > maxSize { throw RexTarError.exceedsDeclared }
            state = .content(remaining: remaining - Int64(take), padding: padding)
            return true
        case .metadata(let kind, let remaining, let padding):
            guard buffer.count >= remaining + padding else { return false }
            let body = Data(buffer.prefix(remaining))
            buffer.removeFirst(remaining + padding)
            switch kind {
            case UInt8(ascii: "x"): pax.merge(try Self.parsePAX(body)) { $1 }
            case UInt8(ascii: "L"): gnuName = Self.cString(body)
            case UInt8(ascii: "K"): gnuLink = Self.cString(body)
            default: break
            }
            state = .header
            return true
        case .skip(let remaining):
            guard !buffer.isEmpty || remaining == 0 else { return false }
            let take = Int(min(remaining, Int64(buffer.count)))
            buffer.removeFirst(take)
            state = remaining - Int64(take) == 0 ? .header : .skip(remaining: remaining - Int64(take))
            return true
        }
    }

    private func begin(_ header: [UInt8]) throws {
        let stored = Self.octal(header[148..<156])
        var sum = 0
        for (index, byte) in header.enumerated() { sum += (148..<156).contains(index) ? 0x20 : Int(byte) }
        guard stored == Int64(sum) else { throw RexTarError.malformed("a header checksum does not match") }

        let type = header[156]
        var size = Self.octal(header[124..<136])
        guard Self.isSaneSize(size) else { throw RexTarError.malformed("an entry size") }
        let padded = { (size: Int64) in Int((Int64(RexTarWriter.block) - size % Int64(RexTarWriter.block)) % Int64(RexTarWriter.block)) }
        switch type {
        case UInt8(ascii: "x"), UInt8(ascii: "L"), UInt8(ascii: "K"):
            guard size <= 1 << 20 else { throw RexTarError.malformed("a metadata entry is too large") }
            state = .metadata(kind: type, remaining: Int(size), padding: padded(size))
            return
        case UInt8(ascii: "g"):
            state = .skip(remaining: size + Int64(padded(size)))
            return
        default:
            break
        }

        var name = gnuName ?? Self.ustarName(header)
        if let path = pax["path"] { name = path }
        var link = gnuLink ?? Self.cString(Data(header[157..<257]))
        if let path = pax["linkpath"] { link = path }
        if let paxSize = pax["size"] {
            guard let value = Int64(paxSize), Self.isSaneSize(value) else { throw RexTarError.malformed("an entry size") }
            size = value
        }
        let modified = pax["mtime"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            ?? Date(timeIntervalSince1970: TimeInterval(Self.octal(header[136..<148])))
        let mode = UInt32(truncatingIfNeeded: Self.octal(header[100..<108])) & 0o777
        pax = [:]
        gnuName = nil
        gnuLink = nil

        let isDevice = [UInt8(ascii: "3"), UInt8(ascii: "4"), UInt8(ascii: "6")].contains(type)
        if isDevice {
            state = .skip(remaining: size + Int64(padded(size)))
            return
        }
        if type == UInt8(ascii: "1") { throw RexTarError.unsafeName("\(name) (a hard link)") }

        let clean = try validated(name)
        entryCount += 1
        if let maxEntries, entryCount > maxEntries { throw RexTarError.exceedsDeclared }
        let url = root.appendingPathComponent(clean)
        try prepareParents(of: clean)
        // Whatever is already there, on a volume that ignores case, is an
        // earlier entry under another spelling, or the link it made.
        let existing = Self.fileType(at: url.path)
        if let existing, type != UInt8(ascii: "5") || existing != S_IFDIR {
            throw RexTarError.unsafeName("\(name) (twice)")
        }

        switch type {
        case UInt8(ascii: "5"):
            if existing == nil {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode | 0o700)], ofItemAtPath: url.path)
            directories.append((clean, mode, modified))
            state = .skip(remaining: size + Int64(padded(size)))
        case UInt8(ascii: "2"):
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: link)
            links.insert(fold(clean))
            state = .skip(remaining: size + Int64(padded(size)))
        case UInt8(ascii: "0"), 0, UInt8(ascii: "7"):
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            current = (try FileHandle(forWritingTo: url), url, mode, modified)
            state = .content(remaining: size, padding: padded(size))
        default:
            state = .skip(remaining: size + Int64(padded(size)))
        }
    }

    /// Creates the folders above an entry one at a time, refusing any that
    /// is a link or not a folder, so nothing is written outside `root`.
    private func prepareParents(of name: String) throws {
        var path = root.path
        for part in name.slashSeparatedComponents.dropLast() {
            path += "/" + part
            switch Self.fileType(at: path) {
            case nil:
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
            case S_IFDIR:
                continue
            default:
                throw RexTarError.unsafeName("\(name) (under a link or a file)")
            }
        }
    }

    /// The type bits of what is at `path`, not following a link; nil when nothing is.
    private static func fileType(at path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    private func closeCurrent() throws {
        guard let current else { return }
        try current.handle.close()
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: current.mode), .modificationDate: current.modified],
            ofItemAtPath: current.url.path
        )
        self.current = nil
    }

    private func validated(_ raw: String) throws -> String {
        var parts = raw.slashSeparatedComponents[...]
        while parts.count > 1, parts.first == "." { parts.removeFirst() }
        while parts.last == "" { parts.removeLast() }
        guard !parts.isEmpty, !raw.utf8.contains(0),
              !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) else {
            throw RexTarError.unsafeName(raw)
        }
        let name = parts.joined(separator: "/")
        // Folded, as the destination volume compares names.
        let folded = fold(name)
        guard seen.insert(folded).inserted else { throw RexTarError.unsafeName("\(raw) (twice)") }
        var prefix = ""
        for part in folded.slashSeparatedComponents.dropLast() {
            prefix = prefix.isEmpty ? part : prefix + "/" + part
            if links.contains(prefix) { throw RexTarError.unsafeName("\(raw) (under a link)") }
        }
        if parts.count == 1 { topLevel.append(name) }
        return name
    }

    /// Not negative, and far from overflowing once padded.
    private static func isSaneSize(_ size: Int64) -> Bool {
        size >= 0 && size <= 1 << 50
    }

    /// As the volume compares names: normalization always, case where it ignores case.
    private func fold(_ name: String) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        return ignoresCase ? normalized.lowercased() : normalized
    }

    private static func ustarName(_ header: [UInt8]) -> String {
        let name = cString(Data(header[0..<100]))
        let isUstar = header[257..<262].elementsEqual("ustar".utf8)
        let prefix = isUstar ? cString(Data(header[345..<500])) : ""
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func cString(_ data: Data) -> String {
        String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Octal, or base-256 when the high bit is set.
    static func octal(_ field: ArraySlice<UInt8>) -> Int64 {
        if let first = field.first, first & 0x80 != 0 {
            return field.dropFirst().reduce(Int64(first & 0x7F)) { $0 << 8 | Int64($1) }
        }
        let text = String(decoding: field.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return Int64(text, radix: 8) ?? 0
    }

    static func parsePAX(_ body: Data) throws -> [String: String] {
        var records: [String: String] = [:]
        var rest = body[...]
        while !rest.isEmpty {
            guard let space = rest.firstIndex(of: 0x20),
                  let length = Int(String(decoding: rest[rest.startIndex..<space], as: UTF8.self)),
                  length > 0, length <= rest.count,
                  space + 1 <= rest.startIndex + length - 1,
                  rest[rest.startIndex + length - 1] == 0x0A else {
                throw RexTarError.malformed("a PAX record")
            }
            let record = rest[(space + 1)..<(rest.startIndex + length - 1)]
            if let equals = record.firstIndex(of: UInt8(ascii: "=")) {
                records[String(decoding: record[record.startIndex..<equals], as: UTF8.self)] =
                    String(decoding: record[(equals + 1)...], as: UTF8.self)
            }
            rest = rest[(rest.startIndex + length)...]
        }
        return records
    }
}
