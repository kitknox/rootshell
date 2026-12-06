//
//  MuxSessionDetach.swift
//  rootshell
//
//  Unified "leave the multiplexer, keep the session" detach for every
//  supported multiplexer. tmux -CC uses the existing graceful control-mode
//  detach; raw / passthrough attachments type each multiplexer’s native
//  detach chord into the pane PTY (same idea as iTerm2’s detach: leave
//  cleanly and reattach later via session discovery).
//

import Foundation
import UIKit
import os

/// Classifies and performs a session detach for a terminal pane or tmux
/// control-mode gateway.
@MainActor
enum MuxSessionDetach {
    /// Posted on `.closeSplit` so MainView tears the pane down with
    /// `.muxDetach`. Close Tab also leaves zmx running (native zmx semantics).
    static let leaveMuxSessionUserInfoKey = "leaveMuxSession"

    /// How this attachment should leave the multiplexer.
    enum Kind: Equatable {
        /// Graceful `detach-client` through the tmux -CC viewer.
        case tmuxControlMode
        /// `HerdrController.detach` — ends control mode, session stays up.
        case herdrControlMode
        /// Native key chord typed into the pane (raw / passthrough).
        case keySequence(MultiplexerType)
    }

    struct Attachment: Equatable {
        let kind: Kind
        let sessionName: String?
        let displayName: String
        var tmuxSocket: TmuxSocketIdentity? = .defaultServer
        var tmuxSocketSelector: TmuxSocketIdentity?

        var resumeTarget: MuxSessionTarget? {
            switch kind {
            case .tmuxControlMode:
                return MuxSessionTarget(type: .tmux, sessionName: sessionName, controlMode: true, tmuxSocket: tmuxSocket,
                                        tmuxSocketSelector: tmuxSocketSelector)
            case .herdrControlMode:
                return MuxSessionTarget(type: .herdr, sessionName: sessionName ?? "default", controlMode: true)
            case .keySequence(let type):
                return MuxSessionTarget(type: type, sessionName: sessionName, tmuxSocket: tmuxSocket,
                                        tmuxSocketSelector: tmuxSocketSelector)
            }
        }
    }

    /// Result of attempting a detach.
    enum Outcome: Equatable {
        case detached(Attachment)
        case none
    }

    /// Native detach chords. Prefix-based tools need a short settle so the
    /// multiplexer sees the follow-up key as a command, not literal input.
    private static let prefixSettleDelay: TimeInterval = 0.08

    /// After the detach chord, wait for the remote client to exit before
    /// tearing down the local tab (mirrors MultiplexerExposeFeed’s zmx timing).
    private static func postDetachSettleDelay(for type: MultiplexerType) -> TimeInterval {
        switch type {
        case .zmx:
            // zmx’s detach (Ctrl-\) is asynchronous; closing too early HUP’s the
            // still-attached client instead of a clean leave.
            return 0.45
        case .tmux, .zellij, .herdr, .herdrCore, .rex:
            return 0.2
        }
    }

    /// Inspect a terminal for a detachable multiplexer attachment.
    static func attachment(on terminal: Ghostty.TerminalView) -> Attachment? {
        if terminal.tmuxController?.isActive == true || terminal.isTmuxGatewaySurfaceActive {
            let name = terminal.tmuxController?.currentSessionName
            return Attachment(
                kind: .tmuxControlMode,
                sessionName: name,
                displayName: displayName(for: .tmux, sessionName: name),
                tmuxSocket: terminal.tmuxController?.resumeSocket,
                tmuxSocketSelector: terminal.tmuxController?.configuredResumeSocket
            )
        }
        if let controller = HerdrController.controller(for: terminal), controller.isActive {
            let name = controller.sessionName
            return Attachment(
                kind: .herdrControlMode,
                sessionName: name,
                displayName: displayName(for: .herdr, sessionName: name)
            )
        }
        if let binding = terminal.passthroughMultiplexer {
            return Attachment(
                kind: .keySequence(binding.type),
                sessionName: binding.sessionName,
                displayName: displayName(for: binding.type, sessionName: binding.sessionName),
                tmuxSocket: binding.tmuxSocket,
                tmuxSocketSelector: binding.tmuxSocketSelector
            )
        }
        if let binding = terminal.rawMultiplexer {
            return Attachment(
                kind: .keySequence(binding.type),
                sessionName: binding.sessionName,
                displayName: displayName(for: binding.type, sessionName: binding.sessionName),
                tmuxSocket: binding.tmuxSocket,
                tmuxSocketSelector: binding.tmuxSocketSelector
            )
        }
        return nil
    }

