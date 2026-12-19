#!/usr/bin/env python3
"""Check the route, profile association and transport settings sent by Quick Connect."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell"
ssh = app / "Features/SSH"
view = (ssh / "Views/SSHConnectionView.swift").read_text()
start = view.index("\n        isConnecting = true\n", view.index("// SSH connection handling"))
end = view.index("\n    }", start)
profile = (app / "Features/Profiles/ConnectionProfile.swift").read_text()
modes = profile[profile.index("enum ConnectionProtocol:"):profile.index("struct ConnectionProfile:")]

# Compile the real transport configs with fixed preferences and no UI or Keychain.
source = r"""
import Foundation

struct SettingsStore {
    static let shared = SettingsStore()
    func value<T>(_ value: T) -> T { value }
}
enum Settings {
    enum Roam {
        static let moshUDPPorts = "60100:60199", moshAltScreen = true
        static let predictionMode = MoshConfig.PredictionMode.adaptive
        static let predictOverwrite = false, holePunch = false, trzszKeepPendingInput = false
        static let trzszTransportMode = TrzszConfig.TransportMode.quic
        static let trzszUDPPortMin = 61100, trzszUDPPortMax = 61199
    }
}
struct HolePunchConfig: Codable, Hashable { let enabled: Bool }
enum LocaleHelper { static let effectiveLocale: String? = nil }
struct ResumeDebugLogger {
    static let shared = ResumeDebugLogger()
    let isEnabled = false
}
struct SSHConfig: Codable, Hashable {
    enum Auth: Codable, Hashable { case savedPassword, password(String), key(UUID) }
    struct JumpHostConfig: Codable, Hashable {
        var host: String
        var port = 22, username = "ops"
        var authMethod: Auth = .savedPassword
    }
    var host = "app.local", port = 2222, username = "deploy"
    var cachedIP: String? = "192.0.2.1"
    var authMethod: Auth = .savedPassword
    var jumpChain: [JumpHostConfig] = []
    var displayName: String { host }
    var effectiveMoshSessionCommand: String { "$SHELL" }
    var effectiveTerminalType: String { "xterm-256color" }
    static let remoteExecPathPrefix = ""
    static func shellSingleQuote(_ s: String) -> String { LoginShellCommand.singleQuoted(s) }
}
""" + modes + r"""
struct ConnectionProfile: Equatable {
    let id = UUID()
    var sshConfig: SSHConfig
    var connectionProtocol: ConnectionProtocol = .ssh
    var moshUDPPorts: MoshPortRange?
    var trzszTransportMode: ProfileTransportMode = .default
    var trzszPortMin: Int?, trzszPortMax: Int?, trzszMTU: Int?
    var trzszServerPath: String?, trzszConnectTimeoutSec: Int?
}
var transportFailures: [String] = []

func check(_ name: String, _ saved: ConnectionProfile?, keepsProfile: Bool,
           keepOverrides: Bool = false,
           switchTo: ConnectionProtocol? = nil,
           edit: (inout SSHConfig) -> Void = { _ in }) {
    var edited = saved?.sshConfig ?? SSHConfig()
    edit(&edited)
    let quickConnectProfile = saved
    let connectionProtocol = switchTo ?? saved?.connectionProtocol ?? .ssh
    let splitOption = 1
    var isConnecting = false
    var opened: [(UUID?, SSHConfig, ConnectionProtocol)] = []
    let onProfileConnect: ((ConnectionProfile, Int) -> Void)? = { profile, _ in
        opened.append((profile.id, profile.sshConfig, profile.connectionProtocol))
        var expected = saved
        expected?.sshConfig = edited
        if profile != expected { transportFailures.append("\(name) changed the profile's settings") }
    }
    let onMoshConnect: ((MoshConfig, Int) -> Void)? = { config, _ in
        opened.append((nil, config.sshConfig, .mosh))
        let ports = keepOverrides ? "60060:60069" : "60100:60199"
        if !config.serverCommand().contains(" -p \(ports) ") {
            transportFailures.append("\(name) Mosh used \(config.udpPorts.rawValue), expected \(ports)")
        }
    }
    let onTrzszConnect: ((TrzszConfig, Int) -> Void)? = { config, _ in
        opened.append((nil, config.sshConfig, .trzsz))
        let expected = keepOverrides
            ? TrzszConfig(sshConfig: edited, transportMode: .kcp, udpPortMin: 62000, udpPortMax: 62009,
                          serverPath: "/opt/test/tsshd", mtu: 1280, connectTimeoutSec: 17)
            : TrzszConfig(sshConfig: edited, transportMode: .preferred)
        if config != expected {
            let timeout = config.connectTimeoutSec.map(String.init) ?? "default"
            transportFailures.append("\(name) tssh used \(config.transportMode) \(config.udpPortRange), "
                + "MTU \(config.mtu), path \(config.serverPath ?? "default"), timeout \(timeout)")
        }
    }
    func onConnect(_ config: SSHConfig, _ split: Int) { opened.append((nil, config, .ssh)) }
    func close() {}
    func connect(_ config: SSHConfig) {
""" + view[start:end] + r"""
    }
    connect(edited)
    guard isConnecting, opened.count == 1, let (id, config, kind) = opened.first,
          config == edited, kind == connectionProtocol else {
        print("FAIL: \(name) did not open the edited connection exactly once")
        exit(1)
    }
    guard id == (keepsProfile ? saved?.id : nil) else {
        print("FAIL: \(name) kept profile=\(id != nil)")
        exit(1)
    }
}

