//
//  RexController+Requests.swift
//  rootshell
//
//  What the server asks of this client: perform one of the actions it
//  declared (`rex open`, `rex do`), put an action's question to the user,
//  or make a call on another server for an action this client ran. Every
//  request gets an answer, even one this client cannot carry out. Also the
//  configuration file's key bindings, which the server leaves to the client.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

extension RexController {

    // MARK: - Declaring actions

    /// Tells the server which actions other clients may ask of this one,
    /// and reads back the configuration file's own, with its key bindings.
    func declareClientActions(on channel: RexControlChannel) {
        refreshServerActions(on: channel)
    }

    func refreshServerActions(on channel: RexControlChannel) {
        let generation = self.generation
        Task { [weak self] in
            let request = RexKeymapRequest()
            guard let reply = try? await channel.send("client.keymap", request).value(),
                  let self, self.generation == generation, self.channel === channel else { return }
            let result = RexKeymapResult(raw: reply.value)
            if result.usesRootplexConfig { self.recognizeRootplex() }
            self.serverActions = result.actions.filter { $0.kind == "lua" }
            self.bindableServerActions = Set(result.actions.map(\.name))
            self.keymap = RexKeymap(bindings: result.bindings)
            self.keySequencePane = nil
            if self.keymap.hasWheelBindings { await channel.discoverWheelKeys() }
        }
    }

    // MARK: - Key bindings

    /// Gives the configuration file's bindings the first chance at a key on
    /// its way to the server. True when one took it: the key goes nowhere
    /// else. `beforeShortcuts` is a press this app's own shortcuts have not
    /// seen yet, which would not reach the server by being let through.
    func takeBoundKey(_ key: RexKey, from session: RexPaneSession, beforeShortcuts: Bool = false) -> Bool {
        if key.action == "release" { return boundKeysDown.remove(key.key) != nil }
        let held = boundKeysDown.remove(key.key) != nil
        // A sequence belongs to the pane it was started in.
        if keymap.isWaiting, keySequencePane != session.blockID { keymap.cancel() }
        guard isActive, !keymap.isEmpty, let press = RexKeyPress(key) else { return false }
        func taken() -> Bool {
            if key.key != "unidentified" { boundKeysDown.insert(key.key) }
            return true
        }
        // A bound key held down does not run its action again.
        if key.action == "repeat", held { return taken() }
        let outcome = keymap.press(press, isAvailable: bindingMayRun)
        keySequencePane = keymap.isWaiting ? session.blockID : nil
        switch outcome {
        case .unbound:
            return false
        case .swallowed:
            return taken()
        case .run(let binding, let prefix):
            let (action, args) = RexBoundAction.resolve(binding)
            if action == RexBoundAction.forward {
                // The server's function gets the key as any other key.
                guard beforeShortcuts || !prefix.isEmpty else { return false }
                // Where typing is off the key goes nowhere, as any key would.
                if paneViews[session.blockID]?.isRexInputSuppressed != true {
                    sendKey(key, prefix: prefix, from: session)
                }
            } else if RexClientAction(rawValue: action) != nil || RexLocalPaneAction(rawValue: action) != nil || RexPreviewAction.named(action) != nil {
                let request = RexPerformRequest(
                    callID: "key", action: action, args: args, origin: "key",
                    sessionID: session.sessionID, blockID: session.blockID, requesterName: nil)
                Task { [weak self] in
                    do {
                        _ = try await self?.carryOut(request)
                    } catch {
                        self?.lastActionError = Self.message(for: error)
                    }
                }
            } else {
                runServerAction(action, args: args, origin: "key", from: paneViews[session.blockID])
            }
            return taken()
        }
    }

    /// Whether a scroll with these modifiers belongs to a binding.
    func bindsWheel(_ key: String?, mods: RexKeyStroke.Mods) -> Bool {
        guard isActive, let supported = channel?.supportedWheelKeys else { return false }
        return keymap.bindsWheel(key, mods: mods, supported: supported, isAvailable: bindingMayRun)
    }

    /// Whether a binding's action can run now. One that cannot leaves its
    /// key to the next binding, or to the terminal.
    private func bindingMayRun(_ action: String) -> Bool {
        if RexBoundAction.needsRemoteControl(action) { return Self.acceptsRemoteControl }
        return action == RexBoundAction.forward || RexClientAction(rawValue: action) != nil
            || bindableServerActions.contains(action)
    }

