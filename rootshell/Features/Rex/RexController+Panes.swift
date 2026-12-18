//
//  RexController+Panes.swift
//  rootshell
//
//  What happens between a block and its pane: attaching the block's stream
//  to the surface, sending typed input and the pane's size, and applying
//  the events a terminal block reports.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os
import UIKit

extension RexController {

    // MARK: - Pane sessions

    func makePaneSession(for binding: Ghostty.TerminalView.RexPaneBinding) -> RexPaneSession? {
        guard binding.gatewayUUID == gatewayUUID, !didEnd else { return nil }
        return RexPaneSession(controller: self, sessionID: binding.sessionID, blockID: binding.blockID)
    }

    func paneSessionDidStart(_ session: RexPaneSession) {
        guard !didEnd else { return }
        session.isUnavailable = block(sessionID: session.sessionID, blockID: session.blockID)?.isAvailable == false
        paneSessions[session.blockID] = session
        attach(session)
    }

    func paneSessionDidStop(_ session: RexPaneSession) {
        guard paneSessions[session.blockID] === session else { return }
        paneSessions.removeValue(forKey: session.blockID)
        blockStreams.removeValue(forKey: session.blockID)?.stop(end: true)
    }

    /// Starts the stream of every started pane that has none: after a
    /// connect, and when the app returns to the foreground.
    func attachPendingPanes() {
        for session in paneSessions.values where blockStreams[session.blockID] == nil {
            attach(session)
        }
    }

    /// A transferred block keeps its ID, but its stream and input must use
    /// the destination session. The destination view may arrive first.
    func reattachTransferredPane(_ binding: Ghostty.TerminalView.RexPaneBinding) {
        let id = binding.blockID
        blockStreams.removeValue(forKey: id)?.stop(end: true)
        tickets[id] = nil
        if let session = paneSessions[id] {
            session.sessionID = binding.sessionID
            session.isStreamLive = false
            session.resizes = RexResizeQueue()
            session.lastSentTheme = nil
            session.lastSentFocus = nil
            attach(session)
        }
        NotificationCenter.default.post(name: .rexPaneBindingsChanged, object: gatewayUUID)
    }

    func applyAvailability(of block: RexBlock) {
        let id = block.blockId
        guard let view = paneViews[id] else { return }
        view.isRexPaneUnavailable = !block.isAvailable
        if !block.isAvailable {
            view.rexPaneLabel = block.availability?.message ?? String(localized: "Pane unavailable")
            input.discardPending(for: id)
            tickets[id] = nil
            blockStreams.removeValue(forKey: id)?.stop(end: true)
            if let session = paneSessions[id] {
                session.isUnavailable = true
                session.isStreamLive = false
                session.resizes = RexResizeQueue()
                session.lastSentTheme = nil
                session.lastSentFocus = nil
                view.resetTypingPrediction()
            }
        } else if let session = paneSessions[id], session.isUnavailable {
            session.isUnavailable = false
            attach(session)
        }
    }