let direct = ConnectionProfile(sshConfig: SSHConfig())
var routed = direct
routed.sshConfig.jumpChain = [.init(host: "gateway"), .init(host: "bastion")]
check("remove all hops", routed, keepsProfile: false) { $0.jumpChain = [] }
check("remove last hop", routed, keepsProfile: false) { $0.jumpChain.removeLast() }
check("add first hop", direct, keepsProfile: false) { $0.jumpChain.append(.init(host: "gateway")) }
check("add last hop", routed, keepsProfile: false) { $0.jumpChain.append(.init(host: "proxy")) }
check("reorder hops", routed, keepsProfile: false) { $0.jumpChain.reverse() }
check("replace first hop", routed, keepsProfile: false) { $0.jumpChain[0].host = "proxy" }
check("change second port", routed, keepsProfile: false) { $0.jumpChain[1].port = 2200 }
check("change second user", routed, keepsProfile: false) { $0.jumpChain[1].username = "Ops" }
print("PASS: added, removed, reordered and edited hops open without the source profile")

check("cached IP", routed, keepsProfile: false) { $0.host = "192.0.2.1" }
check("destination case", routed, keepsProfile: false) { $0.host = "APP.local" }
check("destination port", routed, keepsProfile: false) { $0.port = 22 }
check("destination user", routed, keepsProfile: false) { $0.username = "Deploy" }
check("direct", direct, keepsProfile: true)
check("unchanged route", routed, keepsProfile: true)
check("jump host case", routed, keepsProfile: true) { $0.jumpChain[0].host = "GATEWAY" }
check("new credentials", routed, keepsProfile: true) {
    $0.authMethod = .password("test")
    $0.jumpChain[0].authMethod = .key(UUID())
    $0.jumpChain[1].authMethod = .password("test")
}
print("PASS: matching routes keep the profile and use the edited credentials")

for kind in [ConnectionProtocol.mosh, .trzsz] {
    check("no profile", nil, keepsProfile: false, switchTo: kind)
    check("switch from SSH", routed, keepsProfile: false, switchTo: kind)
    var other = ConnectionProfile(sshConfig: routed.sshConfig, connectionProtocol: kind)
    check("inherited settings", other, keepsProfile: false) { $0.jumpChain = [] }
    other.moshUDPPorts = MoshPortRange(rawValue: "60060:60069")
    other.trzszTransportMode = .kcp
    other.trzszPortMin = 62000
    other.trzszPortMax = 62009
    other.trzszMTU = 1280
    other.trzszServerPath = "/opt/test/tsshd"
    other.trzszConnectTimeoutSec = 17
    check("same protocol", other, keepsProfile: true)
    check("password", other, keepsProfile: true) { $0.authMethod = .password("test") }
    check("remove hops", other, keepsProfile: false, keepOverrides: true) { $0.jumpChain = [] }
    check("replace hop", other, keepsProfile: false, keepOverrides: true) {
        $0.jumpChain[0].host = "proxy"
        $0.authMethod = .key(UUID())
    }
    check("cached IP", other, keepsProfile: false) { $0.host = "192.0.2.1" }
    check("change host", other, keepsProfile: false) { $0.host = "APP.local" }
    check("change port", other, keepsProfile: false) { $0.port = 22 }
    check("change user", other, keepsProfile: false) { $0.username = "Deploy" }
    check("switch protocol", other, keepsProfile: false, switchTo: kind == .mosh ? .trzsz : .mosh)
}
if !transportFailures.isEmpty {
    for failure in transportFailures { print("FAIL: \(failure)") }
    exit(1)
}
print("PASS: route edits preserve Mosh ports and tssh mode, ports, MTU, server path and timeout")
print("PASS: new destinations, protocol switches and profiles without overrides use preferences")
"""

with tempfile.TemporaryDirectory() as tmp:
    test = Path(tmp) / "main.swift"
    test.write_text(source)
    program = Path(tmp) / "test"
    mosh = app / "Features/Mosh/Config"
    tssh = app / "Features/TSSH/Config"
    subprocess.run(["swiftc", ssh / "Config/SSHConfig+Location.swift", app / "Core/Shell/LoginShellCommand.swift",
                    mosh / "MoshPortRange.swift", mosh / "MoshConfig.swift",
                    tssh / "TsshdServerCommand.swift", tssh / "TSSHConfig.swift", test, "-o", program], check=True)
    raise SystemExit(subprocess.run([program]).returncode)
