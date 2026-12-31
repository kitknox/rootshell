import Foundation

/// A file's lines, read a block at a time. Holds one block, or the longest
/// line when that is larger, never the whole file.
nonisolated struct GitGrepLines {
    /// Fills the buffer and returns the byte count: 0 at the end, negative
    /// when the read failed or the command was interrupted.
    typealias Source = (UnsafeMutableRawBufferPointer) -> Int

    static let blockSize = 64 * 1024

    private let source: Source
    private var buffer = [UInt8](repeating: 0, count: blockSize)
    private var start = 0
    private var end = 0
    private var finished = false
    private(set) var failed = false

    init(source: @escaping Source) {
        self.source = source
    }

    /// Reads an open file through `read`, which reports errors in `errno`.
    /// Stops at `size`, the length when it was opened: the output may be
    /// appended to the same file, which would otherwise never end.
    static func fileSource(size: Int, isStopped: @escaping () -> Bool, read: @escaping Source) -> Source {
        var remaining = size
        return { buffer in
            let room = UnsafeMutableRawBufferPointer(rebasing: buffer.prefix(remaining))
            guard !room.isEmpty else { return 0 }
            while !isStopped() {
                let count = read(room)
                if count >= 0 {
                    remaining -= count
                    return count
                }
                if errno != EINTR { break }
            }
            return -1
        }
    }

    /// Like git, treats a file with a NUL in its first 8000 bytes as binary.
    /// Call before the first `next()`.
    mutating func isBinary() -> Bool {
        while end < 8000, fill() {}
        return offset(of: 0, in: 0..<min(end, 8000)) != nil
    }

    /// The next line without its line feed. A CR stays: lines split on the
    /// byte, because Swift reads "\r\n" as one Character.
    mutating func next() -> String? {
        var scanned = 0
        while true {
            if let lineFeed = offset(of: 0x0A, in: (start + scanned)..<end) {
                defer { start = lineFeed + 1 }
                return String(decoding: buffer[start..<lineFeed], as: UTF8.self)
            }
            scanned = end - start
            guard fill() else { break }
        }
        guard !failed, start < end else { return nil }
        defer { start = end }
        return String(decoding: buffer[start..<end], as: UTF8.self)
    }

    private func offset(of byte: UInt8, in range: Range<Int>) -> Int? {
        guard !range.isEmpty else { return nil }
        return buffer.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress,
                  let found = memchr(base + range.lowerBound, Int32(byte), range.count) else { return nil }
            return UnsafeRawPointer(found) - base
        }
    }

    private mutating func fill() -> Bool {
        guard !finished else { return false }
        if start > 0 {
            buffer.replaceSubrange(0..<(end - start), with: Array(buffer[start..<end]))
            end -= start
            start = 0
        }
        if end == buffer.count { buffer.append(contentsOf: repeatElement(0, count: buffer.count)) }
        let used = end
        let read = source
        // At most a block however far a long line grew the buffer: the source is
        // where the command notices an interrupt.
        let room = used..<min(used + Self.blockSize, buffer.count)
        let count = buffer.withUnsafeMutableBytes { read(UnsafeMutableRawBufferPointer(rebasing: $0[room])) }
        guard count > 0 else {
            finished = true
            failed = count < 0
            return false
        }
        end += count
        return true
    }
}

/// Finds matching lines and their context, reading no further than the
/// answer needs.
nonisolated struct GitGrepScan {
    enum Event: Equatable {
        /// Lines were left out since the last one.
        case gap
        case line(number: Int, text: String, isHit: Bool)
    }

    var before = 0
    var after = 0
    var limit = Int.max

    /// Returns the number of matching lines, at most `limit`.
    func run(_ lines: inout GitGrepLines, matches: (String) -> Bool, emit: (Event) -> Void) -> Int {
        var hits = 0
        var number = 0
        var printed = 0
        var trailing = 0
        // The last `before` unprinted lines, oldest at `oldest`.
        var leading: [String] = []
        var oldest = 0

        while hits < limit || trailing > 0 {
            // Regex matching autoreleases, and a command thread drains nothing
            // until it exits.
            let more = autoreleasepool {
                guard let text = lines.next() else { return false }
                number += 1
                if hits < limit, matches(text) {
                    hits += 1
                    var context = number - leading.count
                    if before > 0 || after > 0, printed > 0, context > printed + 1 { emit(.gap) }
                    for line in leading[oldest...] + leading[..<oldest] {
                        emit(.line(number: context, text: line, isHit: false))
                        context += 1
                    }
                    leading.removeAll(keepingCapacity: true)
                    oldest = 0
                    emit(.line(number: number, text: text, isHit: true))
                    printed = number
                    trailing = after
                } else if trailing > 0 {
                    emit(.line(number: number, text: text, isHit: false))
                    printed = number
                    trailing -= 1
                } else if leading.count < before {
                    leading.append(text)
                } else if before > 0 {
                    leading[oldest] = text
                    oldest = (oldest + 1) % before
                }
                return true
            }
            if !more { break }
        }
        return hits
    }
}
