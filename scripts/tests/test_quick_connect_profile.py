#!/usr/bin/env python3
"""Check which callback Quick Connect uses after editing a saved profile."""
from pathlib import Path
import subprocess
import tempfile

ssh = Path(__file__).resolve().parents[2] / "rootshell/Features/SSH"
view = (ssh / "Views/SSHConnectionView.swift").read_text()
start = view.index("        if var profile = quickConnectProfile,")
end = view.index("\n    }", start)

# Run the form's dispatch and the app's account comparison without a UI or Keychain.
source = r"""
import Foundation

struct SSHConfig: Equatable {
    enum Auth: Equatable { case savedPassword, password(String), key(UUID) }
    struct JumpHostConfig: Equatable {
        var host: String
        var port = 22, username = "ops"
        var authMethod: Auth = .savedPassword
    }
    var host = "app.local", port = 2222, username = "deploy"
    var cachedIP: String? = "192.0.2.1"
    var authMethod: Auth = .savedPassword
    var jumpChain: [JumpHostConfig] = []
}
enum ConnectionProtocol { case ssh, mosh, trzsz }
struct ConnectionProfile {
    let id = UUID()
    var sshConfig: SSHConfig
    var connectionProtocol: ConnectionProtocol = .ssh
}
struct MoshConfig { let sshConfig: SSHConfig }
struct TrzszConfig {
    enum Mode { case preferred }
    let sshConfig: SSHConfig
    let transportMode: Mode
}

func check(_ name: String, _ saved: ConnectionProfile, keepsProfile: Bool,
           switchTo: ConnectionProtocol? = nil,
           edit: (inout SSHConfig) -> Void = { _ in }) {
    var edited = saved.sshConfig
    edit(&edited)
    let quickConnectProfile: ConnectionProfile? = saved
    let connectionProtocol = switchTo ?? saved.connectionProtocol
    let splitOption = 1
    var opened: [(UUID?, SSHConfig, ConnectionProtocol)] = []
    let onProfileConnect: ((ConnectionProfile, Int) -> Void)? = { profile, _ in
        opened.append((profile.id, profile.sshConfig, profile.connectionProtocol))
    }
    let onMoshConnect: ((MoshConfig, Int) -> Void)? = { config, _ in opened.append((nil, config.sshConfig, .mosh)) }
    let onTrzszConnect: ((TrzszConfig, Int) -> Void)? = { config, _ in opened.append((nil, config.sshConfig, .trzsz)) }
    func onConnect(_ config: SSHConfig, _ split: Int) { opened.append((nil, config, .ssh)) }
    func close() {}
    func connect(_ config: SSHConfig) {
""" + view[start:end] + r"""
    }
    connect(edited)
    guard opened.count == 1, let (id, config, kind) = opened.first,
          config == edited, kind == connectionProtocol else {
        print("FAIL: \(name) did not open the edited connection exactly once")
        exit(1)
    }
    guard id == (keepsProfile ? saved.id : nil) else {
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
for kind in [ConnectionProtocol.mosh, .trzsz] {
    check("switch protocol", routed, keepsProfile: false, switchTo: kind)
    let other = ConnectionProfile(sshConfig: routed.sshConfig, connectionProtocol: kind)
    check("same protocol", other, keepsProfile: true)
    check("remove hops", other, keepsProfile: false) { $0.jumpChain = [] }
}
print("PASS: the destination and protocol must still match exactly")

check("direct", direct, keepsProfile: true)
check("unchanged route", routed, keepsProfile: true)
check("jump host case", routed, keepsProfile: true) { $0.jumpChain[0].host = "GATEWAY" }
check("new credentials", routed, keepsProfile: true) {
    $0.authMethod = .password("test")
    $0.jumpChain[0].authMethod = .key(UUID())
    $0.jumpChain[1].authMethod = .password("test")
}
print("PASS: matching routes keep the profile and use the edited credentials")
"""

with tempfile.TemporaryDirectory() as tmp:
    test = Path(tmp) / "main.swift"
    test.write_text(source)
    program = Path(tmp) / "test"
    subprocess.run(["swiftc", ssh / "Config/SSHConfig+Location.swift", test, "-o", program], check=True)
    raise SystemExit(subprocess.run([program]).returncode)
