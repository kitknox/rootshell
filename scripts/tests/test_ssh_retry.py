#!/usr/bin/env python3
"""Exercise SSH startup errors, prefills and pane lookup without a network or Keychain."""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[2] / "rootshell"
ssh = app / "Features/SSH"
view = (ssh / "Views/SSHConnectionView.swift").read_text()
settings = (ssh / "Config/SSHConfig.swift").read_text()
tabs = (app / "UI/Shell/MainView+TabManagement.swift").read_text()
session = (ssh / "Session/SSHSession.swift").read_text()
failure = (ssh / "Session/SSHConnectionFailure.swift").read_text()
terminal = app / "Core/Terminal"
tree = (terminal / "SplitTree.swift").read_text()
restore = (terminal / "Reconnect/TerminalRestorationReconnector.swift").read_text()
controller = (terminal / "TerminalSessionController.swift").read_text()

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
source += (ssh / "Config/SSHConfig+Location.swift").read_text()
source += settings[settings.index("enum TmuxLaunchSelection:"):settings.index("struct SSHConfig:")]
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

struct SSHConfig: Equatable {
    enum Auth: Equatable {
        case password(String), savedPassword, key(UUID), keyboardInteractive, none, unknown
        var isSavedPassword: Bool { self == .savedPassword }
    }
    struct JumpHostConfig: Equatable {
        var host: String
        var port = 22, username = "ops"
        var authMethod: Auth = .savedPassword
    }
    var host = "app.example", port = 2222, username = "deploy"
    var cachedIP: String?
    var authMethod: Auth
    var keyResolutionHints: [String: String]?
    var jumpChain = [JumpHostConfig(host: "gateway"), JumpHostConfig(host: "bastion")]
    var initialDirectory: String?, launchCommand: String?, muxResumeTarget: String?, multiplexerSessionName: String?
    var rexAutoEnable = false, herdrCoreAutoEnable = false, zmxAutoEnable = false
    var tmuxAutoEnable = false, herdrAutoEnable = false
    var tmuxAutoMode = "regular", herdrAutoMode = "regular"
}
struct JumpHostDraft {
    let config: SSHConfig.JumpHostConfig
    let hints: [String: String]?
}
struct Keys {
    let primaryDefaultKeyID: UUID? = nil
    func findKey(id: UUID) -> UUID? { nil }
    func resolveKey(id: UUID, hint: String?) -> (id: UUID, name: String)? { nil }
}
enum TmuxAutoMode { case regular, control }
enum HerdrAutoMode { case regular, control }
enum RexServerKind { case rex, rootplex }
final class Form {
    let sshKeyManager = Keys()
    var initialConfig: SSHConfig?, retryFailure: SSHConnectionFailure?, initialBrowseSelection: String?
    var hasInitialized = false, isQuickConnectFocused = false
    enum Method { case password, key, none, keyboardInteractive }
    var authMethod = Method.none, selectedKeyID: UUID?, errorMessage: String?
    var hostname = "", port = "", username = "", password = ""
    var jumpHops: [JumpHostDraft] = []
    var onRetryAutoStartEdit: (() -> Void)?
    var multiplexerSessionName = ""
    var enableTmux = false, enableHerdr = false, enableZmx = false, enableHerdrCore = false, enableRex = false
    var tmuxAutoMode = TmuxAutoMode.regular, herdrAutoMode = HerdrAutoMode.regular
    var rexServerKind = RexServerKind.rex
    func applyBrowseSelection(_ selection: String) { fatalError() }
"""
# Exercise the picker's actual setter without constructing a SwiftUI binding.
setter = "            set: { sel in"
start = view.index(setter, view.index("    private var tmuxLaunchSelection:")) + len(setter)
source += "    func pick(_ sel: TmuxLaunchSelection) {"
source += view[start:view.index("\n            }\n        )", start)] + "\n    }\n"
# Use the actual first appearance and hop restoration, omitting unrelated forwarding controls.
source += view[view.index("    private func handleConnectionViewAppear()"):view.index("    private func handleConnectionViewTask()")]
start = view.index("    private func restoreSSHOptions(")
source += view[start:view.index("        // Set agent forwarding", start)]
source += r"""
    }
    func appear() { handleConnectionViewAppear() }
}
let key = UUID()
// The retry form carries auto-start and the detached name, but no resume target.
let config = SSHConfig(authMethod: .key(key), keyResolutionHints: ["hop": "hint"],
                       multiplexerSessionName: "session", tmuxAutoEnable: true)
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