    /// Resolve a detach target for a tab: prefer the tab’s own panes, then a
    /// tmux -CC controller reachable from a window tab (so Detach works even
    /// when the gateway tab is auto-hidden).
    static func attachment(
        for tab: TabModel,
        tmuxController: (TabModel) -> TmuxController?
    ) -> Attachment? {
        for view in tab.splitTree.terminalLeaves {
            if let attachment = attachment(on: view),
               attachment.kind != .tmuxControlMode,
               attachment.kind != .herdrControlMode {
                return attachment
            }
        }
        if let controller = HerdrController.controller(forAnyTab: tab), controller.isActive {
            let name = controller.sessionName
            return Attachment(
                kind: .herdrControlMode,
                sessionName: name,
                displayName: displayName(for: .herdr, sessionName: name)
            )
        }
        if let controller = tmuxController(tab), controller.isActive {
            let name = controller.currentSessionName
            return Attachment(
                kind: .tmuxControlMode,
                sessionName: name,
                displayName: displayName(for: .tmux, sessionName: name),
                tmuxSocket: controller.resumeSocket,
                tmuxSocketSelector: controller.configuredResumeSocket
            )
        }
        for view in tab.splitTree.terminalLeaves {
            if let attachment = attachment(on: view) {
                return attachment
            }
        }
        return nil
    }

    /// Detach the multiplexer on `terminal`. For tmux -CC this routes through
    /// the controller; otherwise the native detach chord is typed into the PTY.
    @discardableResult
    static func detach(on terminal: Ghostty.TerminalView) -> Outcome {
        guard let attachment = attachment(on: terminal) else { return .none }
        switch attachment.kind {
        case .tmuxControlMode:
            // Banner is posted inside requestGracefulDetach (via sendTmuxDetach).
            terminal.sendTmuxDetach()
            return .detached(attachment)
        case .herdrControlMode:
            // Banner is posted inside HerdrController.detach.
            HerdrController.controller(for: terminal)?.detach(closeGateway: false)
            return .detached(attachment)
        case .keySequence(let type):
            performKeySequenceDetach(on: terminal, type: type)
            announce(attachment, reconnectFrom: terminal)
            return .detached(attachment)
        }
    }

    /// Detach whatever multiplexer backs `tab` (window tabs resolve to their
    /// gateway controller for tmux -CC).
    @discardableResult
    static func detach(
        tab: TabModel,
        tmuxController: (TabModel) -> TmuxController?
    ) -> Outcome {
        // Prefer an in-pane raw/passthrough binding on this tab before falling
        // through to the tmux gateway — a split that hosts zmx beside a tmux
        // pane should detach the focused attachment, not the whole gateway.
        if let focused = tab.focusedTerminal,
           let attachment = attachment(on: focused),
           attachment.kind != .tmuxControlMode,
           attachment.kind != .herdrControlMode {
            return detach(on: focused)
        }

        if let controller = HerdrController.controller(forAnyTab: tab), controller.isActive {
            let name = controller.sessionName
            let attachment = Attachment(
                kind: .herdrControlMode,
                sessionName: name,
                displayName: displayName(for: .herdr, sessionName: name)
            )
            controller.detach(closeGateway: false)
            return .detached(attachment)
        }

        if let controller = tmuxController(tab), controller.isActive {
            let name = controller.currentSessionName
            let attachment = Attachment(
                kind: .tmuxControlMode,
                sessionName: name,
                displayName: displayName(for: .tmux, sessionName: name),
                tmuxSocket: controller.resumeSocket,
                tmuxSocketSelector: controller.configuredResumeSocket
            )
            // Banner is posted inside requestGracefulDetach.
            controller.requestGracefulDetach(source: "keybind")
            return .detached(attachment)
        }

        for view in tab.splitTree.terminalLeaves {
            if attachment(on: view) != nil {
                return detach(on: view)
            }
        }
        return .none
    }

