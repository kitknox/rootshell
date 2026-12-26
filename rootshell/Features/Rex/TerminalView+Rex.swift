//
//  TerminalView+Rex.swift
//  rootshell
//
//  A terminal view showing a Rex block: its keys go to the server as key
//  events instead of being written by the surface, and what the user does
//  to the pane is asked of the server.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import GhosttyKit
import SwiftUI
import UIKit

extension Ghostty.TerminalView {

    /// A Rex pane's surface still runs every key through its bindings, its
    /// viewport and typing prediction, but writes none of them.
    func syncRexKeyOutput() {
        guard let surface else { return }
        ghostty_surface_set_key_output(surface, !isRexPane)
    }

    /// Opens the Rex server on this pane's host over the pane's own
    /// connection, and shows its sessions as tabs. Idempotent.
    func startRex(
        sessionLabel: String?,
        sessionID: String? = nil,
        joinMode: RexSessionJoinMode? = nil,
        kind: RexServerKind = .rex,
        socketPath: String? = nil,
        instanceID: String? = nil,
        hostLabel: String? = nil,
        restoring saved: SerializableRexConnection? = nil
    ) {
        guard allowsHerdrControlDiscoveryAttach,
              let tabsModel = TmuxWindowRegistry.tabsModel(for: windowId) else { return }
        RexController.start(
            on: self, tabsModel: tabsModel, sessionLabel: sessionLabel, sessionID: sessionID,
            joinMode: joinMode, kind: kind, socketPath: socketPath, instanceID: instanceID, hostLabel: hostLabel, restoring: saved)
    }

    /// Auto-start hook for connections whose profile opens Rex.
    func startRexIfConfigured() {
        guard RexController.controller(forGateway: uuid) == nil, !rexAutoAttachSuppressed else { return }
        let sshConfig = connectionConfig.sshConfigForHistory
        // What a relaunch found showing on this pane comes back, whether
        // the profile opens Rex by itself or the user picked it.
        if let saved = RexController.takePendingRestore(forGateway: uuid) {
            guard let endpoint = try? JSONDecoder().decode(RexEndpoint.self, from: saved.endpointJSON) else { return }
            var path: String?
            switch endpoint {
            case .gateway(_, let key, _, let pinned):
                guard let sshConfig, key == "\(sshConfig.username)@\(sshConfig.host):\(sshConfig.port)" else { return }
                path = pinned
            case .localSocket(let pinned, _):
                guard sshConfig == nil else { return }
                path = pinned
            default: return
            }
            startRex(sessionLabel: sshConfig?.rexSessionLabelForConnection, kind: endpoint.serverKind,
                     socketPath: path, restoring: saved)
            return
        }
        guard let sshConfig, sshConfig.rexAutoEnable else { return }
        if let remoteCommand = sshConfig.remoteCommand, !remoteCommand.isEmpty { return }
        startRex(sessionLabel: sshConfig.rexSessionLabelForConnection,
                 joinMode: sshConfig.rexSessionJoinMode ?? .server, kind: sshConfig.rexServerKind ?? .rex)
    }

    /// This pane's connection carries a Rex server and its card is showing.
    var showsRexGatewayCard: Bool {
        RexController.controller(forGateway: uuid)?.showsGatewayCard == true
    }

    var rexGatewayDialogOwnsKeyboard: Bool {
        guard rexGatewayHost != nil else { return false }
        return RexController.controller(forGateway: uuid)?.isPresentingGatewayDialog == true
            || window?.rootViewController?.presentedViewController != nil
    }

