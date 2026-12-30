import Foundation
import XCTest

final class KeybindOverrideMergeTests: XCTestCase {
    private struct Row: Decodable { let action: String }

    private let copy = Data(#"[{"action":"copy","later":[1]}]"#.utf8)
    private let paste = Data(#"[{"action":"paste"},{"action":"copy"}]"#.utf8)

    private func merge(_ existing: Data?, _ backup: Data) throws -> KeybindOverrideMerge.Result {
        try KeybindOverrideMerge.merge(existing: existing, backup: backup) {
            _ = try JSONDecoder().decode([Row].self, from: $0)
        }
    }

    private func deep(_ levels: Int) -> Data {
        Data((#"[{"action":"copy","x":"# + String(repeating: #"{"a":"#, count: levels) + "1"
            + String(repeating: "}", count: levels) + "}]").utf8)
    }

    func testInvalidFirstRestoreDoesNotBlockAValidOne() throws {
        for bad in [Data("not json".utf8), Data(#"{"action":"copy"}"#.utf8), Data(#"[{"key":"a"}]"#.utf8), deep(200)] {
            // Nothing is saved, so the next restore still starts from nothing.
            XCTAssertThrowsError(try merge(nil, bad))
            XCTAssertThrowsError(try merge(copy, bad))
        }
        let first = try merge(nil, copy)
        XCTAssertEqual(first.data, copy)
        XCTAssertEqual(first.restored, 1)
    }

    func testMergeKeepsSavedShortcutsAndUnknownFields() throws {
        let result = try merge(copy, paste)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(result.skipped, 1)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(result.data)) as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["action"] as? String }, ["copy", "paste"])
        XCTAssertEqual(rows.first?["later"] as? [Int], [1])
        XCTAssertNil(try merge(paste, copy).data)
    }

    /// An earlier version could save data that loads as no shortcuts at all.
    func testUnreadableSavedDataIsReplaced() throws {
        for bad in [Data(), Data("not json".utf8), Data(#"[{"key":"a"}]"#.utf8)] {
            XCTAssertEqual(try merge(bad, copy).data, copy)
        }
        // Too deep to merge, but the app can still read it: keep it.
        XCTAssertThrowsError(try merge(deep(200), paste))
    }
}
