import Foundation
import XCTest

final class LayoutLimitTests: XCTestCase {
    func testHerdrLimits() throws {
        try checkLimits(leaf: #"{"type":"pane","pane_id":"p"}"#) { first, second in
            #"{"type":"split","direction":"right","ratio":0.5,"first":\#(first),"second":\#(second)}"#
        } decode: { data in
            _ = try HerdrControl.decoder.decode(HerdrControl.ExportedLayoutNode.self, from: data)
        }
    }

    func testRexLimits() throws {
        try checkLimits(leaf: #"{"block_id":"b"}"#) { before, after in
            #"{"split":{"direction":"horizontal","ratio":0.5,"before":\#(before),"after":\#(after)}}"#
        } decode: { data in
            _ = try Rex.decoder.decode(RexLayoutNode.self, from: data)
        }
    }

    private func checkLimits(
        leaf: String, split: (String, String) -> String, decode: (Data) throws -> Void
    ) throws {
        func assertRejected(_ json: String, line: UInt = #line) {
            XCTAssertThrowsError(try decode(Data(json.utf8)), line: line) { error in
                guard case DecodingError.dataCorrupted = error else {
                    return XCTFail("Unexpected error \(error)", line: line)
                }
            }
        }

        var deep = leaf
        for _ in 1..<64 { deep = split(leaf, deep) }
        try decode(Data(deep.utf8))
        assertRejected(split(leaf, deep))

        // A full binary tree has an odd node count. Test 2047 and 2049.
        var wide = leaf
        for _ in 0..<10 { wide = split(wide, wide) }
        try decode(Data(wide.utf8))
        assertRejected(split(wide, leaf))
    }
}
