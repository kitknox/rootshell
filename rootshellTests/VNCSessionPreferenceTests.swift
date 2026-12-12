import XCTest

// The unhosted test bundle compiles the VNC models directly. These stand-ins
// cover the unrelated profile and inline SSH types. Tests use direct routes
// or a jump profile ID, never inline SSH credentials.
struct ConnectionProfile {}
nonisolated struct SSHConfig: Codable, Hashable, Sendable {}
nonisolated enum SerializableConnectionConfig {
    nonisolated struct SSHConfigSafe: Codable, Equatable, Sendable {
        init(from config: SSHConfig) { fatalError("Unexpected inline SSH jump") }
        func toSSHConfig() -> SSHConfig { fatalError("Unexpected inline SSH jump") }
        var needsPassword: Bool { fatalError("Unexpected inline SSH jump") }
    }
}

final class VNCSessionPreferenceTests: XCTestCase {
    private typealias Preference = VNCConnectionConfig.SessionPreference
    private typealias WindowConfig = SerializableConnectionConfig.VNCConfigSafe

    @MainActor
    func testStreamResolutionRoundTripsIndependentlyOfQualityAndWindowState() throws {
        for resolution in [VNCConnectionConfig.StreamResolution.half, .automatic, .original] {
            let config = VNCConnectionConfig(
                host: "mac", quality: .standard, streamResolution: resolution)
            let data = try JSONEncoder().encode(config)
            XCTAssertEqual(try JSONDecoder().decode(VNCConnectionConfig.self, from: data), config)
            let state = try JSONEncoder().encode(WindowConfig(from: config))
            let restored = try JSONDecoder().decode(WindowConfig.self, from: state)
            XCTAssertEqual(restored.toVNCConfig(), config)
        }
    }

    func testLegacyAndUnknownStreamResolutionsUseOriginal() throws {
        for value: Any? in [nil, "future", 50] {
            var profile: [String: Any] = ["host": "mac", "quality": "standard"]
            profile["streamResolution"] = value
            let data = try JSONSerialization.data(withJSONObject: profile)
            let config = try JSONDecoder().decode(VNCConnectionConfig.self, from: data)
            XCTAssertEqual(config.streamResolution, .original)
            XCTAssertEqual(config.quality, .standard)
        }
    }

    func testOnlySeparateSessionsRequireAnAccount() {
        for username: String? in [nil, "", "  \n\t"] {
            XCTAssertNotNil(Preference.separateSession.validationError(username: username, security: .automatic))
        }
        for security in VNCConnectionConfig.SecurityPreference.allCases {
            XCTAssertNil(Preference.shareConsole.validationError(username: nil, security: security))
            let error = Preference.separateSession.validationError(username: "alex", security: security)
            switch security {
            case .none, .vncPassword:
                XCTAssertNotNil(error)
            case .automatic, .appleDH, .appleARD, .appleSRP:
                XCTAssertNil(error)
            }
        }
    }

    func testSeparateLoginRestrictsAutomaticButPreservesExplicitAppleMethods() {
        var config = VNCConnectionConfig(host: "mac", username: "alex")
        XCTAssertEqual(config.effectiveSecurity, .automatic)
        config.sessionPreference = .separateSession
        XCTAssertEqual(config.effectiveSecurity, .appleARD)
        XCTAssertEqual(config.security, .automatic)
        for method in [VNCConnectionConfig.SecurityPreference.appleSRP, .appleDH, .appleARD] {
            config.security = method
            XCTAssertEqual(config.effectiveSecurity, method)
        }
    }

    func testProfilesForSameAccountRoundTripIndependently() throws {
        let shared = VNCConnectionConfig(host: "mac", username: "alex")
        var separate = shared
        separate.sessionPreference = .separateSession
        let data = try JSONEncoder().encode([shared, separate])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertNil(rows[0]["sessionPreference"])
        XCTAssertEqual(rows[1]["sessionPreference"] as? String, "separateSession")
        XCTAssertEqual(try JSONDecoder().decode([VNCConnectionConfig].self, from: data), [shared, separate])
    }

    func testUnknownOrMalformedPreferencePreservesOtherProfileFields() throws {
        for value: Any in ["future", 42, ["invalid"], NSNull()] {
            let data = try JSONSerialization.data(withJSONObject: [
                "host": "mac", "username": "alex", "sessionPreference": value
            ])
            let config = try JSONDecoder().decode(VNCConnectionConfig.self, from: data)
            XCTAssertEqual(config, VNCConnectionConfig(host: "mac", username: "alex"))
        }
    }

    @MainActor
    func testWindowRestorationKeepsPreferenceAndDefaultsLegacyStateToConsole() throws {
        var config = VNCConnectionConfig(
            host: "mac", username: "alex", quality: .standard,
            sessionPreference: .separateSession, jump: .sshProfile(UUID()))
        let data = try JSONEncoder().encode(WindowConfig(from: config))
        let restored = try JSONDecoder().decode(WindowConfig.self, from: data)
        XCTAssertEqual(restored.toVNCConfig(), config)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "sessionPreference")
        let oldState = try JSONDecoder().decode(
            WindowConfig.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(oldState.sessionPreference)
        config.sessionPreference = .shareConsole
        XCTAssertEqual(oldState.toVNCConfig(), config)
    }

    func testSnapshotEndpointsKeepLegacyConsoleKeyAndIsolateSeparateDesktop() throws {
        let key = "alex@mac:5900 via direct"
        let route = RemoteScreenRoute(passwordKey: key, jumpProfile: nil, isUnresolved: false)
        XCTAssertEqual(route.snapshotEndpoint(for: .shareConsole), key)
        let separate = try XCTUnwrap(route.snapshotEndpoint(for: .separateSession))
        XCTAssertNotEqual(separate, key)
        XCTAssertEqual(route.snapshotEndpoint(for: .separateSession), separate)

        let unresolved = RemoteScreenRoute(passwordKey: key, jumpProfile: nil, isUnresolved: true)
        XCTAssertNil(unresolved.snapshotEndpoint(for: .shareConsole))
        XCTAssertNil(unresolved.snapshotEndpoint(for: .separateSession))
    }
}
