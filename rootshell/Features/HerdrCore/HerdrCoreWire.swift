//
//  HerdrCoreWire.swift
//  rootshell
//
//  Byte-level codec for herdr-core's `hc connect` protocol: newline JSON in
//  plain mode, then `[channel u32 LE][kind u8][len u32 LE][payload]` frames
//  once `hello {framed:true}` has been answered. Pure and dependency-free so
//  the test target compiles it directly.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum HerdrCoreWire {

    /// Frame kinds from `schema/README.md`.
    enum Kind: UInt8, Sendable {
        case data = 0
        case credit = 1
        case close = 2
        case resize = 3
        case focus = 4
        case facts = 5
        case automaticInput = 6
    }

    struct Frame: Equatable, Sendable {
        let channel: UInt32
        /// Raw kind byte, so an unknown kind from a newer core is skipped
        /// instead of failing the connection.
        let kind: UInt8
        var payload: Data

        var knownKind: Kind? { Kind(rawValue: kind) }
    }

    enum WireError: Error, Equatable, LocalizedError {
        case oversizedFrame(Int)
        case oversizedLine(Int)

        var errorDescription: String? {
            switch self {
            case .oversizedFrame(let bytes): return "herdr-core frame of \(bytes) bytes exceeds the protocol limit"
            case .oversizedLine(let bytes): return "herdr-core sent \(bytes) bytes without a line break"
            }
        }
    }

    static let headerSize = 9
    static let maxPayload = 16 * 1024 * 1024
    /// Channel 0 carries JSON-RPC in both directions.
    static let rpcChannel: UInt32 = 0
    /// Printed by the launch line when no herdr-core binary is found.
    static let missingMarker = "rootshell-herdr-core-missing"

    // MARK: - Encoding

    static func encode(channel: UInt32, kind: Kind, payload: Data = Data()) -> Data {
        var out = Data(capacity: headerSize + payload.count)
        appendLE(channel, to: &out)
        out.append(kind.rawValue)
        appendLE(UInt32(payload.count), to: &out)
        out.append(payload)
        return out
    }

    static func credit(channel: UInt32, bytes: Int) -> Data {
        var payload = Data()
        appendLE(UInt32(clamping: bytes), to: &payload)
        return encode(channel: channel, kind: .credit, payload: payload)
    }

    static func resize(channel: UInt32, cols: Int, rows: Int) -> Data {
        var payload = Data()
        appendLE(UInt16(clamping: cols), to: &payload)
        appendLE(UInt16(clamping: rows), to: &payload)
        return encode(channel: channel, kind: .resize, payload: payload)
    }

    static func focus(channel: UInt32, gained: Bool) -> Data {
        encode(channel: channel, kind: .focus, payload: Data([gained ? 1 : 0]))
    }

    static func close(channel: UInt32) -> Data {
        encode(channel: channel, kind: .close)
    }

    /// One JSON-RPC message on channel 0.
    static func rpc(_ json: Data) -> Data {
        encode(channel: rpcChannel, kind: .data, payload: json)
    }

    // MARK: - Decoding helpers

    static func creditBytes(_ payload: Data) -> Int? {
        guard payload.count >= 4 else { return nil }
        return Int(readLE32(payload, at: payload.startIndex))
    }

    static func resizeGrid(_ payload: Data) -> (cols: Int, rows: Int)? {
        guard payload.count >= 4 else { return nil }
        let base = payload.startIndex
        let cols = Int(payload[base]) | Int(payload[base + 1]) << 8
        let rows = Int(payload[base + 2]) | Int(payload[base + 3]) << 8
        return (cols, rows)
    }

    /// Incremental frame parser; feed it arbitrary splits.
    struct FrameDecoder: Sendable {
        private var buffer = Data()

        var bufferedCount: Int { buffer.count }

        mutating func append(_ data: Data) {
            buffer.append(data)
        }

        mutating func next() throws -> Frame? {
            guard buffer.count >= HerdrCoreWire.headerSize else { return nil }
            let base = buffer.startIndex
            let length = Int(HerdrCoreWire.readLE32(buffer, at: base + 5))
            guard length <= HerdrCoreWire.maxPayload else { throw WireError.oversizedFrame(length) }
            guard buffer.count >= HerdrCoreWire.headerSize + length else { return nil }
            let channel = HerdrCoreWire.readLE32(buffer, at: base)
            let kind = buffer[base + 4]
            let start = base + HerdrCoreWire.headerSize
            let payload = Data(buffer[start..<(start + length)])
            buffer.removeSubrange(base..<(start + length))
            return Frame(channel: channel, kind: kind, payload: payload)
        }
    }

    /// Plain-mode line splitter. `remainder()` hands everything after the
    /// last returned line to the frame decoder at the framed switch.
    struct LineReader: Sendable {
        private var buffer = Data()
        let maxLineBytes: Int

        init(maxLineBytes: Int = 1024 * 1024) {
            self.maxLineBytes = maxLineBytes
        }

        mutating func append(_ data: Data) {
            buffer.append(data)
        }

        mutating func nextLine() throws -> Data? {
            guard let newline = buffer.firstIndex(of: 0x0A) else {
                if buffer.count > maxLineBytes { throw WireError.oversizedLine(buffer.count) }
                return nil
            }
            var line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            if line.last == 0x0D { line.removeLast() }
            return line
        }

        mutating func remainder() -> Data {
            defer { buffer = Data() }
            return buffer
        }
    }

    /// What a plain-mode line before the hello reply is. hc's own dialer
    /// skips login banners the same way: only a JSON reply with our id counts.
    enum HandshakeLine: Equatable {
        case reply
        case missing
        case banner(String)
    }

    static func classifyHandshakeLine(_ line: Data, helloID: Int) -> HandshakeLine {
        let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        if text == missingMarker { return .missing }
        guard text.hasPrefix("{"),
              let object = try? JSONSerialization.boundedObject(with: line) as? [String: Any],
              let id = object["id"] as? Int, id == helloID else {
            return .banner(String(text.prefix(200)))
        }
        return .reply
    }

    // MARK: - Little-endian

    private static func appendLE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func appendLE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    fileprivate static func readLE32(_ data: Data, at index: Data.Index) -> UInt32 {
        UInt32(data[index]) | UInt32(data[index + 1]) << 8 | UInt32(data[index + 2]) << 16 | UInt32(data[index + 3]) << 24
    }
}