    /// The pane gave up the keyboard: a sequence it started is over, and
    /// none of its keys is held any more.
    func keyboardDidReset(forBlock blockID: String) {
        if keySequencePane == blockID {
            keymap.cancel()
            keySequencePane = nil
        }
        boundKeysDown.removeAll()
    }

    // MARK: - Performing

    /// Programs on the server may act on this app only once the user has
    /// turned Remote Control on.
    static var acceptsRemoteControl: Bool {
        SettingsStore.shared.value(Settings.Multiplexer.rexRemoteControl)
    }

    func perform(_ request: RexPerformRequest) {
        guard let channel else { return }
        guard Self.acceptsRemoteControl else {
            _ = channel.send("client.reply", payload: Self.remoteControlOff(request))
            return
        }
        let generation = self.generation
        // One at a time, in the order asked, each answered with its outcome.
        let previous = performing
        let task = Task { [weak self] in
            _ = await previous?.value
            // The wait may have outlasted the connection or the permission.
            guard let self, self.generation == generation, self.channel === channel else { return }
            guard Self.acceptsRemoteControl else {
                _ = channel.send("client.reply", payload: Self.remoteControlOff(request))
                return
            }
            let reply: Data
            do {
                let result = try await self.carryOut(request)
                reply = RexAnswer.result(callID: request.callID, json: result)
            } catch let failure as RexActionFailure {
                reply = RexAnswer.error(callID: request.callID, code: failure.code, message: failure.message)
            } catch {
                reply = RexAnswer.error(callID: request.callID, code: "internal", message: Self.message(for: error))
            }
            // An answer belongs to the connection that asked.
            guard self.generation == generation else { return }
            _ = channel.send("client.reply", payload: reply)
        }
        performing = task
    }

    private static func remoteControlOff(_ request: RexPerformRequest) -> Data {
        RexAnswer.error(
            callID: request.callID, code: "refused",
            message: "rootshell is not accepting actions. Turn on Remote Control in its Settings under Multiplexers.")
    }

    /// Runs one of this client's actions. Also used for the actions a
    /// server action queues for this client.
    private func carryOut(_ request: RexPerformRequest) async throws -> Data? {
        if let action = RexPreviewAction.named(request.action) {
            // A session-scoped watch follows its pinned pane across window
            // selections. Explicit block targets remain confined to their tab.
            if request.blockID == nil, let session = request.sessionID,
               let raw = request.argument("id", as: String.self), let id = UUID(uuidString: raw) {
                guard let owner = tabs.values.first(where: { tab in
                    tab.rexSessionId == session && tab.splitTree.contains(where: { pane in
                        guard let preview = pane as? MarkdownPaneView else { return false }
                        return preview.uuid == id && preview.document.controller === self && preview.document.session == session
                    })
                }) else { throw RexActionFailure.refused("Specify a matching preview id") }
                return try previewAction(action, request: request, tab: owner, terminal: owner.focusedTerminal)
            }
            let (tab, terminal) = target(sessionID: request.sessionID, blockID: request.blockID)
            guard let tab, request.sessionID != nil || request.blockID != nil || tabsModel?.selectedTabID == tab.id else {
                throw RexActionFailure.refused("Select a rootplex window or specify its session or block")
            }
            return try previewAction(action, request: request, tab: tab, terminal: terminal)
        }
        if let localPane = RexLocalPaneAction(rawValue: request.action) {
            let (tab, _) = target(sessionID: request.sessionID, blockID: request.blockID)
            guard let tab, request.sessionID == nil || tab.rexSessionId == request.sessionID,
                  request.sessionID != nil || request.blockID != nil || tabsModel?.selectedTabID == tab.id else {
                throw RexActionFailure.refused("Select a server window or specify its session or block")
            }
            return try await performLocalPaneAction(localPane, request: request, in: tab)
        }
        guard let action = RexClientAction(rawValue: request.action) else {
            throw RexActionFailure.unsupported("rootshell has no action named \(request.action)")
        }
        try await carryOut(action, request: request)
        return nil
    }

