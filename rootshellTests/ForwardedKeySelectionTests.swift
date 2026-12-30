import XCTest

@MainActor
final class ForwardedKeySelectionTests: XCTestCase {
    /// The stored shape builds before `ForwardedKeySelection` read and write.
    private struct LegacyConfig: Codable {
        var enabled = true
        var approvalMode = "auto"
        var forwardedKeyIDs: Set<UUID>
        var remoteSocketPath = "/tmp/S.gpg-agent"

        func allows(_ id: UUID) -> Bool { forwardedKeyIDs.isEmpty || forwardedKeyIDs.contains(id) }
    }

    private let picked = UUID()
    private let other = UUID()

    func testNoKeysSelectedAllowsNothing() {
        XCTAssertFalse(ForwardedKeySelection.only([]).allows(picked))
        XCTAssertTrue(ForwardedKeySelection.only([picked]).allows(picked))
        XCTAssertFalse(ForwardedKeySelection.only([picked]).allows(other))
        XCTAssertTrue(ForwardedKeySelection.all.allows(other))
    }

    func testSelectionSurvivesSaving() throws {
        for selection in [ForwardedKeySelection.all, .only([]), .only([picked])] {
            XCTAssertEqual(try resaved(ssh(selection), as: SSHAgentConfig.self), ssh(selection))
            XCTAssertEqual(try resaved(gpg(selection), as: GPGAgentConfig.self), gpg(selection))
        }
    }

    func testReadsOlderBuilds() throws {
        for (ids, selection) in [(Set<UUID>(), ForwardedKeySelection.all), ([picked], .only([picked]))] {
            let legacy = LegacyConfig(forwardedKeyIDs: ids)
            XCTAssertEqual(try resaved(legacy, as: SSHAgentConfig.self).forwardedKeys, selection)
            XCTAssertEqual(try resaved(legacy, as: GPGAgentConfig.self).forwardedKeys, selection)
        }
    }

    /// Configs sync to devices still on an older build, which may save them back.
    func testNoKeysStaysNoKeysThroughOlderBuilds() throws {
        let legacy = try resaved(gpg(.only([])), as: LegacyConfig.self)
        XCTAssertFalse(legacy.allows(picked))
        XCTAssertEqual(try resaved(legacy, as: GPGAgentConfig.self).forwardedKeys, .only([]))
        XCTAssertEqual(try resaved(legacy, as: SSHAgentConfig.self).forwardedKeys, .only([]))
    }

    private func ssh(_ keys: ForwardedKeySelection) -> SSHAgentConfig {
        SSHAgentConfig(enabled: true, approvalMode: .autoApprove, forwardedKeys: keys)
    }

    private func gpg(_ keys: ForwardedKeySelection) -> GPGAgentConfig {
        GPGAgentConfig(enabled: true, approvalMode: .autoApprove, forwardedKeys: keys,
                       remoteSocketPath: "/tmp/S.gpg-agent")
    }

    private func resaved<T: Decodable>(_ value: some Encodable, as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(value))
    }
}
