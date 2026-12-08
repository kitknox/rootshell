//
//  RexController+Floating.swift
//  rootshell
//
//  Floating layers: panes that sit over a window's layout. Creating,
//  floating, docking, minimizing, raising, moving and closing them are all
//  requests; the tab changes when the server's next view says so.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

extension RexController {

    /// A pane this client asked to focus, applied when the view has it.
    enum RequestedFocus: Equatable {
        case block(String)
        /// The pane the server focuses in this layer.
        case layer(String)
    }

    /// A floating layer, as the menus list it.
    struct FloatingLayerSummary: Identifiable {
        let id: String
        let title: String
        let isMinimized: Bool
    }

    private func window(of tab: TabModel) -> RexWindow? {
        guard let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId else { return nil }
        return views[sessionID]?.windows.first { $0.windowId == windowID }
    }

    /// The floating layers of `tab`'s window, back to front.
    func floatingLayers(of tab: TabModel) -> [FloatingLayerSummary] {
        guard let window = window(of: tab) else { return [] }
        return window.floatingLayers.map {
            FloatingLayerSummary(id: $0.layerId, title: title(of: $0), isMinimized: $0.isMinimized)
        }
    }

    /// A layer's name: its pane's, as a tab would show it, else its block's label.
    func title(of layer: RexLayer) -> String {
        let pane = layer.blocks.lazy.compactMap { self.paneViews[$0.blockId] }.first
        return pane.flatMap { displayTitle(of: $0) }
            ?? layer.blocks.lazy.compactMap { $0.label }.first { !$0.isEmpty }
            ?? String(localized: "Floating Pane", comment: "Rex: title of a floating pane with no title")
    }

    /// A layer's logo, as its pane's tab would show it.
    func mark(of layer: RexLayer) -> BrandMark? {
        guard let pane = layer.blocks.lazy.compactMap({ self.paneViews[$0.blockId] }).first else { return nil }
        let store = SettingsStore.shared
        return AgentBrandMark.logoMark(
            agentID: pane.presentation.detectedAgentRow?.agentID, presentation: pane.presentation,
            agentMarks: store.value(Settings.CodingAgents.attentionBadges),
            programIcons: store.value(Settings.Tabs.programIcons))
    }

    /// The floating layer `view`'s block is in; nil when it is in the layout.
    func floatingLayer(of view: Ghostty.TerminalView) -> String? {
        guard let binding = view.rexPaneBinding, let session = views[binding.sessionID] else { return nil }
        for window in session.windows {
            if let layer = window.floatingLayers.first(where: { $0.blocks.contains { $0.blockId == binding.blockID } }) {
                return layer.layerId
            }
        }
        return nil
    }

    /// Whether `view` may float. The layout must keep another pane: the
    /// server has no way to put one back into an emptied layout.
    func canFloat(_ view: Ghostty.TerminalView) -> Bool {
        guard floatingLayer(of: view) == nil, let tab = tab(of: view) else { return false }
        return (window(of: tab)?.tiledLayer?.blocks.count ?? 0) > 1
    }

    func frontFloatingLayer(of tab: TabModel) -> String? {
        window(of: tab)?.floatingLayers.last { !$0.isMinimized }?.layerId
    }

    // MARK: - Requests

    /// Opens a shell in a new floating layer over `tab`'s window.
    func requestNewFloatingPane(in tab: TabModel) {
        reportFailure { try await $0.newFloatingPane(in: tab) }
    }

    func newFloatingPane(in tab: TabModel) async throws {
        guard isActive, let channel, let sessionID = tab.rexSessionId, let windowID = tab.rexWindowId else {
            throw RexActionFailure.refused("rootshell is not connected")
        }
        let pane = tab.focusedTerminal
        // Each new one a little lower and to the right, so none hides another.
        let step = Double(min(window(of: tab)?.floatingLayers.count ?? 0, 5)) * 0.03
        let bounds = [0.15 + step, 0.12 + step, 0.6, 0.6]
        var directory: String?
        if let binding = pane?.rexPaneBinding {
            directory = await refreshWorkingDirectory(for: binding) ?? pane?.rexWorkingDirectory
        }
        let response = channel.send("session.new_layer", RexNewLayer(
            sessionId: sessionID, windowId: windowID, bounds: bounds, layout: .shell(cwd: directory)))
        try await outcome(of: response)
        // The new pane takes the keyboard once the server's view has it,
        // which may already be applied.
        if let created = try? await response.decoded(RexNewWindowResult.self).value.blockIds?.first {
            requestedFocus = .block(created)
            if !focusRequestedBlockIfShown() { try? await showCurrentView(sessionID) }
        }
    }