    private func carryOut(_ action: RexClientAction, request: RexPerformRequest) async throws {
        if action == .openURL {
            guard let url = request.argument("url", as: String.self), !url.isEmpty else {
                throw RexActionFailure.refused("client.url.open needs a url")
            }
            try await openFromServer(url, sessionID: request.sessionID, blockID: request.blockID)
            return
        }
        guard isActive, let tabsModel else { throw RexActionFailure.refused("rootshell is not connected") }
        let (tab, pane) = target(sessionID: request.sessionID, blockID: request.blockID)
        func requireTab() throws -> TabModel {
            guard let tab else { throw RexActionFailure.refused("rootshell shows no tab of that session") }
            return tab
        }
        func requirePane() throws -> Ghostty.TerminalView {
            guard let pane else { throw RexActionFailure.refused("rootshell shows no pane of that session") }
            return pane
        }
        guard let channel else { throw RexActionFailure.refused("rootshell is not connected") }
        switch action {
        case .openURL:
            break
        case .newSession:
            try await createAndShowSession(label: nil)
        case .newSessionOnHost:
            showStatusTab()
            choosingSessionHost = true
        case .switchSession:
            showStatusTab()
        case .selectSession:
            guard let id = request.argument("session_id", as: String.self), sessionList.ids.contains(id) else {
                throw RexActionFailure.refused("session.select needs a session_id on this server")
            }
            try await selectSession(id, windowID: request.argument("window_id", as: String.self))
        case .nextSession, .previousSession, .renameSession, .closeSession, .moveTabToNextSession, .moveTabToPreviousSession:
            let tab = try requireTab()
            guard let id = tab.rexSessionId, tab.id == tabsModel.selectedTabID else {
                throw RexActionFailure.refused("Select a tab of this session first")
            }
            switch action {
            case .renameSession, .closeSession:
                showStatusTab()
                if action == .renameSession { renameRequest = id } else { closeRequest = id }
            case .nextSession, .previousSession:
                if let next = sessionList.neighbor(of: id, forward: action == .nextSession, wrap: true) {
                    try await selectSession(next)
                }
            default:
                guard let next = sessionList.neighbor(of: id, forward: action == .moveTabToNextSession, wrap: false) else {
                    throw RexActionFailure.refused("There is no session in that direction")
                }
                try await transferWindow(tab, to: next)
            }
        case .undoClose:
            try await undoClose()
        case .refreshSessions:
            try await readSessions()
        case .collapseSession, .expandSession, .collapseOthers:
            let selected = tabsModel.selectedTab.flatMap { $0.rexGatewayUUID == gatewayUUID ? $0.rexSessionId : nil }
            guard let id = request.argument("session_id", as: String.self) ?? selected, attachedSessionIDs.contains(id) else {
                throw RexActionFailure.refused("Choose an open session on this server")
            }
            setSessionDisclosure(action, sessionID: id)
        case .newTab:
            try await newWindow(near: try requireTab())
        case .closeTab:
            // Without a block named, only the tab showing: the one the tab
            // actions move between. Never a window the user is not looking at.
            let tab = try requireTab()
            if request.blockID == nil, tab.id != tabsModel.selectedTabID {
                throw RexActionFailure.refused("The tab showing in rootshell is not one of this server's")
            }
            guard let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId else { return }
            try await outcome(of: channel.send("session.close_window", channel.closePayload(sessionId: sessionID, windowId: windowID)))
        case .nextTab, .previousTab, .gotoTab:
            // This server's tabs, in the order they show.
            let visible = tabsModel.tabs.filter { tab in
                !tab.isHiddenTmuxWindow && tabs.values.contains { $0 === tab }
            }
            guard !visible.isEmpty else { return }
            let current = visible.firstIndex { $0.id == tabsModel.selectedTabID } ?? 0
            let index: Int
            switch action {
            case .nextTab: index = (current + 1) % visible.count
            case .previousTab: index = (current - 1 + visible.count) % visible.count
            default:
                guard let wanted = request.argument("index", as: Int.self), wanted >= 1, wanted <= visible.count else {
                    throw RexActionFailure.refused("client.tab.goto needs an index from 1 to \(visible.count)")
                }
                index = wanted - 1
            }
            tabsModel.selectedTabID = visible[index].id
            tabsModel.pendingScrollToTabID = visible[index].id
        case .split:
            let pane = try requirePane()
            var direction = request.argument("direction", as: String.self) ?? "auto"
            if direction == "auto" {
                direction = pane.bounds.width > pane.bounds.height ? "right" : "down"
            }
            switch direction {
            case "right": try await split(of: pane, horizontal: true)
            case "left": try await split(of: pane, horizontal: true, before: true)
            case "down": try await split(of: pane, horizontal: false)
            case "up": try await split(of: pane, horizontal: false, before: true)
            default: throw RexActionFailure.refused("pane.split takes direction right, left, down, up or auto")
            }
        case .closePane:
            guard let binding = try requirePane().rexPaneBinding else { return }
            try await outcome(of: channel.send("block.close", channel.closePayload(sessionId: binding.sessionID, blockId: binding.blockID)))
        case .focusPane:
            // Focus moves from the pane the user is in, so only in the tab showing.
            let pane = try requirePane()
            guard let direction = request.argument("direction", as: String.self),
                  ["right", "left", "down", "up"].contains(direction) else {
                throw RexActionFailure.refused("pane.focus takes direction right, left, down or up")
            }
            guard pane.containingTabID == tabsModel.selectedTabID else {
                throw RexActionFailure.refused("The tab showing in rootshell does not hold that pane")
            }
            NotificationCenter.default.post(name: .navigateSplit, object: pane, userInfo: ["direction": direction])
        case .zoomPane:
            guard let binding = try requirePane().rexPaneBinding else { return }
            try await outcome(of: channel.send("session.zoom_block", RexZoomBlock(
                sessionId: binding.sessionID, blockId: binding.blockID, zoom: nil)))
        case .floatPane:
            try await float(try requirePane())
        case .newFloatingPane:
            try await newFloatingPane(in: try requireTab())
        case .minimizeFloating:
            try await toggleMinimized(in: try requireTab(), from: pane)
        case .minimizeAllFloating:
            try await toggleAllMinimized(in: try requireTab())
        case .increaseFontSize, .decreaseFontSize:
            try requirePane().stepFontSize(larger: action == .increaseFontSize)
        case .resetFontSize:
            try requirePane().resetPaneFontSize()
        }
    }

