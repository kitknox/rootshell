//
//  RexController+Requests.swift
//  rootshell
//
//  What the server asks of this client: perform one of the actions it
//  declared (`rex open`, `rex do`), put an action's question to the user,
//  or make a call on another server for an action this client ran. Every
//  request gets an answer, even one this client cannot carry out.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

extension RexController {

    // MARK: - Declaring actions

    /// Tells the server which actions other clients may ask of this one,
    /// and reads back the configuration file's own.
    func declareClientActions(on channel: RexControlChannel) {
        refreshServerActions(on: channel)
    }

    func refreshServerActions(on channel: RexControlChannel) {
        let generation = self.generation
        Task { [weak self] in
            let request = RexKeymapRequest()
            guard let reply = try? await channel.request("client.keymap", request, as: RexKeymapResult.self),
                  let self, self.generation == generation else { return }
            self.serverActions = (reply.value.actions ?? []).filter { $0.kind == "lua" }
        }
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
        if let localPane = RexLocalPaneAction(rawValue: request.action) {
            let (tab, _) = target(sessionID: request.sessionID, blockID: request.blockID)
            guard let tab, request.sessionID == nil || tab.rexSessionId == request.sessionID,
                  request.sessionID != nil || request.blockID != nil || tabsModel?.selectedTabID == tab.id else {
                throw RexActionFailure.refused("Select a Rex window or specify its session or block")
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
            try await outcome(of: channel.send("session.close_window", RexCloseWindow(sessionId: sessionID, windowId: windowID)))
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
            try await outcome(of: channel.send("block.close", RexCloseBlock(sessionId: binding.sessionID, blockId: binding.blockID)))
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
        guard isActive, let channel else { return }
        let binding = (tab?.focusedTerminal ?? tab?.splitTree.terminalLeaves.first)?.rexPaneBinding
        var used: Set<String> = []
        var grants: [String: UUID] = [:]
        let servers: [RexRunAction.Server] = Self.all
            .filter { $0 !== self && $0.isActive }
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
            sessionId: binding?.sessionID ?? tab?.rexSessionId,
            blockId: binding?.blockID,
            servers: servers.isEmpty ? nil : servers
        )
        let generation = self.generation
        Task { [weak self] in
            do {
                // The server ends an action after 30 seconds; the call
                // ends with the connection at the latest.
                let reply = try await channel.send("client.action", request).value()
                guard let self else { return }
                for id in grants.keys { self.relayGrants.removeValue(forKey: id) }
                guard self.generation == generation else { return }
                for item in RexRunActionResult(raw: reply.value)
                    .queued(sessionID: request.sessionId, blockID: request.blockId) {
                    guard self.generation == generation else { return }
                    // An action this client does not know is skipped.
                    guard RexClientAction(rawValue: item.action) != nil || RexLocalPaneAction(rawValue: item.action) != nil else { continue }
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