    /// Floats a block of the layout, or puts a floating one back into it
    /// beside the layout's focused block.
    func requestFloat(_ view: Ghostty.TerminalView) {
        reportFailure { try await $0.float(view) }
    }

    func float(_ view: Ghostty.TerminalView) async throws {
        guard isActive, let channel, let binding = view.rexPaneBinding else {
            throw RexActionFailure.refused("rootshell is not connected")
        }
        guard floatingLayer(of: view) != nil else {
            guard canFloat(view) else {
                throw RexActionFailure.refused(String(
                    localized: "The last pane in the layout can't float",
                    comment: "Rex: floating the only pane left in a tab's layout"))
            }
            try await outcome(of: channel.send("session.float_block", RexFloatBlock(
                sessionId: binding.sessionID, blockId: binding.blockID, bounds: [0.15, 0.12, 0.7, 0.7])))
            return
        }
        let tab = tabs.values.first { $0.id == view.containingTabID }
        let tiled = tab.flatMap { window(of: $0)?.tiledLayer }
        let anchor = tab.flatMap { window(of: $0)?.focusedBlockId }.flatMap { focused in
            tiled?.blocks.contains { $0.blockId == focused } == true ? focused : nil
        } ?? tiled?.layout?.blockIDs.last
        guard let anchor else {
            throw RexActionFailure.refused(String(
                localized: "This tab has no layout to put the pane back into",
                comment: "Rex: docking a floating pane in a window whose layout is empty"))
        }
        try await outcome(of: channel.send("session.move_block", RexMoveBlock(
            sessionId: binding.sessionID, blockId: binding.blockID, anchorBlockId: anchor,
            direction: "horizontal", side: "after")))
    }

    func requestLayerState(_ layerID: String, in tab: TabModel, minimized: Bool) {
        guard let sessionID = tab.rexSessionId else { return }
        requestLayerState(layerID, sessionID: sessionID, minimized: minimized)
    }

    /// Minimizes a layer, or shows it again in front with its pane focused.
    func requestLayerState(_ layerID: String, sessionID: String, minimized: Bool) {
        reportFailure { try await $0.setLayerState(layerID, sessionID: sessionID, minimized: minimized) }
    }

    func setLayerState(_ layerID: String, sessionID: String, minimized: Bool) async throws {
        guard isActive, let channel else { throw RexActionFailure.refused("rootshell is not connected") }
        // A layer shown again takes the keyboard with the pane the server focuses.
        if !minimized { requestedFocus = .layer(layerID) }
        try await outcome(of: channel.send("session.set_layer_state", RexLayerState(
            sessionId: sessionID, layerId: layerID, state: minimized ? "minimized" : "normal",
            focus: minimized ? nil : true)))
    }

    func requestMinimizeAllFloating(in tab: TabModel) {
        reportFailure { try await $0.minimizeAllFloating(in: tab) }
    }

    func minimizeAllFloating(in tab: TabModel) async throws {
        guard let sessionID = tab.rexSessionId else { throw RexActionFailure.refused("rootshell shows no such tab") }
        for layer in floatingLayers(of: tab) where !layer.isMinimized {
            try await setLayerState(layer.id, sessionID: sessionID, minimized: true)
        }
    }

    func requestShowAllFloating(in tab: TabModel) {
        reportFailure { try await $0.showAllFloating(in: tab) }
    }

    /// Brings back every minimized layer; the last one shown takes focus.
    func showAllFloating(in tab: TabModel) async throws {
        guard let sessionID = tab.rexSessionId else { throw RexActionFailure.refused("rootshell shows no such tab") }
        for layer in floatingLayers(of: tab) where layer.isMinimized {
            try await setLayerState(layer.id, sessionID: sessionID, minimized: false)
        }
    }

    func requestToggleMinimized(in tab: TabModel, from view: Ghostty.TerminalView?) {
        reportFailure { try await $0.toggleMinimized(in: tab, from: view) }
    }

    /// Minimizes the floating pane `view` is in; from the layout, shows the
    /// top minimized pane again, else minimizes the front one.
    func toggleMinimized(in tab: TabModel, from view: Ghostty.TerminalView?) async throws {
        guard let sessionID = tab.rexSessionId else { throw RexActionFailure.refused("rootshell shows no such tab") }
        if let own = view.flatMap({ floatingLayer(of: $0) }) {
            try await setLayerState(own, sessionID: sessionID, minimized: true)
        } else if let hidden = floatingLayers(of: tab).last(where: \.isMinimized) {
            try await setLayerState(hidden.id, sessionID: sessionID, minimized: false)
        } else if let front = frontFloatingLayer(of: tab) {
            try await setLayerState(front, sessionID: sessionID, minimized: true)
        }
    }

