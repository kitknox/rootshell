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

    /// The same limits hold through the messages that carry the layouts.
    func testRexLimitsOnTheWire() throws {
        try checkLimits(leaf: #"{"block_id":"b"}"#) { before, after in
            #"{"split":{"direction":"horizontal","ratio":0.5,"before":\#(before),"after":\#(after)}}"#
        } decode: { layout in
            struct Reply: Decodable { let view: View }
            struct View: Decodable { let windows: [Window] }
            struct Window: Decodable { let layers: [Layer] }
            struct Layer: Decodable { let layout: RexLayoutNode }
            var message = Data(#"{"type":"response","id":"1","seq":1,"payload":{"view":{"windows":[{"layers":[{"layout":"#.utf8)
            message.append(layout)
            message.append(Data("}]}]}}}".utf8))
            guard case .response(_, _, .success(let payload)) = try RexInbound.parse(message) else {
                return XCTFail("Not a response")
            }
            _ = try Rex.decoder.decode(Reply.self, from: payload)
        }
    }

    func testTmuxDepthLimitOnTheWire() {
        func layout(splits: Int) -> String {
            var id = 0
            func pane() -> String {
                id += 1
                return #"{"t":"p","w":10,"h":10,"x":0,"y":0,"i":0,"I":"%\#(id)"}"#
            }
            var tree = pane()
            for _ in 0..<splits { tree = #"{"t":"h","w":10,"h":10,"x":0,"y":0,"c":[\#(pane()),\#(tree)]}"# }
            return #"{"V":2,"L":\#(tree)}"#
        }
        XCTAssertEqual(TmuxWindowLayout.parse(layout(splits: 63))?.paneIDs.count, 64)
        XCTAssertNil(TmuxWindowLayout.parse(layout(splits: 64)))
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