    /// The server's status and sessions, hosted over the shell while its
    /// connection carries a Rex server. The shell keeps first responder.
    func updateRexGatewayOverlay() {
        guard let controller = RexController.controller(forGateway: uuid), controller.showsGatewayCard else {
            rexGatewayHost?.willMove(toParent: nil)
            rexGatewayHost?.view.removeFromSuperview()
            rexGatewayHost?.removeFromParent()
            rexGatewayHost = nil
            if herdrController?.showsGatewayStatus != true, herdrCoreController?.showsGatewayCard != true {
                rendererLayer?.isHidden = false
            }
            return
        }
        guard rexGatewayHost == nil else { return }
        #if targetEnvironment(macCatalyst)
        clearCursorRegistration()
        #endif
        rendererLayer?.isHidden = true
        UIView.performWithoutAnimation {
            let host = UIHostingController(rootView: RexHostView(
                controller: controller, disconnect: { [weak controller] in controller?.disconnect() }))
            // The pane already reserves the docked keyboard and its toolbar.
            host.safeAreaRegions = .container
            host.view.backgroundColor = .clear
            var responder: UIResponder? = next
            while responder != nil, !(responder is UIViewController) { responder = responder?.next }
            let parent = responder as? UIViewController
            parent?.addChild(host)
            rexGatewayHost = host
            layoutRexGatewayOverlay()
            addSubview(host.view)
            host.didMove(toParent: parent)
        }
    }

    /// The terminal draws scrollback under the keyboard. The gateway needs
    /// the visible pane height so its scroll view can reach the last option.
    func layoutRexGatewayOverlay() {
        guard let view = rexGatewayHost?.viewIfLoaded else { return }
        let frame = bounds.divided(atDistance: bottomUnderlap, from: .maxYEdge).remainder
        if view.frame != frame { view.frame = frame }
    }

    /// The block's directory on the server: where the server last found its
    /// foreground program, else what its shell reported. Many shells report
    /// nothing, and one that connected elsewhere reports that machine.
    var rexWorkingDirectory: String? {
        guard let binding = rexPaneBinding else { return nil }
        if let known = RexController.controller(forGateway: binding.gatewayUUID)?.blockDirectories[binding.blockID] {
            return known
        }
        guard let pwd, !pwd.isEmpty else { return nil }
        if let url = URL(string: pwd), url.isFileURL { return url.path }
        return pwd.hasPrefix("/") ? pwd : nil
    }

    /// The key just given to the surface, as the server takes it.
    func sendRexKey(
        hidUsage: Int,
        action: Ghostty.Input.Action,
        mods: Ghostty.Input.Mods,
        consumedMods: Ghostty.Input.Mods,
        text: String?,
        unshiftedCodepoint: UInt32
    ) {
        guard let pane = session as? RexPaneSession, let controller = RexController.controller(for: self) else { return }
        controller.sendKey(Self.rexKey(
            hidUsage: hidUsage, action: action, mods: mods, consumedMods: consumedMods,
            text: text, unshiftedCodepoint: unshiftedCodepoint), from: pane)
    }

    private static func rexKey(
        hidUsage: Int,
        action: Ghostty.Input.Action,
        mods: Ghostty.Input.Mods,
        consumedMods: Ghostty.Input.Mods,
        text: String?,
        unshiftedCodepoint: UInt32
    ) -> RexKey {
        var key = RexKey(key: RexKeyNames.name(hidUsage: hidUsage))
        key.mods = rexMods(mods).wire
        key.consumedMods = rexMods(consumedMods).wire
        // Control characters are the key's own encoding, not typed text.
        if let text, let first = text.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F {
            key.text = text
        }
        key.unshiftedCodepoint = unshiftedCodepoint
        switch action {
        case .press: key.action = "press"
        case .release: key.action = "release"
        case .repeat: key.action = "repeat"
        }
        return key
    }

    // MARK: - The server's key bindings

    /// True when the server's configuration binds the key about to be
    /// given to the surface. It then reaches neither surface nor server.
    func takeRexBoundKey(
        hidUsage: Int,
        action: Ghostty.Input.Action,
        mods: Ghostty.Input.Mods,
        consumedMods: Ghostty.Input.Mods,
        text: String?,
        unshiftedCodepoint: UInt32
    ) -> Bool {
        guard let pane = session as? RexPaneSession, let controller = RexController.controller(for: self) else { return false }
        return controller.takeBoundKey(Self.rexKey(
            hidUsage: hidUsage, action: action, mods: mods, consumedMods: consumedMods,
            text: text, unshiftedCodepoint: unshiftedCodepoint), from: pane)
    }

