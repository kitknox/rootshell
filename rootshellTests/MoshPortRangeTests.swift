import XCTest

final class MoshPortRangeTests: XCTestCase {
    func testServerPortArguments() throws {
        XCTAssertEqual(MoshPortRange.standard.rawValue, "60000:61000")
        let range = try XCTUnwrap(MoshPortRange(rawValue: "60060:60069"))
        XCTAssertEqual(range.ports, 60060...60069)
        XCTAssertEqual(range.rawValue, "60060:60069")
        XCTAssertEqual(MoshPortRange(rawValue: "65535")?.ports, 65535...65535)
        XCTAssertEqual(MoshPortRange(rawValue: "60060:60060")?.rawValue, "60060")
    }

    func testFieldInput() throws {
        XCTAssertEqual(MoshPortRange.Input(" \n "), .inherit)
        XCTAssertEqual(MoshPortRange.Input(" 60060: "), .invalid)
        let range = try XCTUnwrap(MoshPortRange(rawValue: "60060:60069"))
        XCTAssertEqual(MoshPortRange.Input(" 60060:60069 \n"), .range(range))
        XCTAssertEqual(MoshPortRange(rawValue: "1024")?.ports, 1024...1024)
    }

    func testInvalidPorts() {
        for value in ["", "0", "-1", "1023", "1023:1024", "65536", "1024:65536", "60001:60000",
                      "60000:", ":60000", "60000:60001:60002", "+2222", "2222;echo"] {
            XCTAssertNil(MoshPortRange(rawValue: value), value)
        }
    }

    func testServerResponsePortBounds() throws {
        let key = "AAAAAAAAAAAAAAAAAAAAAA"
        XCTAssertEqual(try MoshBase64Key.parseServerResponse("MOSH CONNECT 65535 \(key)").port, 65535)
        for port in ["0", "-1", "65536", "4294967296", "99999999999999999999"] {
            XCTAssertThrowsError(try MoshBase64Key.parseServerResponse("MOSH CONNECT \(port) \(key)"), port)
        }
    }

    func testProfileJSONUsesValidatedString() throws {
        let range = try XCTUnwrap(MoshPortRange(rawValue: "60060:60069"))
        let data = try JSONEncoder().encode(range)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #""60060:60069""#)
        XCTAssertEqual(try JSONDecoder().decode(MoshPortRange.self, from: data), range)
        XCTAssertThrowsError(try JSONDecoder().decode(MoshPortRange.self, from: Data(#""60900:60800""#.utf8)))
    }
}