import CoreGraphics
class UIView {}
typealias BrandMark = String
enum LocalFloatingPanes {
    static func isLocalLayer(_ id: String) -> Bool { id.hasPrefix("local-") }
}
struct Log {
    static let shared = Log()
    func log(_ message: String) {}
    func error(_ message: String) {}
}
typealias ResumeDebugLogger = Log
enum Ghostty {
    static let logger = Log()
    final class TerminalView: UIView, Identifiable {
        let uuid = UUID(), sourceProfileID: UUID? = UUID()
        enum Connection { case ssh, local }
        enum RestorationState { case none, connectingFromRestore, failed(String) }
        var connectionConfig = Connection.ssh
        var restorationState = RestorationState.none
        var scheduled: Result<Void, Error> = .success(())
        func startRestoredSession(completion: (Result<Void, Error>) -> Void) { completion(scheduled) }
    }
}
"""
# Use the production tree, including its traversal of off-screen layers.
source += tree.replace("import UIKit", "")
source += """
typealias Tree = SplitTree<Ghostty.TerminalView>
extension SplitTree where ViewType == Ghostty.TerminalView {
    var terminalLeaves: [Ghostty.TerminalView] { Array(self) }
}
struct TerminalTab { var splitTree: Tree }
enum Restore {
"""
source += restore[restore.index("    static func performReconnection("):restore.index("    /// Handle password entry")]
source += """
}
"""
source += tabs[tabs.index("struct SSHRetryRequest {"):tabs.index("/// Snapshot taken before showing the chooser")]
source += """
let pane = Ghostty.TerminalView(), neighbor = Ghostty.TerminalView()
var saved = config
saved.cachedIP = "192.0.2.1"
saved.initialDirectory = "/work"
saved.muxResumeTarget = "session"
let request = SSHRetryRequest(terminal: pane, config: saved, failure: .refused)
let empty = TerminalTab(splitTree: Tree())
let split = TerminalTab(splitTree: try Tree(view: neighbor).insert(view: pane, at: neighbor, direction: .right))
let target = request.target(in: [empty, split])
precondition(target?.0 == 1 && target?.1 === pane)
precondition(request.target(in: [TerminalTab(splitTree: Tree(view: neighbor))]) == nil)
var edited = config
edited.authMethod = .password("test")
precondition(request.replacement(for: edited).sourceProfileID == pane.sourceProfileID)
let corrected = request.restorationConfig(for: edited)
precondition(corrected?.initialDirectory == "/work" && corrected?.muxResumeTarget == "session")
edited.launchCommand = "pwd"
precondition(request.restorationConfig(for: edited)?.muxResumeTarget == nil)
edited.port = 22
precondition(request.replacement(for: edited).sourceProfileID == nil)
precondition(request.restorationConfig(for: edited) == nil)
print("PASS: reordered tabs, exact split, closed pane and source profile identity")