    func requestToggleAllMinimized(in tab: TabModel) {
        reportFailure { try await $0.toggleAllMinimized(in: tab) }
    }

    /// Minimizes every shown floating pane, or shows them all when none is.
    func toggleAllMinimized(in tab: TabModel) async throws {
        if floatingLayers(of: tab).contains(where: { !$0.isMinimized }) {
            try await minimizeAllFloating(in: tab)
        } else {
            try await showAllFloating(in: tab)
        }
    }

    /// The tab `view` is showing in.
    func tab(of view: Ghostty.TerminalView) -> TabModel? {
        tabs.values.first { $0.id == view.containingTabID }
    }

    func requestRaiseLayer(_ layerID: String, sessionID: String) {
        guard isActive, let channel else { return }
        _ = channel.send("session.raise_layer", RexLayerRef(sessionId: sessionID, layerId: layerID))
    }

    func requestCloseLayer(_ layerID: String, sessionID: String) {
        guard isActive, let channel else { return }
        reportFailure(of: channel.send("session.close_layer", RexLayerRef(sessionId: sessionID, layerId: layerID)))
    }

    /// Moves or resizes a layer. `completion` hears whether the server took it.
    func requestMoveLayer(_ layerID: String, sessionID: String, bounds: [Double], completion: @escaping (Bool) -> Void) {
        guard isActive, let channel, bounds.count == 4 else {
            completion(false)
            return
        }
        // The server refuses bounds that leave the window, by a hair or not.
        let width = min(max(bounds[2], 0.01), 1)
        let height = min(max(bounds[3], 0.01), 1)
        let fitted = [min(max(bounds[0], 0), 1 - width), min(max(bounds[1], 0), 1 - height), width, height]
        let response = channel.send("session.resize_layer", RexResizeLayer(
            sessionId: sessionID, layerId: layerID, bounds: fitted))
        Task { [weak self] in
            do {
                _ = try await response.value()
                completion(true)
            } catch {
                self?.lastActionError = Self.message(for: error)
                completion(false)
            }
        }
    }

    /// Focuses the requested block now if a view already showed it.
    @discardableResult
    func focusRequestedBlockIfShown() -> Bool {
        guard case .block(let blockID) = requestedFocus, let view = paneViews[blockID],
              let tab = tabs.values.first(where: { $0.id == view.containingTabID }),
              tab.splitTree.contains(view) else { return false }
        requestedFocus = nil
        focusPane(view, in: tab)
        return true
    }

    /// A pane the user turns to comes to the front of the floating layers.
    func raiseIfFloating(_ view: Ghostty.TerminalView) {
        guard let binding = view.rexPaneBinding, let layerID = floatingLayer(of: view),
              let tab = tabs.values.first(where: { $0.id == view.containingTabID }),
              frontFloatingLayer(of: tab) != layerID else { return }
        requestRaiseLayer(layerID, sessionID: binding.sessionID)
    }

    private func reportFailure(_ work: @escaping (RexController) async throws -> Void) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await work(self)
            } catch {
                self.lastActionError = Self.message(for: error)
            }
        }
    }

    private func reportFailure(of response: RexPendingResponse) {
        Task { [weak self] in
            do {
                _ = try await response.value()
            } catch {
                self?.lastActionError = Self.message(for: error)
            }
        }
    }
}

/// Requests a floating group's card makes through one of its panes.
extension Ghostty.TerminalView {
    func requestRexLayerState(_ layerID: String, minimized: Bool) {
        guard let binding = rexPaneBinding else { return }
        RexController.controller(for: self)?.requestLayerState(layerID, sessionID: binding.sessionID, minimized: minimized)
    }

    func requestRexCloseLayer(_ layerID: String) {
        guard let binding = rexPaneBinding else { return }
        RexController.controller(for: self)?.requestCloseLayer(layerID, sessionID: binding.sessionID)
    }

    func requestRexRaiseLayer(_ layerID: String) {
        guard let binding = rexPaneBinding,
              let controller = RexController.controller(for: self),
              let tab = controller.tabs.values.first(where: { $0.id == containingTabID }),
              controller.frontFloatingLayer(of: tab) != layerID else { return }
        controller.requestRaiseLayer(layerID, sessionID: binding.sessionID)
    }

    func requestRexMoveLayer(_ layerID: String, bounds: [Double], completion: @escaping (Bool) -> Void) {
        guard let binding = rexPaneBinding, let controller = RexController.controller(for: self) else {
            completion(false)
            return
        }
        controller.requestMoveLayer(layerID, sessionID: binding.sessionID, bounds: bounds, completion: completion)
    }
}
