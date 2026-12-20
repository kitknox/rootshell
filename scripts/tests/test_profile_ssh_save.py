#!/usr/bin/env python3
"""Exercise the profile editor's SSH target construction without SwiftUI or Keychain."""
from pathlib import Path
import subprocess
import tempfile

features = Path(__file__).resolve().parents[2] / "rootshell/Features"
editor = (features / "Profiles/Views/ProfileEditorSheet.swift").read_text()
location = (features / "SSH/Config/SSHConfig+Location.swift").read_text()
start = editor.index("        let portForwardConfig = PortForwardConfig(")
end = editor.index("        finalConfig.herdrAutoEnable", start)

source = location + r"""
import Foundation

struct PortForwardConfig { let forwards: [Int] }
struct SSHConfig {
    enum Auth {
        case key(UUID), password
        var keyID: UUID? { if case .key(let id) = self { return id }; return nil }
    }
    struct JumpHostConfig {
        var host: String
        var port = 22, username = "ops"
        var authMethod: Auth = .password
    }
    var host: String, port: Int, username: String
    var password = "", cachedIP: String?, jumpHost: JumpHostConfig?
    var hssShorthand: String?, cloudInstanceLabel: String?
    var agentConfig = false, portForwardConfig = PortForwardConfig(forwards: [])
    var tmuxAutoEnable = false, tmuxAutoMode = false
    var launchCommand: String?, launchCommandMode = false
    var jumpChain: [JumpHostConfig] = [], authMethod: Auth = .password
    var fallbackKeyIDs: [UUID]?
}
struct Profile { let sshConfig: SSHConfig }
let primary = UUID(), resolved = UUID(), backups = [UUID(), UUID()]
let gateway = SSHConfig.JumpHostConfig(host: "gateway")
let relay = SSHConfig.JumpHostConfig(host: "relay")
let route = [gateway, relay]
let original = Profile(sshConfig: SSHConfig(host: "build.local", port: 22, username: "ops",
    cachedIP: "192.0.2.1", hssShorthand: "build", cloudInstanceLabel: "Builder",
    jumpChain: route, authMethod: .key(primary), fallbackKeyIDs: backups))

func save(_ existingProfile: Profile? = original, duplicateSource: Profile? = nil,
          targetHost: String = "build.local", portNum: Int = 22, targetUsername: String = "ops",
          jumpChain: [SSHConfig.JumpHostConfig] = route,
          loadedKeyID: UUID? = primary, sshAuthMethod: SSHConfig.Auth = .key(primary)) -> SSHConfig {
    let portForwards = [8080], agentConfig = true
    let enableTmux = true, effectiveTmuxAutoMode = false, launchCommand = "", launchCommandMode = false
""" + editor[start:end] + r"""
    return finalConfig
}

for saved in [save(jumpChain: [.init(host: "GATEWAY", authMethod: .key(primary)), relay]),
              save(), save(nil, duplicateSource: original),
              save(loadedKeyID: resolved, sshAuthMethod: .key(resolved))] {
    precondition(saved.fallbackKeyIDs == backups)
    precondition(saved.cachedIP == "192.0.2.1" && saved.hssShorthand == "build")
    precondition(saved.cloudInstanceLabel == "Builder" && saved.tmuxAutoEnable)
}
var direct = original.sshConfig
direct.jumpChain = []
for saved in [save(Profile(sshConfig: direct), jumpChain: [gateway]),
              save(jumpChain: []), save(jumpChain: [gateway]),
              save(jumpChain: [relay, gateway]),
              save(jumpChain: [.init(host: "other"), relay]),
              save(jumpChain: [gateway, .init(host: "other")]),
              save(jumpChain: [gateway, .init(host: "relay", port: 2222)]),
              save(nil, duplicateSource: original, jumpChain: [.init(host: "gateway", username: "other"), relay])] {
    precondition(saved.cachedIP == nil, "Cached IP survived a jump route change")
    precondition(saved.hssShorthand == nil, "HSS shorthand survived a jump route change")
    precondition(saved.cloudInstanceLabel == "Builder" && saved.fallbackKeyIDs == backups)
}
for saved in [save(nil), save(targetHost: "other.local")] {
    precondition(saved.cachedIP == nil && saved.cloudInstanceLabel == nil)
    precondition(saved.hssShorthand == nil && saved.fallbackKeyIDs == nil)
}
for saved in [save(portNum: 2222), save(targetUsername: "other")] {
    precondition(saved.hssShorthand == nil && saved.fallbackKeyIDs == nil)
    precondition(saved.cachedIP == "192.0.2.1" && saved.cloudInstanceLabel == "Builder")
}
precondition(save(sshAuthMethod: .password).fallbackKeyIDs == nil)
precondition(save(sshAuthMethod: .key(UUID())).fallbackKeyIDs == nil)
print("PASS: SSH profile metadata survives edits and copies, with stale values cleared")
"""
with tempfile.TemporaryDirectory() as tmp:
    test = Path(tmp) / "main.swift"
    test.write_text(source)
    subprocess.run(["swift", test], check=True)