func checkRouteChange(_ change: String, _ edit: (inout SSHConfig) -> Void) {
    var retry = config
    edit(&retry)
    let replacement = request.replacement(for: retry)
    let keptProfile = replacement.sourceProfileID != nil
    let keptRestore = request.restorationConfig(for: retry) != nil
    guard !keptProfile && !keptRestore else {
        print("FAIL: \\(change) kept profile=\\(keptProfile), restoration=\\(keptRestore)")
        exit(1)
    }
    var expected = retry
    expected.tmuxAutoEnable = false
    expected.multiplexerSessionName = nil
    precondition(replacement.config == expected, change)

    // Saving moves the profile, but doesn't authorize restoring a different route.
    var updating = request
    updating.didSaveProfile = true
    let savedRetry = updating.replacement(for: retry)
    precondition(savedRetry.sourceProfileID == request.sourceProfileID && savedRetry.config == expected, change)
    precondition(updating.restorationConfig(for: retry) == nil, change)
}
checkRouteChange("direct retry") { $0.jumpChain = [] }
checkRouteChange("remove last hop") { $0.jumpChain.removeLast() }
checkRouteChange("add hop") { $0.jumpChain.append(.init(host: "proxy")) }
checkRouteChange("reorder hops") { $0.jumpChain.reverse() }
checkRouteChange("change first host") { $0.jumpChain[0].host = "proxy" }
checkRouteChange("change second port") { $0.jumpChain[1].port = 2222 }
checkRouteChange("change second user") { $0.jumpChain[1].username = "Ops" }
checkRouteChange("change destination user") { $0.username = "other" }
checkRouteChange("switch to cached IP") { $0.host = "192.0.2.1" }
checkRouteChange("destination edit drops the carried name") {
    $0.host = "other.example"
    $0.multiplexerSessionName = nil
}
print("PASS: changed routes start fresh and keep the profile ID only on explicit save")

// A previously resumed connection can also carry the restore-only fields.
for mux in ["tmux", "herdr", "zmx"] {
    var detached = saved
    detached.tmuxAutoEnable = mux == "tmux"
    detached.herdrAutoEnable = mux == "herdr"
    detached.zmxAutoEnable = mux == "zmx"
    let resume = SSHRetryRequest(terminal: pane, config: detached, failure: .authentication)
    detached.jumpChain = []
    let fresh = resume.replacement(for: detached).config
    precondition(fresh.initialDirectory == nil && fresh.muxResumeTarget == nil)
    precondition(fresh.multiplexerSessionName == nil)
    precondition(!fresh.tmuxAutoEnable && !fresh.herdrAutoEnable && !fresh.zmxAutoEnable, mux)
}
print("PASS: changed routes cannot auto-attach the detached tmux, herdr or zmx session")

var direct = config
direct.jumpChain = []
direct.launchCommand = "pwd"
let command = request.replacement(for: direct).config
precondition(command.launchCommand == "pwd" && !command.tmuxAutoEnable)
direct.tmuxAutoEnable = false
direct.herdrAutoEnable = true
let switched = request.replacement(for: direct).config
precondition(switched.herdrAutoEnable && switched.multiplexerSessionName == nil)
direct.multiplexerSessionName = "other"
precondition(request.replacement(for: direct).config == direct)
let ordinary = SSHRetryRequest(terminal: pane, config: config, failure: .refused)
var profileEdit = config
profileEdit.jumpChain = []
precondition(ordinary.replacement(for: profileEdit).config == profileEdit)
print("PASS: changed routes preserve explicit startup edits and ordinary profile settings")

var credentials = config
credentials.jumpChain[0].authMethod = .key(key)
credentials.jumpChain[1].authMethod = .password("test")
let sameRoute = request.replacement(for: credentials)
var expectedRetry = credentials
expectedRetry.muxResumeTarget = saved.muxResumeTarget
precondition(sameRoute.sourceProfileID == pane.sourceProfileID && sameRoute.config == expectedRetry)
let restored = request.restorationConfig(for: credentials)
precondition(restored?.jumpChain == credentials.jumpChain)
precondition(restored?.initialDirectory == "/work" && restored?.muxResumeTarget == "session")
print("PASS: jump credential edits retain the profile, directory and detached session")

// The replacement fails again. The next form still omits the target, and this
// time the user removes the jump hosts without touching the picker.
let second = SSHRetryRequest(terminal: Ghostty.TerminalView(), config: sameRoute.config, failure: .refused)
var secondEdit = credentials
secondEdit.jumpChain = []
let secondRetry = second.replacement(for: secondEdit)
precondition(secondRetry.sourceProfileID == nil && secondRetry.config.muxResumeTarget == nil)
precondition(!secondRetry.config.tmuxAutoEnable && secondRetry.config.multiplexerSessionName == nil)
print("PASS: a failed credential retry keeps enough context to drop the session on the next route change")

