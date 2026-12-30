//
//  BoundedJSON.swift
//  rootshell
//
//  Depth limit for JSON from outside the app. Foundation parses and writes
//  JSON recursively, and nested objects overflow a 512 KB worker stack
//  before its own limit of 512 levels applies.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum BoundedJSON {
    /// Reading overflows near 470 levels, but writing with `.sortedKeys`
    /// near 146 and re-encoding an `AnyCodableValue` near 140 (debug).
    static let maxDepth = 96
    /// For messages that carry a split tree, which may be 64 deep at two
    /// JSON levels a split. Only for objects never written with `.sortedKeys`.
    static let layoutMaxDepth = 160

    struct TooDeepError: LocalizedError {
        var errorDescription: String? {
            String(localized: "The JSON is nested too deeply.", comment: "JSON parsing error")
        }
    }

    /// The bytes to parse in place of `data`, nested no deeper than
    /// `maxDepth`. Otherwise malformed JSON is left for the parser, which
    /// agrees with this scan up to its first error.
    ///
    /// Foundation guesses the encoding, and can skip a damaged start to find
    /// UTF-16 or UTF-32 behind it. So those are converted here, and the
    /// result never holds a NUL: without one, nothing but UTF-8 has brackets.
    static func checked(_ data: Data, maxDepth: Int = maxDepth) throws -> Data {
        guard data.count > maxDepth else { return data }
        let json = try wideEncoding(data).map { try utf8(data, from: $0) } ?? data
        var depth = 0
        var inString = false, escaped = false
        try json.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                if byte == 0 { throw CocoaError(.propertyListReadCorrupt) }
                if inString {
                    if escaped { escaped = false }
                    else if byte == UInt8(ascii: "\\") { escaped = true }
                    else if byte == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    if depth > maxDepth { throw TooDeepError() }
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
            }
        }
        return json
    }

    /// UTF-16 or UTF-32, or nil for UTF-8. JSON starts with an ASCII
    /// character, so its NULs tell the width and byte order when no byte
    /// order mark does.
    private static func wideEncoding(_ data: Data) -> String.Encoding? {
        let head = [UInt8](data.prefix(4))
        guard head.count == 4 else { return nil }
        switch (head[0], head[1], head[2], head[3]) {
        case (0, 0, _, _): return .utf32BigEndian
        case (0xFF, 0xFE, 0, 0), (_, 0, 0, 0): return .utf32LittleEndian
        case (0xFE, 0xFF, _, _), (0, _, _, _): return .utf16BigEndian
        case (0xFF, 0xFE, _, _), (_, 0, _, _): return .utf16LittleEndian
        default: return nil
        }
    }

    /// Strict, as Foundation is: an unpaired surrogate is an error.
    private static func utf8(_ data: Data, from encoding: String.Encoding) throws -> Data {
        guard let text = String(data: data, encoding: encoding) else { throw CocoaError(.propertyListReadCorrupt) }
        return Data(text.utf8)
    }
}

nonisolated extension JSONSerialization {
    /// `jsonObject(with:options:)` for data from outside the app. Not for
    /// `.json5Allowed`, whose strings and comments the depth scan can't read.
    static func boundedObject(with data: Data, options: ReadingOptions = [],
                              maxDepth: Int = BoundedJSON.maxDepth) throws -> Any {
        try jsonObject(with: BoundedJSON.checked(data, maxDepth: maxDepth), options: options)
    }
}

nonisolated extension JSONDecoder {
    /// `decode(_:from:)` for outside data whose type nests without a limit
    /// of its own, such as `AnyCodableValue`.
    func boundedDecode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(type, from: BoundedJSON.checked(data))
    }
}
