#!/usr/bin/env python3
"""Exercise the SSH retry form with the app's profile store and a fake Keychain."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell"
ssh = app / "Features/SSH"
view = (ssh / "Views/SSHConnectionView.swift").read_text()
settings = (ssh / "Config/SSHConfig.swift").read_text()

# Keep the config, initializers and Codable conformance without the global
# preference accessors and command builders that depend on the rest of the app.
config = settings[:settings.index("extension TmuxAutoMode {")]
config += settings[settings.index("nonisolated enum HerdrAutoMode:"):settings.index("extension HerdrAutoMode {")]
config += settings[settings.index("enum TmuxLaunchSelection:"):settings.index("    /// Shared tmux exec command")] + "}\n"

# Run the form's actual save decision and credential handling. Leave out new
# profile creation and the connection dispatcher, which have separate tests.
end = view.index("            if let profileName, let onProfileConnect")
start = view.rindex("        do {", 0, end)
helpers = view[view.index("    private func saveRequestedPasswords"):view.index("    private func chooseSession")]
source = r"""
import Foundation
final class Form {
    enum Method { case password, key }
    struct Hop {
        var savePassword: Bool
        var authMethod = Method.password
        var password = "", trimmedHost = "", trimmedUsername = ""
        var portNumber: Int? = 22
    }
    var hostname = "test.invalid", port = "2222", username = "alice"
    var authMethod = Method.password
    var passwordDraft = SSHPasswordDraft(), savePassword = false
    var jumpHops = [Hop(savePassword: false), Hop(savePassword: false)]
    var saveToRetryProfile = false
    var retryProfile: SSHRetryProfileUpdate?