    /// The same for bytes typed outside the key encoder, when they are one key.
    func takeRexBoundInput(_ data: Data) -> Bool {
        guard data.count <= 8, let pane = session as? RexPaneSession,
              let controller = RexController.controller(for: self) else { return false }
        let items = RexTypedInput.items(for: data)
        guard items.count == 1, case .key(let key) = items[0] else { return false }
        return controller.takeBoundKey(key, from: pane)
    }

    /// The same for a hardware press, before this app's own shortcuts see
    /// it. A shortcut the user set here keeps its key.
    func takeRexBoundPress(_ key: UIKey, modifiers: UIKeyModifierFlags, trigger: KeyTrigger?) -> Bool {
        guard let pane = session as? RexPaneSession, let controller = RexController.controller(for: self),
              !KeySequenceTracker.shared.isAwaitingSecondKey else { return false }
        // Also one that only starts a sequence the user set.
        if !controller.keymap.isWaiting, let trigger,
           KeybindManager.shared.bindingsStartingWith(trigger: trigger).contains(where: { $0.source != .default }) {
            return false
        }
        let typed = key.characters
        let isText = modifiers.intersection([.control, .command]).isEmpty && !KeyCode.isUIKeyInputSentinel(typed)
        return controller.takeBoundKey(Self.rexKey(
            hidUsage: key.keyCode.rawValue, action: .press, mods: ghosttyInputMods(from: modifiers),
            consumedMods: isText && modifiers.contains(.shift) ? .shift : .none,
            text: isText ? typed : nil, unshiftedCodepoint: unshiftedCodepoint(for: key.keyCode, key: key)),
            from: pane, beforeShortcuts: true)
    }

    /// The same for a Control chord that arrives as a key command, while
    /// its key is still known: as a byte, Control-I is Tab and Control-M is
    /// Enter. A held command comes again as a new one.
    func takeRexBoundControlCommand(hidUsage: UIKeyboardHIDUsage, character: Character, modifiers: UIKeyModifierFlags) -> Bool {
        guard let pane = session as? RexPaneSession, let controller = RexController.controller(for: self) else { return false }
        var key = Self.rexKey(
            hidUsage: hidUsage.rawValue, action: .press, mods: ghosttyInputMods(from: modifiers), consumedMods: .none,
            text: nil, unshiftedCodepoint: character.lowercased().unicodeScalars.first?.value ?? 0)
        if controller.boundKeysDown.contains(key.key) { key.action = "repeat" }
        return controller.takeBoundKey(key, from: pane)
    }

    func rexWheelModifiers(for flags: UIKeyModifierFlags) -> RexWheelModifiers? {
        guard session is RexPaneSession, !flags.isEmpty,
              let controller = RexController.controller(for: self), controller.keymap.hasWheelBindings else { return nil }
        // Only the keyboard's first responder tracks physical modifier
        // sides (including Right Option's synthetic Control on iPad).
        // The hovered pane still owns the binding and its action.
        let keyboard = KeyboardTracker.shared.focusedTerminalView() ?? self
        let logical = ModTapManager.shared.logicalFlags(flags)
        let snapshot = RexWheelModifiers(Self.rexMods(keyboard.ghosttyInputMods(from: logical)))
        return controller.bindsWheel(nil, mods: snapshot.mods) ? snapshot : nil
    }

    func rexWheelKeys(for pan: UIPanGestureRecognizer, modifiers: RexWheelModifiers, steps: inout RexWheelSteps) -> [String] {
        guard session is RexPaneSession, let controller = RexController.controller(for: self) else { return [] }
        return steps.keys(for: pan.translation(in: self), velocity: pan.velocity(in: self)) {
            controller.bindsWheel($0, mods: modifiers.mods)
        }
    }

    /// Whether a pan is a wheel or trackpad scroll that belongs to a binding.
    /// Fingers on the screen never do, whatever a keyboard holds down.
    func isRexBoundScroll(_ pan: UIPanGestureRecognizer, modifiers: RexWheelModifiers? = nil) -> Bool {
        guard pan.numberOfTouches == 0, let modifiers = modifiers ?? rexWheelModifiers(for: pan.modifierFlags) else {
            return false
        }
        // Both recognizers must yield an unsupported direction to normal
        // scrolling, even when the opposite direction uses the same chord.
        var first = RexWheelSteps(mods: modifiers.mods)
        return !rexWheelKeys(for: pan, modifiers: modifiers, steps: &first).isEmpty
    }

