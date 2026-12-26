import Security
import XCTest

nonisolated final class RemoteAskpassSavedPasswordTests: XCTestCase {
    private let sudo = RemoteAskpassSavedPassword(
        host: "Studio.local", port: 22, user: "ops", prompt: "[sudo] password for ops:"
    )

    func testAccountRoundTrips() {
        let parsed = RemoteAskpassSavedPassword(attributes: [kSecAttrAccount as String: sudo.account])
        XCTAssertEqual(parsed, sudo)
        XCTAssertEqual(parsed?.connection, "ops@studio.local:22")
        XCTAssertEqual(parsed?.prompt, "[sudo] password for ops:")
        XCTAssertNil(RemoteAskpassSavedPassword(attributes: [:]))
        XCTAssertNil(RemoteAskpassSavedPassword(attributes: [kSecAttrAccount as String: "no prompt line"]))
    }

    /// A saved password must never be offered to another host, port, user or prompt.
    func testEveryPartOfTheRequestSelectsTheEntry() {
        let same = RemoteAskpassSavedPassword(host: "studio.LOCAL", port: 22, user: "ops", prompt: sudo.prompt)
        XCTAssertEqual(same.account, sudo.account)
        let others = [
            RemoteAskpassSavedPassword(host: "studio2.local", port: 22, user: "ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 2222, user: "ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "Ops", prompt: sudo.prompt),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "ops", prompt: "GitHub token"),
            RemoteAskpassSavedPassword(host: "studio.local", port: 22, user: "ops", prompt: ""),
        ]
        XCTAssertEqual(Set(others.map(\.account) + [sudo.account]).count, others.count + 1)
    }

    func testPasswordStaysOnDeviceBehindUserPresence() throws {
        let query = try sudo.passwordAttributes("secret", accessGroup: "test")
        XCTAssertEqual(query[kSecValueData as String] as? Data, Data("secret".utf8))
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertNotNil(query[kSecAttrAccessControl as String])
        // Accessibility belongs to the access control; the Keychain rejects both.
        XCTAssertNil(query[kSecAttrAccessible as String])
    }

    /// Listing and checking for an entry read only this item, so they never prompt.
    func testIndexEntryHoldsNoSecret() {
        let query = sudo.indexAttributes(accessGroup: "test")
        XCTAssertNil(query[kSecValueData as String])
        XCTAssertNil(query[kSecAttrAccessControl as String])
        XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertEqual(
            query[kSecAttrAccessible as String] as? String,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String
        )
        XCTAssertNotEqual(
            query[kSecAttrService as String] as? String,
            sudo.passwordQuery(accessGroup: "test")[kSecAttrService as String] as? String
        )
    }
}