    func submit(_ config: SSHConfig) throws {
        let profileName: String? = nil
""" + view[start:end] + "        }\n    }\n" + helpers + r"""
}

@main
struct RetryTests {
    static func main() throws {
        let manager = ConnectionProfileManager.shared
        let passwords = SSHPasswordManager.shared
        let originalKey = UUID(), otherDeviceKey = UUID(), replacementKey = UUID()
        var saved = SSHConfig(host: "test.invalid", username: "wrong", keyID: originalKey,
                              cachedIP: "192.0.2.1", agentConfig: .withAllKeys(mode: .perRequest),
                              tmuxAutoEnable: true, launchCommand: "profile command")
        saved.gpgAgentConfig = .withAllKeys(mode: .perRequest)
        saved.hssShorthand = "work"
        saved.cloudInstanceLabel = "Work server"
        saved.askpassConfig = RemoteAskpassConfig(enabled: true)
        saved.terminalType = "xterm"
        saved.multiplexerSessionName = "main"
        saved.portForwardConfig = PortForwardConfig(forwards: [.init(direction: .local, bindPort: 8080,
                                                                     targetHost: "localhost", targetPort: 80)])
        saved.jumpChain = [.init(host: "gateway", username: "ops", authMethod: .key(otherDeviceKey)),
                           .init(host: "jump", username: "ops", authMethod: .savedPassword)]
        var profile = ConnectionProfile(name: "Work", sshConfig: saved, notes: "old", folderPath: "Servers",
                                        tags: ["work"], vpnEnabled: true)
        profile.themeName = "Midnight"
        let other = ConnectionProfile(name: "Other", sshConfig: saved)
        try manager.store.save(profile)
        try manager.store.save(other)

        var failed = saved
        failed.launchCommand = "  temporary override\n"
        failed.multiplexerSessionName = "resume"
        failed.tmuxAutoEnable = false
        failed.herdrAutoEnable = true
        failed.jumpChain[0].authMethod = .key(UUID())
        failed.jumpChain[1].authMethod = .password("resolved")
        let update = SSHRetryProfileUpdate(profileID: profile.id, original: failed, update: manager.updateProfile)!
        precondition(update.name == "Servers/Work")
        let form = Form()
        form.retryProfile = update
        var edited = failed
        edited.launchCommand = "temporary override"
        edited.jumpChain[1].authMethod = .savedPassword
        edited.fallbackKeyIDs = [UUID()]
        form.saveToRetryProfile = true
        try form.submit(edited)
        precondition(manager.writes == 0, "Temporary overrides alone must not trigger sync")
        form.saveToRetryProfile = false
        edited.authMethod = .key(replacementKey)
        edited.username = "alice"
        edited.port = 2222
        try form.submit(edited)
        manager.store.reload()
        precondition(manager.profile(for: profile.id)?.sshConfig == saved && manager.writes == 0)
        print("PASS: unchecked retry leaves the original profile unchanged")

        profile.notes = "updated while retry was open"
        profile.useCount = 7
        try manager.store.save(profile)
        form.saveToRetryProfile = true
        try form.submit(edited)
        manager.store.reload()
        let reloaded = manager.profile(for: profile.id)!
        precondition(manager.store.activeCount == 2)
        precondition(manager.profile(for: other.id)?.sshConfig == saved)
        precondition(reloaded.notes == profile.notes && reloaded.useCount == 7 && reloaded.themeName == "Midnight")
        precondition(reloaded.tags == profile.tags && reloaded.folderPath == profile.folderPath && reloaded.vpnEnabled)
        let config = reloaded.sshConfig
        precondition(config.username == "alice" && config.port == 2222 && config.cachedIP == saved.cachedIP)
        precondition(config.hssShorthand == nil && config.cloudInstanceLabel == saved.cloudInstanceLabel)
        precondition(config.authMethod == .key(replacementKey) && config.fallbackKeyIDs == nil)
        precondition(config.keyResolutionHints?[replacementKey.uuidString] != nil)
        precondition(config.launchCommand == saved.launchCommand && config.tmuxAutoEnable && !config.herdrAutoEnable)
        precondition(config.terminalType == "xterm" && config.multiplexerSessionName == "main")
        precondition(config.jumpChain == saved.jumpChain && config.portForwardConfig == saved.portForwardConfig)
        precondition(config.agentConfig == saved.agentConfig && config.gpgAgentConfig == saved.gpgAgentConfig)
        precondition(config.askpassConfig.enabled && passwords.saved.isEmpty)
        print("PASS: disk reload kept the edited login, port and key on only the source profile")

        let next = SSHRetryProfileUpdate(profileID: profile.id, original: config, update: manager.updateProfile)!
        form.retryProfile = next
        edited = config
        edited.authMethod = .password("once")
        edited.jumpChain[0].authMethod = .password("also once")
        edited.jumpChain[1].authMethod = .password("save hop")
        form.passwordDraft.text = "once"
        form.jumpHops[0].password = "also once"
        form.jumpHops[1] = Form.Hop(savePassword: true, password: "save hop", trimmedHost: "jump", trimmedUsername: "ops")
        edited.launchCommand = "edited"
        edited.portForwardConfig = .none
        edited.tmuxAutoEnable = false
        edited.zmxAutoEnable = true
        passwords.fail = true
        do {
            try form.submit(edited)
            fatalError("Expected a Keychain error")
        } catch TestFailure.keychain {}
        passwords.fail = false
        manager.fail = true
        do {
            try form.submit(edited)
            fatalError("Expected a profile write error")
        } catch TestFailure.write {}
        manager.fail = false
        precondition(manager.writes == 1)
        try form.submit(edited)
        manager.store.reload()
        let updated = manager.profile(for: profile.id)!.sshConfig
        precondition(updated.authMethod == .password("") && updated.jumpChain[0].authMethod == .password(""))
        precondition(updated.jumpChain[1].authMethod == .savedPassword && passwords.saved == ["ops@jump:22": "save hop"])
        precondition(updated.launchCommand == "edited" && updated.zmxAutoEnable && !updated.tmuxAutoEnable)
        precondition(updated.portForwardConfig == .none && edited.authMethod == .password("once"))
        precondition(updated.keyResolutionHints == nil)
        print("PASS: save failures propagate, retry recovers and only the requested hop password is saved")

        // Replace a one-time hop credential with a Keychain reference on retry.
        form.retryProfile = SSHRetryProfileUpdate(profileID: profile.id, original: edited, update: manager.updateProfile)
        form.jumpHops[0] = Form.Hop(savePassword: true, password: "also once", trimmedHost: "gateway", trimmedUsername: "ops")
        try form.submit(edited)
        manager.store.reload()
        precondition(manager.profile(for: profile.id)?.sshConfig.jumpChain[0].authMethod == .savedPassword)
        precondition(passwords.saved["ops@gateway:22"] == "also once")

        form.savePassword = true
        form.passwordDraft = SSHPasswordDraft(prefilling: "once", entry: SSHSavedPassword())
        form.jumpHops = []
        edited.jumpChain = []
        try form.submit(edited)
        manager.store.reload()
        precondition(passwords.saved["alice@test.invalid:2222"] == nil)
        precondition(manager.profile(for: profile.id)?.sshConfig.cachedIP == nil)
        precondition(SSHRetryProfileUpdate(profileID: profile.id, original: config, update: manager.updateProfile) == nil)
        print("PASS: a changed jump route clears the address cache and prefilled passwords are never rewritten")

        func expectUnavailable() throws {
            do {
                try form.submit(edited)
                fatalError("Expected an unavailable profile")
            } catch is SSHRetryProfileUpdate.Unavailable {}
        }
        try expectUnavailable()
        form.retryProfile = SSHRetryProfileUpdate(profileID: profile.id, original: edited, update: manager.updateProfile)
        precondition(form.retryProfile != nil)
        profile = manager.profile(for: profile.id)!
        profile.connectionProtocol = .mosh
        try manager.store.save(profile)
        try expectUnavailable()
        profile.connectionProtocol = .ssh
        try manager.store.save(profile)
        try manager.store.softDelete(id: profile.id)
        try expectUnavailable()
        try manager.store.hardDelete(id: profile.id)
        try expectUnavailable()
        form.retryProfile = nil
        try expectUnavailable()
        precondition(!form.saveToRetryProfile)
        try form.submit(edited)
        precondition(manager.writes == 4)
        print("PASS: stale, converted and deleted profiles cannot be overwritten")
    }
}

// Stand-ins for the app services and unrelated connection types.
struct TrzszConfig { enum TransportMode { case preferred, kcp, quic } }
struct VNCConnectionConfig: Hashable, Codable {
    static let defaultUsername = "user", defaultPort = 5900
    var host: String, port: Int, username: String?
    var displayName: String { host }
}
typealias KVMConnectionConfig = VNCConnectionConfig
struct BrowserProfileConfig: Hashable, Codable { var homepageURL: URL? }
struct MuxSessionTarget: Hashable {}
enum LoginShellCommand { static let pathPrefix = "" }
enum HerdrCoreLaunchCommand { static func isValidSessionName(_ name: String) -> Bool { false } }
struct SSHSavedPassword {
    let id = UUID(), lastModifiedDate = Date()
    static func makeConnectionKey(host: String, port: Int, username: String) -> String { fatalError() }
}
struct KeyResolutionHint: Hashable, Codable {
    var keyName: String
    static func hints(for config: SSHConfig) -> [String: Self]? {
        let ids = ([config.authMethod] + config.jumpChain.map(\.authMethod)).compactMap(\.keyID)
        return ids.isEmpty ? nil : Dictionary(uniqueKeysWithValues: Set(ids).map { ($0.uuidString, Self(keyName: "modified")) })
    }
}
final class SSHKeyManager {
    static let shared = SSHKeyManager()
    func resolveKey(id: UUID, hint: KeyResolutionHint?) -> UUID? { id }
}

enum TestFailure: Error { case keychain, write }
final class SSHPasswordManager {
    static let shared = SSHPasswordManager()
    var saved = [String: String]()
    var fail = false
    func savePassword(_ password: String, host: String, port: Int, username: String) throws {
        if fail { throw TestFailure.keychain }
        saved["\(username)@\(host):\(port)"] = password
    }
    func hasPassword(host: String, port: Int, username: String) -> Bool { true }
    func loadPassword(host: String, port: Int, username: String, batchMode: Bool) async throws -> String { fatalError() }
}

final class ConnectionProfileManager {
    static let shared = ConnectionProfileManager()
    var store = SyncableFileStore<ConnectionProfile>(storeName: "test", directoryURL: URL(filePath: CommandLine.arguments[1]))
    var fail = false
    var writes = 0
    func profile(for id: UUID) -> ConnectionProfile? { store.record(for: id) }
    func updateProfile(_ profile: ConnectionProfile) throws {
        if fail { throw TestFailure.write }
        precondition(([profile.sshConfig.authMethod] + profile.sshConfig.jumpChain.map(\.authMethod))
                     .allSatisfy { $0.password?.isEmpty != false }, "Leaked an inline password to profile manager")
        try store.save(profile)
        writes += 1
    }
}
nonisolated enum Rex { static let decoder = JSONDecoder() }
"""

files = [
    "Core/Sync/SyncableFileStore", "Core/Sync/SyncableRecord",
    "Features/Profiles/SSHRetryProfileUpdate", "Features/Profiles/ConnectionProfile",
    "Features/Profiles/ProfileExtensionPayload", "Features/SSH/Config/SSHConfig+AuthMethod",
    "Features/SSH/Config/SSHConfig+Location", "Features/SSH/Keys/SSHPasswordDraft",
    "Features/SSH/Agent/SSHAgentConfig", "Features/SSH/Agent/SSHAgentSignPurpose",
    "Features/GPG/Agent/GPGAgentConfig", "Features/PortForwarding/PortForwardConfig",
    "Features/Askpass/RemoteAskpassConfig", "Features/Mosh/Config/MoshPortRange",
    "Features/TSSH/Config/TSSHRelaySettings", "Features/Rex/Protocol/RexServerLocation",
]
with tempfile.TemporaryDirectory() as directory:
    scratch = Path(directory)
    (scratch / "SSHConfig.swift").write_text(config)
    (scratch / "Check.swift").write_text(source)
    subprocess.run(["xcrun", "swiftc", "-j", "2", "-swift-version", "5", "-default-isolation", "MainActor",
                    "-parse-as-library", *[app / (s + ".swift") for s in files],
                    scratch / "SSHConfig.swift", scratch / "Check.swift", "-o", scratch / "check"], check=True)
    subprocess.run([scratch / "check", scratch / "profiles"], check=True)
