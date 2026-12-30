import XCTest
@testable import RootshellPushKit

final class PushAPIErrorTests: XCTestCase {
    func testErrorFieldsAreReadIndependently() throws {
        func body(_ json: String) throws -> ErrorBody {
            try JSONDecoder().decode(ErrorBody.self, from: Data(json.utf8))
        }
        let codeOnly = try body(#"{"error":"revoked","message":{"text":"x"}}"#)
        XCTAssertEqual(codeOnly.error, "revoked")
        XCTAssertNil(codeOnly.message)
        let messageOnly = try body(#"{"error":7,"message":"Try later"}"#)
        XCTAssertNil(messageOnly.error)
        XCTAssertEqual(messageOnly.message, "Try later")
    }
}
