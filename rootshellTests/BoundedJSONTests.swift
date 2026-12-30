import Foundation
import XCTest

final class BoundedJSONTests: XCTestCase {
    private func objects(_ depth: Int, leaf: String = "1") -> String {
        String(repeating: #"{"a":"#, count: depth) + leaf + String(repeating: "}", count: depth)
    }

    private func assertTooDeep(_ data: Data, line: UInt = #line) {
        XCTAssertThrowsError(try JSONSerialization.boundedObject(with: data), line: line) {
            XCTAssertTrue($0 is BoundedJSON.TooDeepError, "\($0)", line: line)
        }
    }

    func testLimit() throws {
        let limit = BoundedJSON.maxDepth
        _ = try JSONSerialization.boundedObject(with: Data(objects(limit).utf8))
        assertTooDeep(Data(objects(limit + 1).utf8))
        assertTooDeep(Data(objects(480).utf8))
        assertTooDeep(Data(String(repeating: "[", count: 100_000).utf8))
    }

    func testOnlyNestingCounts() throws {
        // Siblings, and brackets inside strings, including after escaped
        // quotes and backslashes.
        let siblings = "[" + Array(repeating: #"{"a":[]}"#, count: 500).joined(separator: ",") + "]"
        _ = try JSONSerialization.boundedObject(with: Data(siblings.utf8))
        let braces = String(repeating: "{[", count: 200)
        _ = try JSONSerialization.boundedObject(with: Data(#"["\#(braces)","\"\#(braces)","\\"]"#.utf8))
        // A string that ends in a backslash must not hide what follows.
        assertTooDeep(Data(#"["\\",\#(objects(200))]"#.utf8))
        assertTooDeep(Data(#"["\"",\#(objects(200))]"#.utf8))
    }

    func testUTF16CannotHideNesting() throws {
        for encoding in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32, .utf32LittleEndian, .utf32BigEndian] {
            // U+2222 holds two quote bytes, U+225C a quote and a backslash.
            assertTooDeep(try XCTUnwrap(#"["\#u{225C}\#u{2222}",\#(objects(200))]"#.data(using: encoding)))
        }
        // Foundation skips a damaged start and reads the UTF-32 behind it.
        let hidden = try XCTUnwrap("[\(objects(200))]".data(using: .utf32LittleEndian))
        for start: [UInt8] in [[0xFE, 0xFF, 0x00, 0xFF], [0xFE, 0xFF, 0xFF, 0xFF], [0xFF, 0xFF, 0xFF, 0xFF]] {
            XCTAssertThrowsError(try JSONSerialization.boundedObject(with: Data(start) + hidden))
        }
    }

    func testWideUTF16IsNotDeep() throws {
        let wide = "[" + Array(repeating: "{}", count: 500).joined(separator: ",") + "]"
        let braces = #"{"a":""# + String(repeating: "{[", count: 200) + #""}"#
        // Each holds a bracket byte: U+5B00 in the other byte order is "[".
        let bracketBytes = #"["\#(String(repeating: "\u{5B00}\u{7B00}\u{5B5B}", count: 200))"]"#
        for encoding in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            for text in [wide, braces, bracketBytes] {
                let object = try JSONSerialization.boundedObject(with: XCTUnwrap(text.data(using: encoding)))
                XCTAssertEqual(object as? NSObject, try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSObject)
            }
        }
    }

    /// Converting must not repair what Foundation rejects.
    func testDamagedUTF16StaysInvalid() throws {
        let filler = String(repeating: "x", count: 200)
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            let whole = try XCTUnwrap(#"{"a":"\#(filler)"}"#.data(using: encoding))
            _ = try JSONSerialization.boundedObject(with: whole)
            for missing in 1...4 {
                XCTAssertThrowsError(try JSONSerialization.boundedObject(with: whole.dropLast(missing)))
            }
        }
        for surrogate: UInt16 in [0xD800, 0xDC00] {
            let units = Array(#"{"a":"\#(filler)"#.utf16) + [surrogate] + Array(#""}"#.utf16)
            let little = Data(units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            let big = Data(units.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            let wide = Data(units.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8), 0, 0] })
            for data in [little, big, wide] {
                XCTAssertThrowsError(try JSONSerialization.boundedObject(with: data))
            }
        }
    }

    /// The parser recurses through a prefix before it reaches the NUL.
    func testLateNULCannotHideNesting() {
        assertTooDeep(Data((String(repeating: #"{"a":"#, count: 480) + "\u{0}").utf8))
    }

    /// The limit must leave room on a 512 KB worker stack for the costliest
    /// thing done with a parsed object: writing it with sorted keys.
    func testLimitFitsAWorkerStack() async throws {
        let data = Data(objects(BoundedJSON.maxDepth).utf8)
        let written = try await Task.detached {
            try JSONSerialization.data(withJSONObject: JSONSerialization.boundedObject(with: data),
                                       options: [.prettyPrinted, .sortedKeys]).count
        }.value
        XCTAssertGreaterThan(written, data.count)
    }
}
