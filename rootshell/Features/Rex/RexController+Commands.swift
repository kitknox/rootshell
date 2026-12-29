//
//  RexController+Commands.swift
//  rootshell
//
//  What the user does to a projected tab or pane, sent to the server. The
//  tabs and panes change when the server's next view says so, never here.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

extension RexController {

    /// The session a new tab belongs to: the selected tab's, else the first
    /// attached one.
    private func targetSessionID(for tab: TabModel?) -> String? {
        tab?.rexSessionId ?? attachedSessionIDs.first
    }

    private func report(_ response: RexPendingResponse) {
        Task { [weak self] in
            do {
                _ = try await response.value()
            } catch {
                self?.lastActionError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    // MARK: - Leaving

    /// Stops showing the session `tab` belongs to. It keeps running on the
    /// server and can be opened again from the status tab.
    func detachSession(of tab: TabModel) {
        guard let sessionID = tab.rexSessionId, attachedSessionIDs.contains(sessionID) else { return }
        let label = sessions.first(where: { $0.sessionId == sessionID })?.label ?? tab.rexSessionLabel
        detachSession(sessionID)
        let name = label.flatMap { $0.isEmpty ? nil : "\(serverKind.name) “\($0)”" } ?? serverKind.name
        NotificationCenter.default.post(
            name: .muxSessionDidDetach, object: nil, userInfo: ["displayName": name, "windowId": hostWindowId])
    }

    /// A session header's close button: leaves that session, and the server
    /// with it when no other session is showing, the way closing another
    /// multiplexer's gateway does.
    func closeSessionGroup(of tab: TabModel) {
        if attachedSessionIDs.count > 1 {
            detachSession(of: tab)
        } else {
            disconnect()
        }
    }

    /// Ends the connection and closes its status tab. Every session keeps
    /// running on the server.
    func disconnect() {
        let close = closeGatewayTab
        // A terminal gateway keeps its shell, and a reconnect of that shell
        // must not open the server again on its own.
        gatewayTerminal?.rexAutoAttachSuppressed = true
        stop()
        close?()
    }

    func setSessionDisclosure(_ action: RexClientAction, sessionID: String) {
        func group(_ id: String) -> String {
            TabGroupID.rex(ownerID: gatewayUUID, sessionID: id).rawValue
        }
        let change = RexSessionDisclosureChange(gateway: gatewayUUID, action: action, target: group(sessionID),
                                                groups: Set(attachedSessionIDs.map(group)))
        // A key binding or remote action can run before the sidebar exists.
        TabSidebarGroupCollapseStore.update { change.apply(to: &$0) }
        NotificationCenter.default.post(name: .rexSessionDisclosureChanged, object: change)
    }

    // MARK: - Windows

    func moveWindow(_ tab: TabModel, to id: String) {
        perform { try await self.transferWindow(tab, to: id) }
    }

    func transferWindow(_ tab: TabModel, to id: String) async throws {
        guard isActive, let channel, let source = tab.rexSessionId, let window = tab.rexWindowId,
              source != id, sessionList.ids.contains(id), tabs[window] === tab else {
            throw RexActionFailure.refused("Choose another session on this server")
        }
        try await ensureAttached(id)
        guard self.channel === channel else { throw RexError.closed }
        let sessions: Set = [source, id]
        try await windowPlacements.acquire(sessions)
        defer { finishPlacement(sessions, on: channel) }
        guard self.channel === channel, tab.rexSessionId == source, tabs[window] === tab,
              attachedSessionIDs.contains(id) else {
            throw RexActionFailure.refused("The tab or session changed")
        }
        // Read the destination first so the original tab and any local panes
        // travel with the window before the source prunes its missing windows.
        viewRefetchWanted.insert(source)
        try await outcome(of: channel.send("session.transfer_window",
            RexTransferWindow(sessionId: source, windowId: window, toSessionId: id)))
        try await readPlacedView(id, on: channel)
        if tab.isSelectedInWindow, let model = tab.hostModel { selectedTabDidChange(in: model) }
    }

    /// Opens a new window in the session of `tab`, right after `tab`'s
    /// window, and shows it. `directory` is a folder on the server; nil
    /// starts in the folder of the tab's focused block.
    func requestNewWindow(near tab: TabModel?, directory: String? = nil) {
        Task { [weak self] in
            do {
                try await self?.newWindow(near: tab, directory: directory)
            } catch {
                self?.lastActionError = Self.message(for: error)
            }
        }
    }

    /// `requestNewWindow(near:)`, returning once the server has answered.
    func newWindow(near tab: TabModel?, directory: String? = nil) async throws {
        guard isActive, let channel, let sessionID = targetSessionID(for: tab) else {
            throw RexActionFailure.refused("rootshell is not connected")
        }
        try await windowPlacements.acquire([sessionID])
        defer { finishPlacement([sessionID], on: channel) }
        guard self.channel === channel, attachedSessionIDs.contains(sessionID) else { throw RexError.closed }
        let pane = tab?.focusedTerminal
        let sourceHost = pane?.rexPaneBinding?.host
        if directory != nil, let pane, !reachesHostThroughPane(pane) { throw RexError.closed }
        // The server appends a new window; the one after the source is
        // where it moves to. Nil when the source is last or not in this session.
        let nextWindowID = tab?.rexSessionId == sessionID
            ? tab?.rexWindowId.flatMap { views[sessionID]?.windowID(after: $0) }
            : nil
        var directory = directory
        if directory == nil, let binding = pane?.rexPaneBinding {
            directory = await refreshWorkingDirectory(for: binding) ?? pane?.rexWorkingDirectory
        }
        guard self.channel === channel else { throw RexError.closed }
        viewRefetchWanted.insert(sessionID)
        let reply = try await channel.request(
            "session.new_window",
            RexNewWindow(sessionId: sessionID, layout: .shell(cwd: directory, host: sourceHost)),
            as: RexNewWindowResult.self)
        guard let windowID = reply.value.windowId else { return }
        if let nextWindowID {
            _ = try await channel.request(
                "session.move_window",
                RexMoveWindow(sessionId: sessionID, windowId: windowID, beforeWindowId: nextWindowID),
                as: RexEmptyPayload.self)
        }
        guard self.channel === channel else { throw RexError.closed }
        // Done once the tab shows and is selected, so a later action (a
        // close, say) finds the new tab rather than the one before it.
        pendingWindows[windowID] = PendingWindow(windowId: tab?.windowId)
        defer { pendingWindows[windowID] = nil }
        try await readPlacedView(sessionID, on: channel)
        guard tabs[windowID] != nil else {
            throw RexActionFailure.failed("The new tab was made on the server but did not show here")
        }
        showPendingWindows()
    }

    /// Opens a new window in `sessionID` and shows it. For a session with
    /// none, where there is no tab to open it beside.
    func requestNewWindow(inSession sessionID: String, from windowId: String? = nil) {
        guard isActive, let channel, attachedSessionIDs.contains(sessionID) else { return }
        let generation = self.generation, windowId = windowId ?? askingWindowId
        Task { [weak self] in
            do {
                let reply = try await channel.request(
                    "session.new_window",
                    RexNewWindow(sessionId: sessionID, layout: .shell(cwd: nil)),
                    as: RexNewWindowResult.self)
                guard let self, self.generation == generation, let windowID = reply.value.windowId else { return }
                self.pendingWindows[windowID] = PendingWindow(windowId: windowId)
                // The server's own news of it can have come first.
                self.showPendingWindows()
                self.fetchView(sessionID)
            } catch {
                self?.lastActionError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    func requestCloseWindow(_ tab: TabModel) {
        guard isActive, let channel, let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId else { return }
        report(channel.send("session.close_window", channel.closePayload(sessionId: sessionID, windowId: windowID)))
    }

    /// Names the window `view` is in. False when the pane is in no window
    /// of this connection, so the caller keeps its local title.
    @discardableResult
    func requestRenameWindow(of view: Ghostty.TerminalView, to label: String) -> Bool {
        guard isActive, let tab = tabs.values.first(where: { $0.id == view.containingTabID }) else { return false }
        requestRenameWindow(tab, to: label)
        return true
    }

    /// Every block of the tab's session follows this client: its size and
    /// its colors.
    func takeControlOfSession(of tab: TabModel) {
        guard isActive, let channel, let clientID, let sessionID = tab.rexSessionId,
              let view = views[sessionID] else { return }
        let blockIDs = view.windows.flatMap { $0.blocks.map(\.blockId) }
        guard !blockIDs.isEmpty else { return }
        for blockID in blockIDs { blockOwners[blockID] = clientID }
        report(channel.send("session.own_block", RexOwnBlock(sessionId: sessionID, blockIds: blockIDs, mode: "take")))
    }

    func requestRenamePane(_ pane: Ghostty.TerminalView, to label: String) {
        guard isActive, let channel, let binding = pane.rexPaneBinding,
              paneViews[binding.blockID] === pane else { return }
        report(channel.send("session.set_block_label", RexSetBlockLabel(
            sessionId: binding.sessionID, blockId: binding.blockID, label: label)))
    }

    func requestRenameWindow(_ tab: TabModel, to label: String) {
        guard isActive, let channel, let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId else { return }
        report(channel.send("session.set_window_label", RexSetWindowLabel(
            sessionId: sessionID, windowId: windowID, label: label)))
    }

    /// Tells the server where the user dragged its windows' tabs among those
    /// of their session in the app window.
    func commitOrder(of moved: [TabModel], in model: TabsModel) {
        guard isActive, let channel else { return }
        for (sessionID, tabs) in Dictionary(grouping: moved, by: \.rexSessionId) {
            guard let sessionID, let view = views[sessionID] else { continue }
            let local = model.tabs.filter { $0.rexSessionId == sessionID && $0.rexGatewayUUID == gatewayUUID }
                .compactMap(\.rexWindowId)
            let moves = TabLayout.serverMoves(
                of: tabs.compactMap(\.rexWindowId), among: local, in: view.windows.map(\.windowId))
            for move in moves {
                report(channel.send("session.move_window", RexMoveWindow(
                    sessionId: sessionID,
                    windowId: move.moving,
                    beforeWindowId: move.before
                )))
            }
        }
    }

    // MARK: - Blocks

    /// Splits `view`'s block. The new block goes right or below, or left
    /// or above when `before` is set.
    func requestSplit(
        of view: Ghostty.TerminalView,
        horizontal: Bool,
        before: Bool = false,
        directory: String? = nil
    ) {
        Task { [weak self] in
            do {
                try await self?.split(of: view, horizontal: horizontal, before: before, directory: directory)
            } catch {
                self?.lastActionError = Self.message(for: error)
            }
        }
    }

    /// `requestSplit(of:)`, returning once the server has answered.
    func split(
        of view: Ghostty.TerminalView,
        horizontal: Bool,
        before: Bool = false,
        directory: String? = nil
    ) async throws {
        guard isActive, let channel, let binding = view.rexPaneBinding else {
            throw RexActionFailure.refused("rootshell is not connected")
        }
        if directory != nil, !reachesHostThroughPane(view) { throw RexError.closed }
        let generation = self.generation
        var directory = directory
        if directory == nil {
            directory = await refreshWorkingDirectory(for: binding) ?? view.rexWorkingDirectory
        }
        guard self.generation == generation, isActive else { throw RexActionFailure.refused("rootshell is not connected") }
        let response = channel.send("session.new_split", RexNewSplit(
            sessionId: binding.sessionID,
            anchorId: binding.blockID,
            direction: horizontal ? "horizontal" : "vertical",
            side: before ? "before" : "after",
            layout: .shell(cwd: directory, host: binding.host)
        ))
        try await focusNewPane(from: response, in: binding.sessionID)
    }

    /// The browser belongs to this server. Never pass a different host's
    /// directory to it, even if the path looks familiar.
    func openFileBrowser(beside binding: Ghostty.TerminalView.RexPaneBinding) async throws {
        guard let channel, isActive, creators?.hasFileBrowser == true,
              let source = block(for: binding), source.host == nil else { throw RexError.closed }
        let directory = await refreshWorkingDirectory(for: binding)
        guard self.channel === channel, block(for: binding) != nil else { throw RexError.closed }
        let split = RexNewSplit(sessionId: binding.sessionID, anchorId: binding.blockID,
                                direction: "horizontal", side: "after", layout: .fileBrowser(directory: directory))
        try await focusNewPane(from: channel.send("session.new_split", split), in: binding.sessionID)
    }

    /// A split or floating shell creates one block. Its view can arrive
    /// before the reply, or the next layout can consume the focus request.
    func focusNewPane(from response: RexPendingResponse, in sessionID: String) async throws {
        let generation = self.generation
        try await outcome(of: response)
        guard let blockID = try? await response.decoded(RexNewWindowResult.self).value.blockIds?.first,
              self.generation == generation else { return }
        if let view = paneViews[blockID],
           let tab = tabs.values.first(where: { $0.id == view.containingTabID }),
           tab.splitTree.contains(view) {
            requestedFocus = nil
            focusPane(view, in: tab)
        } else {
            requestedFocus = .block(blockID)
            try? await showCurrentView(sessionID)
        }
    }

    /// Waits for a request's answer; a refusal is the server's own message.
    func outcome(of response: RexPendingResponse) async throws {
        do {
            _ = try await response.value()
        } catch let remote as RexRemoteError {
            throw RexActionFailure(code: remote.code == RexRemoteError.notSupported ? "not_supported" : "refused",
                                   message: remote.message)
        }
    }

    func requestClose(of view: Ghostty.TerminalView) {
        guard isActive, let channel, let binding = view.rexPaneBinding else { return }
        report(channel.send("block.close", channel.closePayload(sessionId: binding.sessionID, blockId: binding.blockID)))
    }

    func requestFocus(of view: Ghostty.TerminalView) {
        guard let binding = view.rexPaneBinding else { return }
        let window = tab(of: view)?.rexWindowId.map {
            RexFocusGate.Window(sessionID: binding.sessionID, windowID: $0)
        }
        guard isActive, let channel else {
            // With no retry coming it would move everyone's focus much later.
            if case .failed = phase { return }
            if let window, !didEnd { focusGate.hold(window, blockID: binding.blockID) }
            return
        }
        let response = channel.send(
            "session.focus_block", RexBlockRef(sessionId: binding.sessionID, blockId: binding.blockID))
        if let window {
            let move = focusGate.noteSent(window, blockID: binding.blockID)
            Task { [weak self] in
                var revision: Int?
                do {
                    // Longer than a silent link takes to be closed (the limit
                    // plus a ping interval), which keeps the move for later.
                    revision = try await channel.reply(
                        to: response, as: RexRevisionResult.self, timeout: .seconds(180)).value.revision
                } catch RexError.closed {
                    // Unanswered: `connectionClosed` keeps it for the next connection.
                    return
                } catch {}
                guard let self, self.channel === channel else { return }
                self.focusGate.noteAnswered(move, revision: revision)
                self.followServerFocus(in: window)
            }
        }
        if let session = paneSessions[binding.blockID] { takeOwnership(of: session) }
        raiseIfFloating(view)
    }

    /// Reports the panes chosen while the connection was down.
    func reportHeldFocus() {
        for move in focusGate.takeHeld() {
            // Another client may have moved the pane to a different window.
            if let view = paneViews[move.blockID], view.rexPaneBinding?.sessionID == move.window.sessionID,
               tab(of: view)?.rexWindowId == move.window.windowID {
                requestFocus(of: view)
            } else {
                followServerFocus(in: move.window)
            }
        }
    }

    /// Zooms a block to fill its window (true), restores the layout
    /// (false), or switches between the two (nil). Zoom is the server's
    /// state: its next view sets the tab's zoomed pane. False when there is
    /// no connection to send it on.
    @discardableResult
    func requestZoom(_ binding: Ghostty.TerminalView.RexPaneBinding, zoom: Bool? = nil) -> Bool {
        guard isActive, let channel else { return false }
        report(channel.send("session.zoom_block", RexZoomBlock(
            sessionId: binding.sessionID, blockId: binding.blockID, zoom: zoom)))
        return true
    }

    func requestZoom(of view: Ghostty.TerminalView, zoom: Bool? = nil) {
        guard let binding = view.rexPaneBinding else { return }
        requestZoom(binding, zoom: zoom)
    }

    func requestSwap(
        _ first: Ghostty.TerminalView.RexPaneBinding,
        with second: Ghostty.TerminalView.RexPaneBinding
    ) {
        guard isActive, let channel, first.sessionID == second.sessionID, first.blockID != second.blockID else { return }
        report(channel.send("session.swap_blocks", RexSwapBlocks(
            sessionId: first.sessionID, blockId: first.blockID, otherBlockId: second.blockID)))
    }

    /// An edge inserts beside the anchor, the center exchanges blocks.
    func requestMove(
        _ binding: Ghostty.TerminalView.RexPaneBinding,
        beside anchor: Ghostty.TerminalView.RexPaneBinding,
        zone: PaneDropZone
    ) {
        guard isActive, let channel, binding.sessionID == anchor.sessionID, binding.blockID != anchor.blockID else { return }
        if zone == .swap { return requestSwap(binding, with: anchor) }
        let horizontal = zone == .left || zone == .right
        let before = zone == .left || zone == .top
        report(channel.send("session.move_block", RexMoveBlock(
            sessionId: binding.sessionID,
            blockId: binding.blockID,
            anchorBlockId: anchor.blockID,
            direction: horizontal ? "horizontal" : "vertical",
            side: before ? "before" : "after"
        )))
    }

    func requestMerge(_ source: Ghostty.TerminalView.RexPaneBinding, from tab: TabModel,
                      beside anchor: Ghostty.TerminalView.RexPaneBinding, in target: TabModel,
                      as placement: RexMergePlacement) {
        guard let request = tab.paneMove.begin(merging: true) else { return }
        Task { @MainActor in
            do {
                _ = try await movePane(source, from: tab, beside: anchor, in: target, mergingAs: placement)
                tab.paneMove.finish(request)
            } catch {
                tab.paneMove.finish(request)
                let message = error is PaneRefloatError
                    ? error.localizedDescription
                    : String(localized: "Couldn’t merge tab: \(error.localizedDescription)")
                // The source may be in the background or gone altogether.
                (target.hostModel?.selectedTab ?? target).paneMove.showError(message)
            }
        }
    }

    /// Publish only the completed layout. A new tab gets the whole pane,
    /// while an existing tab keeps an incoming float in its own layer.
    func movePane(_ source: Ghostty.TerminalView.RexPaneBinding, from tab: TabModel,
                  beside anchor: Ghostty.TerminalView.RexPaneBinding?, in target: TabModel?,
                  mergingAs placement: RexMergePlacement? = nil) async throws -> TabModel {
        guard isActive, let channel else { throw RexError.closed }
        let session = source.sessionID
        try await windowPlacements.acquire([session])
        defer { finishPlacement([session], on: channel) }
        let changed = RexActionFailure.refused(String(localized: "The pane layout changed."))
        guard self.channel === channel, attachedSessionIDs.contains(session), source.gatewayUUID == gatewayUUID,
              tab.rexSessionId == session, let from = tab.rexWindowId, tabs[from] === tab,
              let view = views[session], paneViews[source.blockID]?.containingTabID == tab.id
        else { throw changed }

        if target == nil, anchor == nil, placement == nil {
            let windowId = tab.windowId
            viewRefetchWanted.insert(session)
            let window = try await channel.movePaneToNewWindow(source.blockID, from: from, in: view)
            try await readPlacedView(session, on: channel)
            guard let newTab = tabs[window], paneViews[source.blockID]?.containingTabID == newTab.id
            else { throw changed }
            TabPlacement.bring(newTab, to: windowId, for: self)
            return newTab
        }

        // Closing the last server block's window would also retire any
        // client-only panes. Check again after waiting for placement.
        guard placement == nil || tab.splitTree.paneCount == 1,
              let target, let anchor, anchor.gatewayUUID == gatewayUUID, anchor.sessionID == session,
              target.rexSessionId == session, let to = target.rexWindowId, tabs[to] === target,
              let terminal = paneViews[anchor.blockID], terminal.containingTabID == target.id,
              let plan = view.paneMove(source.blockID, from: from, beside: anchor.blockID, in: to,
                                       stacked: terminal.stackIncomingPane, mergingAs: placement)
        else { throw changed }

        try await outcome(of: channel.send("session.move_block", plan.move))
        if placement != nil { tab.paneMove.awaitingMergeLayout = true }
        // Even a failed second request must reconcile the successful move.
        viewRefetchWanted.insert(session)
        if let refloat = plan.refloat {
            do {
                try await outcome(of: channel.send("session.float_block", refloat))
            } catch {
                // Reconcile the successful move before choosing where to
                // present an error, since a merge retires its source tab.
                try? await readPlacedView(session, on: channel)
                throw PaneRefloatError(reason: error.localizedDescription)
            }
        }
        try await readPlacedView(session, on: channel)
        return target
    }

    /// Evens out the tab's splits. The server has no call for it, so every
    /// border goes where equal panes along its direction put it.
    func requestEqualizeSplits(_ tab: TabModel) {
        guard isActive, let channel, let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId,
              let layout = views[sessionID]?.windows.first(where: { $0.windowId == windowID })?.tiledLayer?.layout
        else { return }
        for border in layout.equalBorders {
            report(channel.send("session.resize_pane", RexResizePane(
                sessionId: sessionID,
                direction: border.horizontal ? "horizontal" : "vertical",
                beforeBlockId: border.before,
                afterBlockId: border.after,
                ratio: border.ratio
            )))
        }
    }


    /// Moves the border between two panes: `before` is on its left or top.
    func requestResize(
        before: Ghostty.TerminalView,
        after: Ghostty.TerminalView,
        horizontal: Bool,
        ratio: Double
    ) {
        guard isActive, let channel, let first = before.rexPaneBinding, let second = after.rexPaneBinding,
              first.sessionID == second.sessionID, ratio > 0, ratio < 1 else { return }
        report(channel.send("session.resize_pane", RexResizePane(
            sessionId: first.sessionID,
            direction: horizontal ? "horizontal" : "vertical",
            beforeBlockId: first.blockID,
            afterBlockId: second.blockID,
            ratio: ratio
        )))
    }
}