    /// The tab and pane a request is about: its block when it names one,
    /// else the selected tab when it is this connection's. A block that is
    /// not here (closed meanwhile, or in a session not shown) is nothing:
    /// falling back to the focused pane could act on the wrong one.
    private func target(sessionID: String?, blockID: String?) -> (TabModel?, Ghostty.TerminalView?) {
        if let blockID {
            guard let view = paneViews[blockID] else { return (nil, nil) }
            return (tabs.values.first { $0.id == view.containingTabID }, view)
        }
        let selected = tabsModel?.selectedTabID.flatMap { id in tabs.values.first { $0.id == id } }
        let tab = selected.flatMap { sessionID == nil || $0.rexSessionId == sessionID ? $0 : nil }
            ?? sessionID.flatMap { views[$0]?.activeWindowId }.flatMap { tabs[$0] }
            ?? (sessionID == nil ? tabs.values.first : nil)
        return (tab, tab?.focusedTerminal ?? tab?.splitTree.terminalLeaves.first)
    }

    // MARK: - Prompts

    func showPrompt(callID: String, action: String?, prompt: RexPrompt, timeoutMs: Int) {
        guard let channel else { return }
        let generation = self.generation
        let title = action.flatMap { name in serverActions.first { $0.name == name }?.title } ?? action
        // The server stops waiting then, measured from when it sent the event.
        let deadline = Date().addingTimeInterval(Double(max(timeoutMs, 0)) / 1000)
        let shown = prompts.show(callID: callID, asker: title, prompt: prompt, deadline: deadline) { [weak self] answer in
            guard self?.generation == generation else { return }
            _ = channel.send("client.reply", payload: RexAnswer.result(callID: callID, object: answer))
        }
        if !shown {
            // Only this client leaves the prompt; others keep showing it.
            _ = channel.send("client.reply", payload: RexAnswer.error(
                callID: callID, code: "not_supported", message: "rootshell cannot show this prompt now"))
        }
    }

    /// A window of this connection to present over.
    var presentationWindow: UIWindow? {
        if let selected = tabsModel?.selectedTabID,
           let window = paneViews.values.first(where: { $0.containingTabID == selected && $0.window != nil })?.window {
            return window
        }
        return paneViews.values.first(where: { $0.window != nil })?.window ?? gatewayTerminal?.window
    }

