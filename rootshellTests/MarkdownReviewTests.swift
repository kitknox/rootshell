import Foundation
import XCTest

@MainActor
final class MarkdownReviewTests: XCTestCase {
    private func reviewURL(_ key: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "MarkdownReviews")
            .appending(path: MarkdownReview.digest(key) + ".json")
    }

    func testRepeatedContextUsesOnlyUnambiguousHeadingOutsideFences() async throws {
        let key = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: reviewURL(key)) }
        let first = MarkdownReview(key: key)
        let second = MarkdownReview(key: key)
        let source = "# Target\n```sh\n# Not a heading\n```\nRepeat"
        try await first.update(source)
        try first.change("comment", id: "", line: 5, end: 5, quote: "", text: "Check", author: "A")
        XCTAssertEqual(first.notes.first?.heading, "# Target")
        let repeated = "# Other\n" + String(repeating: "Repeat\n", count: 100_000) + source
        try await first.update(repeated)
        try await second.update(repeated)
        XCTAssertEqual(first.notes.first?.line, 100_006)
        XCTAssertEqual(first.notes, second.notes)
        try await second.update(repeated + "\nRepeat")
        XCTAssertEqual(second.notes.first?.outdated, true)
        XCTAssertEqual(first.notes.first?.outdated, false)
    }

    func testConcurrentReadersPreserveEditsAndOverlappingMatches() async throws {
        let key = UUID().uuidString
        defer { try? FileManager.default.removeItem(at: reviewURL(key)) }
        let first = MarkdownReview(key: key)
        let second = MarkdownReview(key: key)
        try await first.update("a\na")
        try await second.update("a\na")
        try first.change("comment", id: "", line: 1, end: 2, quote: "", text: "One", author: "A")
        try second.change("comment", id: "", line: 2, end: 2, quote: "", text: "Two", author: "B")
        XCTAssertEqual(first.notes.map(\.text), ["One", "Two"])
        try await first.update("a\na\na")
        XCTAssertEqual(first.notes.first?.outdated, true)
        let id = try XCTUnwrap(first.notes.first?.id.uuidString)
        try first.change("resolve", id: id, line: 0, end: 0, quote: "", text: "", author: "A")
        XCTAssertEqual(first.notes.first?.resolved, true)
        XCTAssertEqual(second.notes.first?.resolved, true)
        let saved = try JSONDecoder().decode([MarkdownNote].self, from: Data(contentsOf: reviewURL(key)))
        XCTAssertEqual(saved.map(\.text), ["One", "Two"])
    }
}
