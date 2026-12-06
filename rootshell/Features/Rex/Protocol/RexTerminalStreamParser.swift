//
//  RexTerminalStreamParser.swift
//  rootshell
//
//  Splits a terminal block's stream into its parts: the binary snapshot it
//  opens with, the program's output, and the server's own messages, which
//  arrive as `ESC _ rex1;<nonce>;<json> ESC \` exactly where they take
//  effect. A look-alike with another nonce is the program's and passes
//  through as output.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexStreamMessage: Equatable, Sendable {
    case resize(cols: Int, rows: Int, cellWidthPx: Int, cellHeightPx: Int, owner: String?)
    case theme(RexStreamTheme)
    /// The program exited; the stream stays open with no more output.
    case childExited(code: Int)
    case unknown(String)
}

nonisolated struct RexStreamTheme: Decodable, Equatable, Sendable {
    let foreground: String?
    let background: String?
    let cursor: String?
    let palette: [String]?
    let scheme: String?
}

nonisolated enum RexStreamPart: Equatable, Sendable {
    /// The whole snapshot, through its FINISH record.
    case snapshot(Data)
    case output(Data)
    case message(RexStreamMessage)
}

nonisolated struct RexTerminalStreamParser {
    static let snapshotMagic = Data("GHOSTSNP".utf8)
    private static let envelopeLength = 10
    private static let recordHeaderLength = 10
    private static let finishTag: UInt16 = 6
    private static let maxSnapshotBytes = 512 * 1024 * 1024
    private static let maxMessageBytes = 1024 * 1024

    private let prefix: [UInt8]
    private var snapshotDone = false
    /// Snapshot bytes so far, then any held start of a possible message.
    private var pending = Data()
    /// Where the next snapshot record header starts in `pending`.
    private var recordOffset = RexTerminalStreamParser.envelopeLength

    init(nonce: UInt64) {
        prefix = [0x1B, 0x5F] + Array("rex1;\(nonce);".utf8)
    }

    /// A resumed stream continues after the snapshot.
    init(nonce: UInt64, resuming: Bool) {
        self.init(nonce: nonce)
        snapshotDone = resuming
    }

    /// Past the snapshot and holding nothing: a stream cut here can be read
    /// on by a parser that never saw what came before.
    var isBetweenMessages: Bool { snapshotDone && pending.isEmpty }

    mutating func feed(_ chunk: Data) throws -> [RexStreamPart] {
        var parts: [RexStreamPart] = []
        var data = chunk
        if !snapshotDone {
            pending.append(chunk)
            guard let end = try snapshotEnd() else { return parts }
            parts.append(.snapshot(Data(pending.prefix(end))))
            data = Data(pending.dropFirst(end))
            pending = Data()
            snapshotDone = true
        } else if !pending.isEmpty {
            data = pending + chunk
            pending = Data()
        }
        scan([UInt8](data), into: &parts)
        return parts
    }

    /// The offset just past FINISH once every record up to it has arrived.
    private mutating func snapshotEnd() throws -> Int? {
        guard pending.count >= Self.envelopeLength else {
            guard Self.snapshotMagic.starts(with: pending.prefix(Self.snapshotMagic.count)) else {
                throw RexError.malformed("the stream does not start with a snapshot")
            }
            return nil
        }
        guard pending.prefix(Self.snapshotMagic.count) == Self.snapshotMagic else {
            throw RexError.malformed("the stream does not start with a snapshot")
        }
        let base = pending.startIndex
        while pending.count >= recordOffset + Self.recordHeaderLength {
            let header = base + recordOffset
            let tag = UInt16(pending[header]) | UInt16(pending[header + 1]) << 8
            var length = 0
            for index in 0..<4 { length |= Int(pending[header + 2 + index]) << (8 * index) }
            let next = recordOffset + Self.recordHeaderLength + length
            guard next <= Self.maxSnapshotBytes else { throw RexError.malformed("the snapshot is too large") }
            if tag == Self.finishTag {
                return pending.count >= next ? next : nil
            }
            recordOffset = next
        }
        return nil
    }

    private mutating func scan(_ bytes: [UInt8], into parts: inout [RexStreamPart]) {
        var output: [UInt8] = []
        func flush(_ output: inout [UInt8], _ parts: inout [RexStreamPart]) {
            guard !output.isEmpty else { return }
            parts.append(.output(Data(output)))
            output.removeAll(keepingCapacity: true)
        }
        var index = 0
        while index < bytes.count {
            guard let escape = bytes[index...].firstIndex(of: 0x1B) else {
                output.append(contentsOf: bytes[index...])
                break
            }
            output.append(contentsOf: bytes[index..<escape])
            let available = bytes.count - escape
            let compared = min(available, prefix.count)
            guard bytes[escape..<(escape + compared)].elementsEqual(prefix[..<compared]) else {
                // Not ours: the escape is the program's.
                output.append(0x1B)
                index = escape + 1
                continue
            }
            guard compared == prefix.count else {
                pending = Data(bytes[escape...])
                break
            }
            let body = escape + prefix.count
            guard let end = bytes[body...].firstIndex(of: 0x1B) else {
                hold(bytes, from: escape, output: &output)
                break
            }
            guard end + 1 < bytes.count else {
                hold(bytes, from: escape, output: &output)
                break
            }
            guard bytes[end + 1] == 0x5C else {
                // JSON never holds a raw escape, so this was not a message.
                output.append(contentsOf: bytes[escape..<end])
                index = end
                continue
            }
            flush(&output, &parts)
            parts.append(.message(Self.message(Data(bytes[body..<end]))))
            index = end + 2
        }
        flush(&output, &parts)
    }

    /// Keeps an unfinished message for the next chunk, unless it has grown
    /// past any real message's size.
    private mutating func hold(_ bytes: [UInt8], from start: Int, output: inout [UInt8]) {
        if bytes.count - start > Self.maxMessageBytes {
            output.append(contentsOf: bytes[start...])
        } else {
            pending = Data(bytes[start...])
        }
    }

    private static func message(_ json: Data) -> RexStreamMessage {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let type = object["type"] as? String else { return .unknown("") }
        func int(_ key: String) -> Int { (object[key] as? NSNumber)?.intValue ?? 0 }
        switch type {
        case "resize":
            return .resize(
                cols: int("cols"),
                rows: int("rows"),
                cellWidthPx: int("cell_width_px"),
                cellHeightPx: int("cell_height_px"),
                owner: object["owner"] as? String
            )
        case "theme":
            guard let theme = try? JSONDecoder().decode(RexStreamTheme.self, from: json) else { return .unknown(type) }
            return .theme(theme)
        case "child_exited":
            return .childExited(code: int("exit_code"))
        default:
            return .unknown(type)
        }
    }
}