    // MARK: - Calls on other servers

    /// Makes a call an action asked for on another server this client is
    /// connected to, and passes its outcome back unchanged.
    func relay(_ call: RexCallRequest) {
        guard let channel else { return }
        let generation = self.generation
        // Only a server granted to an action still running here.
        let target = relayGrants[call.server].flatMap { gateway in
            Self.all.first { $0.gatewayUUID == gateway && $0.isActive }
        }
        Task { [weak self] in
            let reply: Data
            if let other = target?.channel {
                do {
                    let answer = try await other.send(call.method, payload: call.args).value()
                    reply = RexAnswer.result(callID: call.callID, json: answer.value)
                } catch let remote as RexRemoteError {
                    reply = RexAnswer.error(callID: call.callID, code: remote.code, message: remote.message)
                } catch {
                    reply = RexAnswer.error(callID: call.callID, code: "internal", message: Self.message(for: error))
                }
            } else {
                reply = RexAnswer.error(callID: call.callID, code: "not_found",
                                       message: "rootshell is no longer connected to that server")
            }
            guard self?.generation == generation else { return }
            _ = channel.send("client.reply", payload: reply)
        }
    }

    // MARK: - Running the server's actions

    /// Runs one of the configuration file's actions on the pane the user is
    /// in. The other Rex servers this app is connected to go along, so the
    /// action can reach them.
    func runServerAction(_ name: String, from tab: TabModel?) {
        runServerAction(name, args: nil, origin: "palette",
                        from: tab?.focusedTerminal ?? tab?.splitTree.terminalLeaves.first, tab: tab)
    }

    /// As above, for the pane a key was typed in, with its binding's arguments.
    func runServerAction(_ name: String, args: Data?, origin: String, from pane: Ghostty.TerminalView?, tab: TabModel? = nil) {
        guard isActive, let channel else { return }
        let binding = pane?.rexPaneBinding
        var used: Set<String> = []
        var grants: [String: UUID] = [:]
        // A key binding is the server's configuration acting: without
        // Remote Control its action is lent no other server.
        let bound = origin == "key"
        let lendsServers = !bound || Self.acceptsRemoteControl
        let servers: [RexRunAction.Server] = Self.all
            .filter { lendsServers && $0 !== self && $0.isActive }
            .sorted { $0.serverName < $1.serverName }
            .map { other in
                var name = other.serverName.isEmpty ? "server" : other.serverName
                var suffix = 2
                while !used.insert(name).inserted {
                    name = "\(other.serverName) \(suffix)"
                    suffix += 1
                }
                // A fresh id for this run only: the server cannot reach
                // the other one with it once the action is over.
                let id = UUID().uuidString
                grants[id] = other.gatewayUUID
                return RexRunAction.Server(name: name, id: id)
            }
        relayGrants.merge(grants) { $1 }
        let request = RexRunAction(
            action: name,
            origin: origin,
            sessionId: binding?.sessionID ?? tab?.rexSessionId,
            blockId: binding?.blockID,
            servers: servers.isEmpty ? nil : servers
        )
        let generation = self.generation
        Task { [weak self] in
            do {
                // The server ends an action after 30 seconds; the call
                // ends with the connection at the latest.
                let reply = try await channel.send("client.action", payload: request.payload(args: args)).value()
                guard let self else { return }
                for id in grants.keys { self.relayGrants.removeValue(forKey: id) }
                guard self.generation == generation else { return }
                for item in RexRunActionResult(raw: reply.value)
                    .queued(sessionID: request.sessionId, blockID: request.blockId) {
                    guard self.generation == generation else { return }
                    // An action this client does not know is skipped.
                    guard RexClientAction(rawValue: item.action) != nil || RexLocalPaneAction(rawValue: item.action) != nil || RexPreviewAction.named(item.action) != nil else { continue }
                    // What a binding may not do, its action may not queue either.
                    if bound, !self.bindingMayRun(item.action) { continue }
                    _ = try await self.carryOut(item)
                }
            } catch {
                for id in grants.keys { self?.relayGrants.removeValue(forKey: id) }
                self?.lastActionError = Self.message(for: error)
            }
        }
    }

    nonisolated static func message(for error: Error) -> String {
        if let described = (error as? LocalizedError)?.errorDescription { return described }
        return (error as NSError).localizedDescription
    }
}
