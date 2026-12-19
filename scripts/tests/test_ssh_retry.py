#!/usr/bin/env python3
"""Exercise SSH startup errors, prefills and pane lookup without a network or Keychain."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell"
ssh = app / "Features/SSH"
view = (ssh / "Views/SSHConnectionView.swift").read_text()
tabs = (app / "UI/Shell/MainView+TabManagement.swift").read_text()
session = (ssh / "Session/SSHSession.swift").read_text()
failure = (ssh / "Session/SSHConnectionFailure.swift").read_text()

# Keep the app's error classifier. Model only the NIO payloads it consumes.
source = """
import Foundation
import Network
enum ChannelError: Error { case connectTimeout }
struct IOError: Error { let errnoCode: Int32 }
struct HostKeyRejectedError: Error {}
struct NIOConnectionError: Error {
    struct Attempt { let error: Error }
    var connectionErrors: [Attempt] = []
    var dnsAError: Error?
    var dnsAAAAError: Error?
}
enum SSHConnectionError: Error {
    case connectionFailed(host: String, port: Int, detail: String, reason: SSHConnectionFailure)
}
"""
source += session[session.index("enum SSHError:"):session.index("// MARK: - Authentication Delegates")]
source += (ssh / "Session/SSHJumpError.swift").read_text()
source += failure[failure.index("enum SSHConnectionFailure:"):]
source += """
let refused = NWError.posix(.ECONNREFUSED)
let dns = NIOConnectionError(dnsAError: POSIXError(.ENOENT))
precondition(SSHConnectionFailure(dns) == .dns)
precondition(SSHConnectionFailure(NWError.posix(.ECONNRESET)) == .reset)
precondition(SSHConnectionFailure(NIOConnectionError(
    connectionErrors: [.init(error: refused)], dnsAAAAError: dns)) == .refused)
precondition(SSHConnectionFailure(SSHJumpError.jumpConnectionFailed(
    host: "gateway", underlying: refused)) == .refused)
precondition(SSHConnectionFailure(SSHJumpError.targetConnectionFailed(
    host: "server", underlying: SSHError.authenticationFailed)) == .authentication)
precondition(SSHConnectionFailure(SSHJumpError.authenticationFailed(
    host: "gateway", isJumpHost: true)) == .jumpAuthentication(host: "gateway"))
precondition(SSHConnectionFailure(SSHError.authenticationTimeout) == .timeout)
precondition(SSHConnectionFailure(ChannelError.connectTimeout) == .timeout)
precondition(SSHConnectionFailure(SSHJumpError.hostKeyRejected(host: "gateway", isJumpHost: true)) == .hostKey)
precondition(SSHConnectionFailure(SSHError.invalidConfiguration("authentication failed")) == .other)
print("PASS: DNS, refusal, timeouts, authentication, host keys and nested errors")

struct SSHConfig {
    enum Auth { case password, savedPassword, key(UUID), keyboardInteractive, none, unknown }
    var host = "app.example", port = 2222, username = "deploy"
    var authMethod: Auth
    var keyResolutionHints: [String: String]?
    var jumpChain = ["gateway", "bastion"]
}
struct JumpHostDraft {
    let config: String
    let hints: [String: String]?
}
struct Keys {
    let primaryDefaultKeyID: UUID? = nil
    func findKey(id: UUID) -> UUID? { nil }
    func resolveKey(id: UUID, hint: String?) -> (id: UUID, name: String)? { nil }
}
final class Form {
    let sshKeyManager = Keys()
    var initialConfig: SSHConfig?, retryFailure: SSHConnectionFailure?, initialBrowseSelection: String?
    var hasInitialized = false, isQuickConnectFocused = false
    enum Method { case password, key, none, keyboardInteractive }
    var authMethod = Method.none, selectedKeyID: UUID?, errorMessage: String?
    var hostname = "", port = "", username = "", password = ""
    var jumpHops: [JumpHostDraft] = []
    func applyBrowseSelection(_ selection: String) { fatalError() }
"""
# Use the actual first appearance and hop restoration, omitting unrelated forwarding controls.
source += view[view.index("    private func handleConnectionViewAppear()"):view.index("    private func handleConnectionViewTask()")]
start = view.index("    private func restoreSSHOptions(")
source += view[start:view.index("        // Set agent forwarding", start)]
source += r"""
    }
    func appear() { handleConnectionViewAppear() }
}
let key = UUID()
let config = SSHConfig(authMethod: .key(key), keyResolutionHints: ["hop": "hint"])
let form = Form()
form.initialConfig = config
form.appear()
precondition(form.errorMessage == nil)
precondition(form.hostname == "app.example" && form.port == "2222" && form.username == "deploy")
let retry = Form()
retry.initialConfig = config
retry.retryFailure = .refused
retry.appear()
precondition(retry.errorMessage?.contains(SSHConnectionFailure.refused.title) == true)
precondition(retry.selectedKeyID == key && retry.jumpHops.map(\.config) == config.jumpChain)
precondition(retry.jumpHops.allSatisfy { $0.hints == config.keyResolutionHints })
retry.port = "22"
retry.appear()
precondition(retry.port == "22")
print("PASS: neutral prefill, retry guidance, selected key, ordered jump hosts and edits")

enum Ghostty {
    final class TerminalView {
        let uuid = UUID(), sourceProfileID: UUID? = UUID()
    }
}
struct Tree { var terminalLeaves: [Ghostty.TerminalView] }
struct TerminalTab { var splitTree: Tree }
"""
source += tabs[tabs.index("struct SSHRetryRequest {"):tabs.index("/// Snapshot taken before showing the chooser")]
source += """
let pane = Ghostty.TerminalView(), neighbor = Ghostty.TerminalView()
let request = SSHRetryRequest(terminal: pane, config: config, failure: .refused)
let empty = TerminalTab(splitTree: Tree(terminalLeaves: []))
let split = TerminalTab(splitTree: Tree(terminalLeaves: [neighbor, pane]))
let target = request.target(in: [empty, split])
precondition(target?.0 == 1 && target?.1 === pane)
precondition(request.target(in: [TerminalTab(splitTree: Tree(terminalLeaves: [neighbor]))]) == nil)
var edited = config
edited.authMethod = .password
precondition(request.sourceProfileID(for: edited) == pane.sourceProfileID)
edited.port = 22
precondition(request.sourceProfileID(for: edited) == nil)
print("PASS: reordered tabs, exact split, closed pane and source profile identity")
"""

with tempfile.TemporaryDirectory() as directory:
    main = Path(directory) / "main.swift"
    main.write_text(source)
    subprocess.run(["swift", "-swift-version", "6", str(main)], check=True)
