//
//  RexTerminalStreamParser.swift
//  rootshell
//
//  Splits what follows a terminal block's snapshot into its parts: the
//  program's output, and the server's own messages, which arrive as
//  `ESC _ rex1;<nonce>;<json> ESC \` exactly where they take effect. A
//  look-alike with another nonce is the program's and passes through as
//  output. The snapshot the stream opens with is read by Ghostty
//  (`GhosttySnapshotRestore`), which also says where it ends.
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
    case output(Data)
    case message(RexStreamMessage)
}

nonisolated struct RexTerminalStreamParser {
    private static let maxMessageBytes = 1024 * 1024

    private let prefix: [UInt8]
    /// The held start of a possible message.
    private var pending = Data()

    init(nonce: UInt64) {
        prefix = [0x1B, 0x5F] + Array("rex1;\(nonce);".utf8)
    }

    /// Holding nothing: a stream cut here can be read on by a parser that
    /// never saw what came before.
    var isBetweenMessages: Bool { pending.isEmpty }

    mutating func feed(_ chunk: Data) -> [RexStreamPart] {
        var parts: [RexStreamPart] = []
        var data = chunk
        if !pending.isEmpty {
            data = pending + chunk
            pending = Data()
        }
        scan([UInt8](data), into: &parts)
        return parts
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
        guard let object = try? JSONSerialization.boundedObject(with: json) as? [String: Any],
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