    /// One wheel step over this pane, as a key pressed and let go.
    func takeRexWheelStep(_ name: String, modifiers: RexWheelModifiers) {
        guard let pane = session as? RexPaneSession, let controller = RexController.controller(for: self) else { return }
        var key = RexKey.named(name, mods: modifiers.wire)
        _ = controller.takeBoundKey(key, from: pane, beforeShortcuts: true)
        key.action = "release"
        _ = controller.takeBoundKey(key, from: pane)
    }

    /// A key going up ends its hold, however its press was taken.
    func releaseRexBoundKey(_ keyCode: UIKeyboardHIDUsage) {
        RexController.controller(for: self)?.boundKeysDown.remove(RexKeyNames.name(hidUsage: keyCode.rawValue))
    }

    /// Read-only mode, an exited program or the terminal's own keyboard
    /// lock: the surface takes no typing.
    var isRexInputSuppressed: Bool {
        surface.map { ghostty_surface_input_suppressed($0) } ?? false
    }

    // MARK: - Another client's grid

    /// Returns once the surface has parsed everything written to it so
    /// far, or once that can no longer happen (the surface or its pipe
    /// went away). Handing bytes to the pipe is not the surface having
    /// read them, and a change of grid must not get ahead of them. There
    /// is no timeout: a slow parse must not pass for a finished one.
    func waitUntilOutputIsParsed() async {
        let writer = outputPipeline.bufferedWriter
        let pipe = writer.pipePosition.pipe
        var pause = Duration.milliseconds(2)
        while !Task.isCancelled {
            guard let surface, writer.pipePosition.pipe == pipe else { return }
            if writer.pendingBytes == 0, ghostty_surface_parsed_bytes(surface) >= writer.pipePosition.written { return }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, .milliseconds(250))
        }
    }

    // MARK: - The block's snapshot

    /// A restore for a snapshot meant for this pane's surface, which sets
    /// how much image data it keeps.
    func makeRexSnapshotRestore() async -> GhosttySnapshotRestore? {
        guard let surface else { return GhosttySnapshotRestore(for: nil) }
        nonisolated(unsafe) let pointer = surface
        return await withCheckedContinuation { continuation in
            Self.ghosttyAPIQueue.async {
                continuation.resume(returning: GhosttySnapshotRestore(for: pointer))
            }
        }
    }

    /// Shows a decoded snapshot in this pane's surface, and says which
    /// surface took it. On `ghosttyAPIQueue`: the surface cannot be freed
    /// under the call, and the main actor never waits for the terminal.
    func applyRexSnapshot(
        _ restore: GhosttySnapshotRestore,
        force: Bool
    ) async -> (applied: GhosttySnapshotRestore.Applied, surfaceID: Int?) {
        guard let surface else { return (.refused, nil) }
        nonisolated(unsafe) let pointer = surface
        let applied = await withCheckedContinuation { continuation in
            Self.ghosttyAPIQueue.async {
                continuation.resume(returning: restore.apply(to: pointer, force: force))
            }
        }
        return (applied, Int(bitPattern: surface))
    }

    /// Feeds the rest of a snapshot into the surface that took its screen.
    /// Nil if the pane has another surface by now.
    func feedRexSnapshot(
        _ restore: GhosttySnapshotRestore,
        _ bytes: Data,
        expectedSurface: Int
    ) async -> GhosttySnapshotRestore.Status? {
        guard let surface, Int(bitPattern: surface) == expectedSurface else { return nil }
        nonisolated(unsafe) let pointer = surface
        return await withCheckedContinuation { continuation in
            Self.ghosttyAPIQueue.async {
                continuation.resume(returning: restore.feed(bytes, surface: pointer))
            }
        }
    }

    /// The grid the surface's terminal is at, or nil when it is busy or has
    /// none yet. Read without waiting, so it is safe on the main actor.
    var rexTerminalGrid: (cols: Int, rows: Int)? {
        guard let surface else { return nil }
        var cols: UInt16 = 0
        var rows: UInt16 = 0
        guard ghostty_surface_terminal_grid(surface, &cols, &rows) else { return nil }
        return (Int(cols), Int(rows))
    }

    /// Lets a Rex pane's held output go if the terminal is at the grid it
    /// waits for. A terminal busy just now is asked a few more times; the
    /// controller's own limit on the wait covers one that stays busy.
    func confirmRexTerminalGrid(for session: RexPaneSession) {
        if let grid = rexTerminalGrid {
            session.output.confirmGrid(cols: grid.cols, rows: grid.rows)
            return
        }
        guard session.output.isHolding else { return }
        Task { @MainActor [weak self, weak session] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(5))
                guard let self, let session, session.output.isHolding else { return }
                if let grid = self.rexTerminalGrid {
                    session.output.confirmGrid(cols: grid.cols, rows: grid.rows)
                    return
                }
            }
        }
    }

    /// The smallest text a pane shrinks to for another client's grid.
    private static let rexMinimumFitFontSize = 4.0

    /// Another client's grid that this pane cannot show at its own font
    /// size is drawn with smaller text, so the whole block is in view and
    /// is parsed at the size it was written for. `required` is what that
    /// grid takes at the pane's current cell size. No grid means no other
    /// client sizes the block, and the pane's own size comes back.
    func fitRexFont(grid: (cols: Int, rows: Int)?, required: CGSize, slot: CGSize) {
        guard let grid, required.width > 0, required.height > 0, slot.width > 0, slot.height > 0 else {
            if grid == nil {
                rexFitCeiling = nil
                setRexFitFontSize(nil)
            }
            return
        }
        // `required` is measured in cells of the size before a change still
        // in flight: fitting now would shrink twice and set a false ceiling.
        guard rexFitInFlight == nil else {
            rexFitInFlight?.skippedFit = true
            return
        }
        let own = fontSizeOverride ?? FontManager.shared.currentFontSize
        let current = rexFitFontSize ?? own
        if let ceiling = rexFitCeiling,
           ceiling.cols != grid.cols || ceiling.rows != grid.rows || ceiling.slot != slot {
            rexFitCeiling = nil
        }
        let ratio = min(slot.width / required.width, slot.height / required.height)
        var next = current
        if ratio < 1 {
            // Too large as drawn: this size is out for this grid and slot.
            rexFitCeiling = (grid.cols, grid.rows, slot, current)
            let scaled = (current * Double(ratio) * 2).rounded(.down) / 2
            next = max(Self.rexMinimumFitFontSize, min(current - 0.5, scaled))
        } else if rexFitFontSize != nil {
            // Room to spare: grow back, short of a size found too large.
            var grown = min(own, (current * Double(ratio) * 2).rounded(.down) / 2)
            if let ceiling = rexFitCeiling { grown = min(grown, ceiling.size - 0.5) }
            if grown > current { next = grown }
        }
        setRexFitFontSize(next >= own ? nil : next)
    }

    /// The fit size on its way to the surface, or else the one it has.
    var rexTargetFitFontSize: Double? {
        rexFitInFlight.map { $0.size } ?? rexFitFontSize
    }

    /// Back to the pane's own size, which the user just changed.
    func endRexFontFit() {
        rexFitCeiling = nil
        setRexFitFontSize(nil)
    }

    private func setRexFitFontSize(_ size: Double?) {
        // Against the size on its way, so repeated layouts don't queue it again.
        guard size != rexTargetFitFontSize, let surface, let ghosttyApp else { return }
        rexFitChangeCount &+= 1
        let change = rexFitChangeCount
        rexFitInFlight = (change, size, false)
        // Completions arrive in order, so `rexFitFontSize` is always the size
        // the surface last applied; a refused change leaves it alone.
        let applied: @MainActor @Sendable (Bool) -> Void = { [weak self] ok in
            guard let self else { return }
            if ok { self.rexFitFontSize = size }
            guard let inFlight = self.rexFitInFlight, inFlight.change == change else { return }
            self.rexFitInFlight = nil
            // Fit again from the new cells, even when they came out the same.
            // After a refusal, only if a fit was skipped meanwhile: no retry loop.
            if ok || inFlight.skippedFit { self.enclosingSplitHost?.setNeedsLayout() }
        }
        if let size {
            ghosttyApp.setFontSize(surface: surface, points: size, completion: applied)
        } else if let own = fontSizeOverride {
            ghosttyApp.setFontSize(surface: surface, points: own, completion: applied)
        } else {
            ghosttyApp.resetFontSize(surface: surface, completion: applied)
        }
    }

    // MARK: - Program status (OSC 7501)

    /// The block's records as the server holds them, replacing the pane's.
    /// The stream's snapshot carries none, so this is how a pane attached
    /// mid-task learns an agent is working or waiting. The local prompt
    /// rule (`dropUnfinished` at OSC 133;D) still applies on top.
    func replaceRexProgramStatus(with records: [RexProgramStatusRecord]) {
        let had = !programStatusRecords.records.isEmpty
        programStatusRecords.removeAll()
        for record in records {
            if let report = Self.programStatusReport(id: record.id ?? "", record: record) {
                programStatusRecords.apply(report)
            }
        }
        logRexProgramStatus("replaced")
        if had || !programStatusRecords.records.isEmpty { syncProgramStatus() }
    }

    func applyRexProgramStatus(_ change: RexProgramStatusChanged) {
        guard let report = Self.programStatusReport(id: change.id, record: change.record) else { return }
        programStatusRecords.apply(report)
        logRexProgramStatus("applied id=\"\(change.id)\"")
        syncProgramStatus()
    }

    func removeRexProgramStatus(ids: [String]) {
        let before = programStatusRecords.records.count
        programStatusRecords.remove(ids: ids)
        guard programStatusRecords.records.count != before else { return }
        logRexProgramStatus("removed \(ids)")
        syncProgramStatus()
    }

    /// Drops these records unless they hold a finished result, which
    /// stays until its program replaces or clears it.
    func removeUnfinishedRexProgramStatus(ids: [String]) {
        let unfinished = ids.filter { id in
            guard let state = programStatusRecords.records[id]?.state else { return false }
            return state != .done && state != .error
        }
        guard !unfinished.isEmpty else { return }
        removeRexProgramStatus(ids: unfinished)
    }

    private func logRexProgramStatus(_ what: String) {
        guard ProgramStatusDebugLogger.shared.isEnabled else { return }
        ProgramStatusDebugLogger.shared.event(
            "RECORDS", "pane=\(uuid) rex \(what) -> \(programStatusRecords.logDescription)")
    }

    /// The shell's own reports describe the pane, not a program, and keep
    /// arriving through the stream; the server's copies of them are skipped.
    private static func programStatusReport(id: String, record: RexProgramStatusRecord) -> Ghostty.Action.ProgramStatus? {
        guard !ShellProgramReports.owns(id: id) else { return nil }
        let state: Ghostty.Action.ProgramStatus.State = switch record.state {
        case "working": .working
        case "done": .done
        case "blocked": .blocked
        case "error": .error
        default: .idle
        }
        let kind: Ghostty.Action.ProgramStatus.Kind = switch record.kind {
        case "permission": .permission
        case "question": .question
        case "auth": .auth
        default: .none
        }
        return Ghostty.Action.ProgramStatus(
            id: id,
            state: state,
            kind: kind,
            progress: record.progress.map { UInt8(clamping: $0) },
            app: record.effectiveApp ?? record.app ?? "",
            title: record.title ?? "",
            msg: record.msg ?? ""
        )
    }

    private static func rexMods(_ mods: Ghostty.Input.Mods) -> RexKeyMods {
        RexKeyMods(
            shift: mods.contains(.shift),
            ctrl: mods.contains(.ctrl),
            alt: mods.contains(.alt),
            command: mods.contains(.cmd),
            capsLock: mods.contains(.caps),
            shiftRight: mods.contains(.shiftRight),
            ctrlRight: mods.contains(.ctrlRight),
            altRight: mods.contains(.altRight),
            commandRight: mods.contains(.cmdRight)
        )
    }
}