    private func attach(_ session: RexPaneSession) {
        let blockID = session.blockID
        guard isActive, let channel, let transport, blockStreams[blockID] == nil,
              block(sessionID: session.sessionID, blockID: blockID)?.isAvailable == true,
              let view = paneViews[blockID], !Ghostty.isAppBackgroundedAtomic else { return }

        // Request ownership and the latest layout before opening the stream.
        // The snapshot can still arrive at the block's previous size.
        let visible = tabsModel?.selectedTabID == view.containingTabID
        _ = channel.send("session.own_block", RexOwnBlock(
            sessionId: session.sessionID, blockIds: [blockID], mode: visible ? "take" : "request"))
        if view.herdrTargetGrid == nil, let size = view.surfaceSize, size.columns > 0, size.rows > 0 {
            reportOwnGrid(for: session, cols: Int(size.columns), rows: Int(size.rows),
                          cellWidthPx: Int(size.cell_width_px), cellHeightPx: Int(size.cell_height_px))
        } else if let own = session.ownSize, let next = session.resizes.enqueue(own) {
            sendResize(next, for: session, on: channel)
        }
        sendTheme(for: session)

        var first: String?
        if let ticket = tickets.removeValue(forKey: blockID), ticket.expires > Date() { first = ticket.ticket }
        let sessionID = session.sessionID
        let generation = self.generation
        let token = UUID()
        let stream = RexBlockStream(
            id: token,
            sessionID: sessionID,
            blockID: blockID,
            transport: transport,
            output: session.output,
            ticket: {
                try await channel.request(
                    "data.connect", RexDataConnect(sessionId: sessionID, blockId: blockID), as: RexTicketResult.self
                ).value.ticket
            },
            settled: { @MainActor [weak self] in
                await self?.paneViews[blockID]?.waitUntilOutputIsParsed()
            },
            makeSnapshot: { @MainActor [weak self] in
                guard let view = self?.paneViews[blockID] else { return GhosttySnapshotRestore(for: nil) }
                return await view.makeRexSnapshotRestore()
            },
            applySnapshot: { @MainActor [weak self] restore, force in
                guard let self, self.generation == generation, self.blockStreams[blockID]?.id == token,
                      let view = self.paneViews[blockID] else { return (.refused, nil) }
                let shown = await view.applyRexSnapshot(restore, force: force)
                guard shown.applied == .applied, let surfaceID = shown.surfaceID else { return (shown.applied, nil) }
                return (.applied, RexBlockStream.SnapshotTarget(view: view, surfaceID: surfaceID))
            },
            feedSnapshot: { @MainActor [weak self] restore, bytes, target in
                guard let self, self.generation == generation, self.blockStreams[blockID]?.id == token,
                      let view = target.view, self.paneViews[blockID] === view else { return nil }
                return await view.feedRexSnapshot(restore, bytes, expectedSurface: target.surfaceID)
            },
            onEvent: { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.streamEvent(event, blockID: blockID, stream: token, generation: generation)
                }
            }
        )
        blockStreams[blockID] = stream
        stream.start(first: first)
    }

    private func streamEvent(_ event: RexBlockStream.Event, blockID: String, stream: UUID, generation: UUID) {
        // A stream that was replaced (dropped output, a restart) can still
        // have an event on its way: only the block's current stream counts.
        guard self.generation == generation, blockStreams[blockID]?.id == stream,
              let session = paneSessions[blockID] else { return }
        switch event {
        case .live(let cols, let rows, let hold):
            streamGridDidChange(session, cols: cols, rows: rows, ownedHere: false, hold: hold)
            // A stream that started over repainted the screen under any
            // prediction still drawn.
            if session.isStreamLive { paneViews[blockID]?.resetTypingPrediction() }
            session.isStreamLive = true
            paneViews[blockID]?.refreshTypingPrediction()
            if let binding = paneViews[blockID]?.rexPaneBinding {
                Task { [weak self] in _ = await self?.refreshWorkingDirectory(for: binding) }
                readProgramStatus(for: binding)
            }
        case .resized(let cols, let rows, let owner, let hold):
            if let owner { blockOwners[blockID] = owner } else { blockOwners.removeValue(forKey: blockID) }
            streamGridDidChange(session, cols: cols, rows: rows, ownedHere: owner != nil && owner == clientID, hold: hold)
        case .childExited:
            break
        case .echoed(let sentBefore):
            paneViews[blockID]?.noteTypingPredictionEchoed(sentBefore: sentBefore)
        case .ended(let message):
            blockStreams.removeValue(forKey: blockID)
            session.isStreamLive = false
            paneViews[blockID]?.refreshTypingPrediction()
            if let message { Self.logger.error("rex stream for \(blockID, privacy: .public) ended: \(message, privacy: .public)") }
        }
    }

    /// The block's output from here on is written for `cols` by `rows`, and
    /// the stream is holding it back until the pane's parser is at that
    /// grid. Only the stream moves the pane's grid: ownership arrives on
    /// the control connection, out of step with the output. Another
    /// client's grid, or a snapshot's, pins the pane to it; this client's
    /// sizes unpin it (`RexGridPolicy`). Output goes once the parser
    /// confirms the grid, or after a moment if the pane cannot get there.
    private func streamGridDidChange(_ session: RexPaneSession, cols: Int, rows: Int, ownedHere: Bool, hold: Int?) {
        guard let hold else { return }
        guard let view = paneViews[session.blockID] else {
            session.output.release(hold)
            return
        }
        // The grid the surface's terminal is at now. A terminal too busy to
        // say counts as not there yet: the size last asked of it may still
        // be on its way.
        let terminal = view.appliedTerminalGrid
        if session.ownSize == nil, view.herdrTargetGrid == nil, let size = view.surfaceSize {
            reportOwnGrid(for: session, cols: Int(size.columns), rows: Int(size.rows),
                          cellWidthPx: Int(size.cell_width_px), cellHeightPx: Int(size.cell_height_px))
        }
        let decision = RexGridPolicy.decide(
            stream: (cols, rows), own: session.ownGrid, surface: terminal, ownedHere: ownedHere)
        view.herdrTargetGrid = decision.pinned
        if decision.releaseNow {
            session.output.release(hold)
            return
        }
        // Each resize Ghostty applies has the terminal asked again
        // (`updatePTYSize`), which ends the wait. So does asking now, once a
        // terminal that was busy can answer.
        view.confirmRexTerminalGrid(for: session)
        let output = session.output
        Task {
            try? await Task.sleep(for: .milliseconds(750))
            output.release(hold)
        }
    }

    /// A stream was replaced or lost: no pane may keep predicting against it.
    func refreshPanePredictions() {
        for view in paneViews.values { view.refreshTypingPrediction() }
    }

    // MARK: - Directories

    /// Where the block's foreground program is, asked of the server now. A
    /// shell's own report can be missing, or describe another machine it
    /// has connected to; the server looks at the process itself.
    func refreshWorkingDirectory(for binding: Ghostty.TerminalView.RexPaneBinding) async -> String? {
        guard let target = block(for: binding), target.isAvailable,
              target.creatorName == Rex.terminalCreator else { return blockDirectories[binding.blockID] }
        guard isActive, let channel else { return blockDirectories[binding.blockID] }
        let reply = try? await channel.request(
            RexTerminalMethod.process,
            RexBlockCall(sessionId: binding.sessionID, blockId: binding.blockID, args: RexEmptyPayload()),
            as: RexProcessResult.self)
        if let directory = reply?.value.workingDirectory { noteDirectory(directory, ofBlock: binding.blockID) }
        refreshTitle(ofTabShowing: binding.blockID)
        return blockDirectories[binding.blockID]
    }

    /// Records where the server found a block's foreground program. The
    /// pane's project follows it, as it follows a shell's own report.
    private func noteDirectory(_ directory: String, ofBlock blockID: String) {
        guard blockDirectories[blockID] != directory else { return }
        blockDirectories[blockID] = directory
        if let view = paneViews[blockID] { AgentAttentionCenter.shared.notePwdChanged(terminal: view) }
    }

    func block(sessionID: String, blockID: String) -> RexBlock? {
        views[sessionID]?.windows.lazy.flatMap(\.layers).flatMap(\.blocks).first { $0.blockId == blockID }
    }

    func block(for binding: Ghostty.TerminalView.RexPaneBinding) -> RexBlock? {
        block(sessionID: binding.sessionID, blockID: binding.blockID)
    }

    /// A pane binding captures placement when the view is projected. Keep
    /// that host boundary even while the live view is being replaced.
    func reachesHostThroughPane(_ pane: Ghostty.TerminalView) -> Bool {
        guard let binding = pane.rexPaneBinding, binding.gatewayUUID == gatewayUUID,
              binding.host == nil, block(for: binding)?.isAvailable != false else { return false }
        return endpoint.isLocal || gatewayTerminal != nil
    }

    /// The machine the blocks' directories are on, as project lookups key
    /// it. A server no pane reaches gets a key of its own, so its paths are
    /// never taken for this device's.
    func projectHostKey(for pane: Ghostty.TerminalView) -> String {
        if let binding = pane.rexPaneBinding, let host = binding.host {
            return "\(endpoint.storeKey)/\(block(for: binding)?.hostId ?? host)"
        }
        if let gatewayTerminal { return AgentAttentionCenter.hostKey(for: gatewayTerminal) }
        return endpoint.isLocal ? AgentAttentionCenter.localHostKey : endpoint.storeKey
    }

    // MARK: - Titles

    /// A tab whose window has no name, and whose program set no title, is
    /// named for where it is working, so tabs of one server tell apart.
    func refreshTitle(of tab: TabModel) {
        guard tab.rexWindowLabel == nil,
              let pane = tab.focusedTerminal ?? tab.splitTree.terminalLeaves.first,
              TabModel.shouldUseFallbackTitle(pane.title),
              let title = directoryTitle(of: pane) else { return }
        tab.applyResolvedTitle(title)
    }

    /// Pane labels take precedence over program titles and working directories.
    func displayTitle(of pane: Ghostty.TerminalView) -> String? {
        if let label = pane.rexPaneLabel { return label }
        if !TabModel.shouldUseFallbackTitle(pane.title) { return pane.title }
        return directoryTitle(of: pane)
    }

    private func directoryTitle(of pane: Ghostty.TerminalView) -> String? {
        pane.rexPaneBinding.flatMap { blockDirectories[$0.blockID] }.map(Self.directoryTitle)
    }

    private func refreshTitle(ofTabShowing blockID: String) {
        paneViews[blockID]?.enclosingFloatingCard?.header.titleRevision &+= 1
        guard let view = paneViews[blockID],
              let tab = tabs.values.first(where: { $0.id == view.containingTabID }) else { return }
        refreshTitle(of: tab)
    }

    /// The directory's own name, or `~` for a home directory. The path may
    /// be another machine's, so home is told by its shape.
    nonisolated static func directoryTitle(_ directory: String) -> String {
        let parts = directory.split(separator: "/")
        if directory == "/root" || directory == "/var/root" { return "~" }
        if parts.count == 2, parts[0] == "Users" || parts[0] == "home" { return "~" }
        return parts.last.map(String.init) ?? "/"
    }

    // MARK: - Input

    /// Keys are held while the connection is down. While it is up, a pane
    /// whose stream ended shows a stale screen: nothing typed there is sent.
    private func acceptsInput(for session: RexPaneSession) -> Bool {
        guard acceptsInput, !session.isUnavailable else { return false }
        return !isActive || session.isStreamLive || blockStreams[session.blockID] != nil
    }

    /// A key the surface was given. The surface does not write it: the
    /// server encodes it against its own terminal state. Typed while the
    /// connection is down, it goes once it is back.
    func sendKey(_ key: RexKey, prefix: [String] = [], from session: RexPaneSession) {
        guard acceptsInput(for: session) else { return }
        takeOwnership(of: session)
        input.enqueue(
            [prefix.isEmpty ? .key(key) : .sequenceKey(key, prefix: prefix)],
            sessionID: session.sessionID, blockID: session.blockID)
    }

    func paste(_ text: String, from session: RexPaneSession) -> Bool {
        guard isActive, acceptsInput(for: session),
              let target = block(sessionID: session.sessionID, blockID: session.blockID),
              target.isTerminal else { return false }
        return input.paste(text, sessionID: session.sessionID, blockID: session.blockID)
    }

    /// Bytes the app typed for the user.
    func sendTyped(_ data: Data, from session: RexPaneSession) {
        guard acceptsInput(for: session) else { return }
        takeOwnership(of: session)
        input.enqueue(RexTypedInput.items(for: data), sessionID: session.sessionID, blockID: session.blockID)
    }

    /// Bytes the surface wrote itself that are the user's: a paste, a mouse
    /// report. Never held for a reconnect: a paste arrives in reads that
    /// cannot be told apart, so a held read could be a tail without its head.
    func sendWrite(_ data: Data, from session: RexPaneSession) {
        guard isActive, acceptsInput(for: session) else { return }
        input.enqueue([.write(data)], sessionID: session.sessionID, blockID: session.blockID)
    }

    // MARK: - Size and ownership

    /// The server keeps each client's last size and uses the owner's, so the
    /// size is always reported, owner or not.
    func reportOwnGrid(for session: RexPaneSession, cols: Int, rows: Int, cellWidthPx: Int, cellHeightPx: Int) {
        let cell = cellWidthPx > 0 && cellHeightPx > 0
        let size = RexTerminalMethod.Resize(
            columns: cols, rows: rows,
            cellWidthPx: cell ? cellWidthPx : nil, cellHeightPx: cell ? cellHeightPx : nil)
        reportOwnGrid(for: session, size: size)
    }

    func reportOwnGrid(for session: RexPaneSession, size: RexTerminalMethod.Resize) {
        guard size.columns > 0, size.rows > 0 else { return }
        session.ownSize = size
        // The surface can report its constructor's provisional grid before
        // start(). Attach samples the current surface when the session starts.
        guard isActive, let channel, paneSessions[session.blockID] === session,
              block(sessionID: session.sessionID, blockID: session.blockID)?.isAvailable == true else { return }
        if let next = session.resizes.enqueue(size) {
            sendResize(next, for: session, on: channel)
        }
    }

    private func sendResize(_ size: RexTerminalMethod.Resize, for session: RexPaneSession, on channel: RexControlChannel) {
        let sessionID = session.sessionID
        guard let response = channel.rendererCall("resize", RexBlockCall(
            sessionId: sessionID, blockId: session.blockID, args: size)) else {
            _ = session.resizes.completed(success: false)
            return
        }
        Task { [weak self, weak session] in
            let reply = try? await channel.reply(to: response, as: RexEmptyPayload.self)
            guard let self, let session, self.channel === channel,
                  session.sessionID == sessionID, self.paneSessions[session.blockID] === session else { return }
            if let next = session.resizes.completed(success: reply != nil) {
                self.sendResize(next, for: session, on: channel)
            }
        }
    }

    /// Reports the pane's default colors. The server answers a program's
    /// color and light-or-dark queries from what the block's owner reported,
    /// and like the size it keeps each client's report for when it owns.
    func sendTheme(for session: RexPaneSession) {
        guard isActive, let channel, let view = paneViews[session.blockID],
              block(sessionID: session.sessionID, blockID: session.blockID)?.isAvailable == true else { return }
        // Captured from the surface's config on every theme change; a pane
        // attaching before its first config push asks for it directly.
        if view.herdrHostTheme == nil { view.herdrHostTheme = ghosttyApp?.hostTheme(for: view) }
        guard let theme = view.herdrHostTheme, session.lastSentTheme != theme else { return }
        session.lastSentTheme = theme
        func rgb(_ color: HerdrHostTheme.RGB) -> RexTerminalMethod.SetTheme.RGB { (color.r, color.g, color.b) }
        _ = channel.rendererCall("set_theme", RexBlockCall(
            sessionId: session.sessionID,
            blockId: session.blockID,
            args: RexTerminalMethod.SetTheme(
                foreground: rgb(theme.foreground),
                background: rgb(theme.background),
                // The cursor follows the text color unless a program sets one.
                cursor: rgb(theme.foreground),
                palette: theme.palette.map(rgb),
                isLight: theme.isLight
            )
        ))
    }

    /// The pane gained or lost focus. The surface's own focus reports never
    /// leave it, so a program that asked for them hears it from the server.
    func paneFocusDidChange(_ view: Ghostty.TerminalView, focused: Bool) {
        guard isActive, let channel, let binding = view.rexPaneBinding,
              let session = paneSessions[binding.blockID], session.isStreamLive,
              session.lastSentFocus != focused else { return }
        session.lastSentFocus = focused
        _ = channel.send("block.event", RexBlockEventCall.focus(
            focused, sessionId: binding.sessionID, blockId: binding.blockID))
    }

    /// Output was dropped before it reached the surface, so the screen is
    /// wrong: the stream starts over from a new snapshot.
    func pipelineDidOverflow(blockID: String) {
        guard let session = paneSessions[blockID] else { return }
        blockStreams.removeValue(forKey: blockID)?.stop(end: true)
        session.isStreamLive = false
        paneViews[blockID]?.resetTypingPrediction()
        attach(session)
    }

    /// The pane's theme changed: a new global theme, a tab or window
    /// override, or a switch between light and dark.
    func paneThemeDidChange(_ view: Ghostty.TerminalView) {
        guard let blockID = view.rexPaneBinding?.blockID, let session = paneSessions[blockID] else { return }
        sendTheme(for: session)
    }

    /// The user is working in this pane: its block follows this client.
    func takeOwnership(of session: RexPaneSession) {
        guard isActive, let channel, let clientID, blockOwners[session.blockID] != clientID,
              block(sessionID: session.sessionID, blockID: session.blockID)?.isAvailable == true else { return }
        let blockID = session.blockID
        blockOwners[blockID] = clientID
        _ = channel.send("session.own_block", RexOwnBlock(
            sessionId: session.sessionID, blockIds: [blockID], mode: "take"))
        // The pane keeps any grid it is pinned to: the stream's resize to
        // this client's size unpins it, after the output written before it.
    }

    // MARK: - Tab selection

    /// The tab showing changed: its panes' blocks follow this client.
    func selectedTabDidChange() {
        guard let tabsModel, let selected = tabsModel.selectedTabID else { return }
        updateGatewayTabVisibility()
        if let tab = tabsModel.selectedTab, tab.rexGatewayUUID == gatewayUUID, let id = tab.rexSessionId {
            refreshGatewayGroup()
            RexSessionStore.setSessionID(id, for: sessionStoreKey)
        }
        guard isActive else { return }
        for (blockID, view) in paneViews where view.containingTabID == selected {
            if let session = paneSessions[blockID] { takeOwnership(of: session) }
        }
    }

    static func selectedTabDidChange(in model: TabsModel) {
        for controller in all where controller.tabsModel === model {
            controller.selectedTabDidChange()
        }
    }

    // MARK: - Block events

    func handle(_ event: RexBlockEvent, seq: Int) {
        guard event.creatorName == nil || event.creatorName == Rex.terminalCreator else { return }
        if event.name == "file_changed" {
            guard let token = event.decode([String:String].self)?["watch"] else { return }
            for tab in tabs.values {
                for pane in tab.splitTree.compactMap({ $0 as? MarkdownPaneView }) where pane.document.block == event.blockID {
                    pane.changed(token)
                }
            }
            return
        }
        guard let view = paneViews[event.blockID] else { return }
        switch event.name {
        case "program_status_changed", "program_status_removed":
            applyOrHoldProgramStatus(event, seq: seq, to: view)
        case "process_changed":
            guard let change = event.decode(RexProcessChanged.self) else { return }
            if let cwd = change.foreground?.cwd, cwd.hasPrefix("/") {
                noteDirectory(cwd, ofBlock: event.blockID)
                refreshTitle(ofTabShowing: event.blockID)
            }
            view.setForegroundProgram(Self.foregroundProgram(of: change.foreground), from: .rex)
            applyOrHoldProgramStatus(event, seq: seq, to: view)
        default:
            // A pane with a live stream reads its title, directory, bell,
            // clipboard and notifications from the stream itself.
            break
        }
    }

    private static func foregroundProgram(of process: RexProcessChanged.Process?) -> ForegroundProgram? {
        process.flatMap { process in
            ForegroundProgram(
                rawName: process.script.map { ($0 as NSString).lastPathComponent } ?? process.name,
                source: .rex
            )
        }
    }

    // MARK: - Program status (OSC 7501)

    /// Reads the block's OSC 7501 records and its foreground program, which
    /// no snapshot carries. The server's events for the block wait until
    /// the answer is in.
    func readProgramStatus(for binding: Ghostty.TerminalView.RexPaneBinding) {
        guard isActive, let channel, block(for: binding)?.creatorName == Rex.terminalCreator else { return }
        let blockID = binding.blockID
        let read = UUID()
        programStatusReads[blockID] = (read, programStatusReads[blockID]?.events ?? [])
        let generation = self.generation
        Task { [weak self] in
            let call = RexBlockCall(sessionId: binding.sessionID, blockId: blockID, args: RexEmptyPayload())
            async let status = channel.request(RexTerminalMethod.programStatus, call, as: RexProgramStatusResult.self)
            async let process = channel.request(RexTerminalMethod.process, call, as: RexProcessResult.self)
            let reply = try? await status
            let processReply = try? await process
            let foreground = processReply?.value.foregroundChain ?? []
            guard let self, self.generation == generation, self.programStatusReads[blockID]?.read == read,
                  let waiting = self.programStatusReads.removeValue(forKey: blockID)?.events,
                  let view = self.paneViews[blockID] else { return }
            // `process_changed` only says what changed after the attach. An
            // event newer than the answer has already set the program.
            if let processReply, !waiting.contains(where: {
                $0.event.name == "process_changed" && $0.seq > processReply.seq
            }) {
                view.setForegroundProgram(Self.foregroundProgram(of: processReply.value.foreground), from: .rex)
            }
            if let reply {
                // The server keeps a quit program's last report until
                // something replaces it; it must not show as running here.
                let kept = reply.value.records.filter { !$0.isOrphaned(foreground: foreground) }
                self.programStatusOwners[blockID] = Dictionary(
                    kept.compactMap { record in record.owner.map { (record.id ?? "", $0.pid) } },
                    uniquingKeysWith: { _, newer in newer })
                view.replaceRexProgramStatus(with: kept)
            }
            // Each event replaces or removes whole records, so replaying in
            // order lands on the server's state.
            let included = reply?.seq ?? Int.min
            for (seq, event) in waiting where seq > included {
                self.applyProgramStatus(event, to: view)
            }
        }
    }

    private func applyOrHoldProgramStatus(_ event: RexBlockEvent, seq: Int, to view: Ghostty.TerminalView) {
        if programStatusReads[event.blockID] != nil {
            programStatusReads[event.blockID]?.events.append((seq, event))
        } else {
            applyProgramStatus(event, to: view)
        }
    }

    private func applyProgramStatus(_ event: RexBlockEvent, to view: Ghostty.TerminalView) {
        let blockID = event.blockID
        switch event.name {
        case "program_status_changed":
            guard let change = event.decode(RexProgramStatusChanged.self) else { return }
            programStatusOwners[blockID, default: [:]][change.id] = change.record.owner?.pid
            view.applyRexProgramStatus(change)
        case "program_status_removed":
            guard let removal = event.decode(RexProgramStatusRemoved.self) else { return }
            for id in removal.ids { programStatusOwners[blockID]?[id] = nil }
            view.removeRexProgramStatus(ids: removal.ids)
        case "process_changed":
            // A program that quit or went to the background leaves its last
            // report behind on the server; this event follows that report.
            guard let chain = event.decode(RexProcessChanged.self)?.foregroundChain, !chain.isEmpty,
                  let owners = programStatusOwners[blockID] else { return }
            let gone = owners.filter { !chain.contains($0.value) }.map(\.key)
            guard !gone.isEmpty else { return }
            for id in gone { programStatusOwners[blockID]?[id] = nil }
            view.removeUnfinishedRexProgramStatus(ids: gone)
        default:
            break
        }
    }
}