    // MARK: - Key sequences

    /// Type the multiplexer’s native detach chord (when needed), drop local
    /// bindings, then close the pane/tab — same journey as iTerm2’s Shell →
    /// tmux → Detach (remote session keeps running; local UI goes away).
    static func performKeySequenceDetach(
        on terminal: Ghostty.TerminalView,
        type: MultiplexerType
    ) {
        let steps = keySteps(for: type, on: terminal)
        let settle = postDetachSettleDelay(for: type)
        Task { @MainActor [weak terminal] in
            guard let terminal else { return }

            // zmx: closing the client is the supported detach. Do not type
            // Ctrl-\ first — pairing that with an immediate SSH teardown races
            // the client exit and can destroy the session instead of leaving
            // it for `zmx attach <name>` on reconnect.
            if steps.isEmpty {
                clearLocalBinding(on: terminal)
                postCloseLeavingMuxSession(terminal)
                return
            }

            for (index, step) in steps.enumerated() {
                terminal.sendUserInput(step)
                if index < steps.count - 1 {
                    try? await Task.sleep(for: .seconds(Self.prefixSettleDelay))
                }
            }
            try? await Task.sleep(for: .seconds(settle))
            clearLocalBinding(on: terminal)
            // Close this attachment’s UI (split or whole tab). closeSplit routes
            // by the posted view, so a background-tab detach still targets the
            // right pane even if the user switched away during the settle.
            postCloseLeavingMuxSession(terminal)
        }
    }

    /// Close the local pane without destroying a zmx session.
    private static func postCloseLeavingMuxSession(_ terminal: Ghostty.TerminalView) {
        NotificationCenter.default.post(
            name: .closeSplit,
            object: terminal,
            userInfo: [leaveMuxSessionUserInfoKey: true]
        )
    }

    /// Bytes to type, in order. Prefers swipe-discovery bindings, then
    /// built-in defaults. Empty means “close the local client only” (zmx).
    static func keySteps(for type: MultiplexerType, on terminal: Ghostty.TerminalView? = nil) -> [Data] {
        if let discovered = discoveredSteps(for: type, on: terminal) {
            return dataSteps(from: discovered)
        }
        return defaultKeySteps(for: type)
    }

    /// Built-in detach chords used when swipe discovery has not learned
    /// the host's bindings.
    static func defaultKeySteps(for type: MultiplexerType) -> [Data] {
        switch type {
        case .tmux:
            // Default prefix Ctrl-b, then d.
            return [Data([0x02]), Data("d".utf8)]
        case .zellij:
            // Session mode Ctrl-o, then d.
            return [Data([0x0F]), Data("d".utf8)]
        case .herdr:
            // Prefix Ctrl-b, then q.
            return [Data([0x02]), Data("q".utf8)]
        case .zmx:
            // No chord: zmx treats closing the client window as detach
            // (https://zmx.sh/). Ctrl-\ remains available for manual use.
            return []
        case .herdrCore, .rex:
            return []
        }
    }

    private static func discoveredSteps(
        for type: MultiplexerType,
        on terminal: Ghostty.TerminalView?
    ) -> [SequenceStep]? {
        guard let bindings = terminal?.discoveredMultiplexerSwipeBindings else { return nil }
        switch type {
        case .tmux:
            return bindings.tmuxDetachClient
        case .zellij:
            return bindings.zellijDetach
        case .herdr, .zmx, .herdrCore, .rex:
            return nil
        }
    }

