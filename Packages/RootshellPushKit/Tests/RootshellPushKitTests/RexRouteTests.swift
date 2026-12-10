import XCTest
@testable import RootshellPushKit

final class RexRouteTests: XCTestCase {
    func testRexBlockRoundTripsUnderWireName() throws {
        let route = PushRoute(pane: "inherited", rexBlock: "block:01a25ce1-cb72-7e6f-bfa4-20dad6abe631")
        let data = try JSONEncoder().encode(route)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["rex_block"] as? String, "block:01a25ce1-cb72-7e6f-bfa4-20dad6abe631")
        XCTAssertEqual(try JSONDecoder().decode(PushRoute.self, from: data), route)
        XCTAssertTrue(route.hasRexRoute)
        XCTAssertFalse(route.hasHerdrRoute)
    }

    func testRoutesWithoutRexBlockStayNonRex() throws {
        let old = try JSONDecoder().decode(PushRoute.self, from: Data(#"{"pane":"p","tmux_pane":"%3"}"#.utf8))
        XCTAssertNil(old.rexBlock)
        XCTAssertFalse(old.hasRexRoute)
        XCTAssertFalse(PushRoute(rexBlock: "").hasRexRoute)
    }
}