// Off -> tmux leaves the picker at its initial value but drops the carried name.
var reselected = second
let picker = Form()
picker.initialConfig = second.config
picker.retryFailure = second.failure
picker.enableTmux = true
picker.multiplexerSessionName = "session"
picker.onRetryAutoStartEdit = { reselected.didEditAutoStart = true }
picker.pick(.off)
picker.pick(.regular)
precondition(reselected.didEditAutoStart && picker.enableTmux && picker.multiplexerSessionName.isEmpty)
secondEdit.tmuxAutoEnable = picker.enableTmux
secondEdit.multiplexerSessionName = nil
let explicit = reselected.replacement(for: secondEdit)
precondition(explicit.config.tmuxAutoEnable && explicit.config.multiplexerSessionName == nil)
precondition(explicit.sourceProfileID == nil && explicit.config.muxResumeTarget == nil)
precondition(reselected.restorationConfig(for: credentials)?.muxResumeTarget == nil)
print("PASS: explicitly reselecting tmux keeps auto-start without restoring the detached session")

let replacement = Ghostty.TerminalView(), root = Ghostty.TerminalView()
let old = Tree.Node.leaf(view: pane), new = Tree.Node.leaf(view: replacement)
let expected = try split.splitTree.replace(node: old, with: new)
precondition(expected.count == 2 && expected[0] === neighbor && expected[1] === replacement)
let frame = CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.7)
let layer = Tree.Floating(id: "local-test", frame: frame, node: split.splitTree.root!)
var updated = layer
updated.node = expected.root!
var floating = Tree(view: root)
floating.floating = [layer]
let found = request.target(in: [TerminalTab(splitTree: floating)])
precondition(found?.1 === pane)
let replaced = try floating.replace(node: old, with: new)
precondition(replaced.root == floating.root && replaced.floating == [updated])
var hidden = Tree()
hidden.minimized = [.init(id: layer.id, title: "SSH", layer: layer)]
let minimized = try hidden.replace(node: old, with: new)
precondition(minimized.minimized.first?.layer == updated && minimized.floating.isEmpty)
do {
    _ = try replaced.replace(node: old, with: new)
    preconditionFailure("A stale request replaced a different pane")
} catch Tree.SplitError.viewNotFound {}
print("PASS: tiled, floating and minimized split replacement with stable geometry")

Restore.performReconnection(pane)
guard case .connectingFromRestore = pane.restorationState else {
    preconditionFailure("Scheduling SSH startup cleared restoration before the handshake")
}
pane.scheduled = .failure(refused)
Restore.performReconnection(pane)
guard case .failed = pane.restorationState else { preconditionFailure("Lost startup error") }
print("PASS: scheduled SSH restoration stays pending and immediate failure remains retryable")

// No editor can open while another form owns the sidebar.
final class BusyWindow {
    enum State: Equatable {
        case none, pendingReconnection, connectingFromRestore, needsPassword(SSHConfig)
    }
    var terminalRestorationState = State.none
    var failure: SSHConnectionFailure?
    func terminalShowSSHFailure(_ value: SSHConnectionFailure) { failure = value }
    func terminalRequestAuthentication(_ config: SSHConfig) {}
}
struct Controller {
    let host: BusyWindow?
    func fail(_ config: SSHConfig) { handleSavedPasswordResolutionFailure(for: config) }
"""
source += controller[controller.index("    private func handleSavedPasswordResolutionFailure("):controller.index("    private func startLocalShellSession(")]
source += """
}
let busy = BusyWindow()
let unresolved = SSHConfig(authMethod: .savedPassword)
Controller(host: busy).fail(unresolved)
precondition(busy.failure == .authentication)
let restoring = BusyWindow()
restoring.terminalRestorationState = .connectingFromRestore
Controller(host: restoring).fail(unresolved)
guard case .needsPassword(let pending) = restoring.terminalRestorationState else {
    preconditionFailure("Lost restored password prompt")
}
precondition(restoring.failure == nil && pending.authMethod == .password(""))
precondition(pending.jumpChain.allSatisfy { $0.authMethod == .password("") })
print("PASS: saved password failure stays recoverable with the editor busy")
"""

with tempfile.TemporaryDirectory() as directory:
    main = Path(directory) / "main.swift"
    main.write_text(source)
    subprocess.run(["swift", "-module-cache-path", directory, "-swift-version", "6", str(main)], check=True)