    private static func dataSteps(from steps: [SequenceStep]) -> [Data] {
        steps.map { $0.terminalData() }.filter { !$0.isEmpty }
    }

    private static func clearLocalBinding(on terminal: Ghostty.TerminalView) {
        var changed = false
        if terminal.rawMultiplexer != nil {
            terminal.rawMultiplexer = nil
            changed = true
        }
        if terminal.passthroughMultiplexer != nil {
            terminal.passthroughMultiplexer = nil
            changed = true
        }
        if changed {
            AgentAttentionCenter.shared.topologyDidChange()
        }
    }

    private static func displayName(for type: MultiplexerType, sessionName: String?) -> String {
        if let sessionName, !sessionName.isEmpty {
            return "\(type.rawValue) “\(sessionName)”"
        }
        return type.rawValue
    }

    /// Posted by `TmuxController.requestGracefulDetach` so every tmux -CC leave
    /// path (context-menu confirm, dashboard, ESC, keybind, tab-close) shows the
    /// same reconnect banner zmx already got via `detach(on:)`.
    static func notifyControlModeDetached(
        type: MultiplexerType = .tmux,
        sessionName: String?,
        windowId: String,
        terminal: Ghostty.TerminalView?,
        tmuxSocket: TmuxSocketIdentity? = nil,
        tmuxSocketSelector: TmuxSocketIdentity? = nil
    ) {
        let kind: Kind = type == .herdr ? .herdrControlMode : .tmuxControlMode
        let attachment = Attachment(
            kind: kind,
            sessionName: sessionName,
            displayName: displayName(for: type, sessionName: sessionName),
            tmuxSocket: tmuxSocket,
            tmuxSocketSelector: tmuxSocketSelector
        )
        announce(attachment, reconnectFrom: terminal, windowId: windowId)
    }

    private static func announce(
        _ attachment: Attachment,
        reconnectFrom terminal: Ghostty.TerminalView? = nil,
        windowId: String? = nil
    ) {
        let message = String(
            localized: "Detached from \(attachment.displayName). Session keeps running.",
            comment: "Accessibility announcement after detaching a multiplexer"
        )
        UIAccessibility.post(notification: .announcement, argument: message)
        postReconnectOffer(attachment: attachment, terminal: terminal, windowId: windowId)
    }

    private static func postReconnectOffer(
        attachment: Attachment,
        terminal: Ghostty.TerminalView?,
        windowId: String? = nil
    ) {
        var userInfo: [AnyHashable: Any] = ["displayName": attachment.displayName]
        if let windowId = windowId ?? terminal?.windowId {
            userInfo["windowId"] = windowId
        }
        if let terminal,
           let target = attachment.resumeTarget,
           let ssh = terminal.connectionConfig.sshConfigForHistory
            ?? terminal.connectionConfig.underlyingSSHConfig {
            let proto: ConnectionProtocol
            switch terminal.connectionConfig {
            case .mosh, .shellLaunchedMosh:
                proto = .mosh
            case .trzsz, .shellLaunchedTrzsz:
                proto = .trzsz
            default:
                proto = .ssh
            }
            var offer = MuxSessionResume.ReconnectOffer(
                displayName: attachment.displayName,
                sshConfig: ssh,
                connectionProtocol: proto,
                profileID: terminal.sourceProfileID,
                target: target
            )
            if attachment.kind == .herdrControlMode, terminal.herdrController != nil {
                offer.herdrGateway = .init(terminalUUID: terminal.uuid, sessionName: attachment.sessionName)
            }
            userInfo["offer"] = offer
        }
        // object: nil — do not require the pane to still be in the tab tree.
        // tmux -CC prune tears windows down as soon as control mode ends.
        NotificationCenter.default.post(name: .muxSessionDidDetach, object: nil, userInfo: userInfo)
    }
}
