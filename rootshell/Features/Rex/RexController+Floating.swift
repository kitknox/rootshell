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

import CoreGraphics
import Foundation
import UIKit

extension RexController {

    /// A pane this client asked to focus, applied when the view has it.
    enum RequestedFocus: Equatable {
        case block(String)
        /// The pane the server focuses in this layer.
        case layer(String)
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
            ?? layer.fallbackPaneLabel
            ?? FloatingPanes.untitled
    }

    /// A layer's logo, as its pane's tab would show it.
    func mark(of layer: RexLayer) -> BrandMark? {
        layer.blocks.lazy.compactMap { self.paneViews[$0.blockId] }.first.flatMap(FloatingPanes.mark(of:))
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
        let sourceHost = pane?.rexPaneBinding?.host
        let frame = FloatingPanes.cascadedFrame(after: window(of: tab)?.floatingLayers.count ?? 0, size: 0.6)
        let bounds = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        var directory: String?
        if let binding = pane?.rexPaneBinding {
            directory = await refreshWorkingDirectory(for: binding) ?? pane?.rexWorkingDirectory
        }
        let response = channel.send("session.new_layer", RexNewLayer(
            sessionId: sessionID, windowId: windowID, bounds: bounds, layout: .shell(cwd: directory, host: sourceHost)))
        try await focusNewPane(from: response, in: sessionID)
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
                sessionId: binding.sessionID, blockId: binding.blockID, bounds: RexFloatBlock.defaultBounds)))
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

    func requestLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool) {
        reportFailure { try await $0.setLayerStates(layerIDs, in: tab, minimized: minimized) }
    }

    /// One at a time, so the last layer shown is the one focused.
    func setLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool) async throws {
        guard let sessionID = tab.rexSessionId else { throw RexActionFailure.refused("rootshell shows no such tab") }
        for layerID in layerIDs {
            try await setLayerState(layerID, sessionID: sessionID, minimized: minimized)
        }
    }

    /// Minimizes a layer, or shows it again in front with its pane focused.
    func setLayerState(_ layerID: String, sessionID: String, minimized: Bool) async throws {
        guard isActive, let channel else { throw RexActionFailure.refused("rootshell is not connected") }
        // A layer shown again takes the keyboard with the pane the server focuses.
        if !minimized { requestedFocus = .layer(layerID) }
        try await outcome(of: channel.send("session.set_layer_state", RexLayerState(
            sessionId: sessionID, layerId: layerID, state: minimized ? "minimized" : "normal",
            focus: minimized ? nil : true)))
    }

    func toggleMinimized(in tab: TabModel, from view: Ghostty.TerminalView?) async throws {
        guard let toggle = minimizeToggle(in: tab, from: view) else { return }
        try await setLayerStates([toggle.id], in: tab, minimized: toggle.minimized)
    }

    func toggleAllMinimized(in tab: TabModel) async throws {
        let toggle = allMinimizedToggle(in: tab)
        try await setLayerStates(toggle.ids, in: tab, minimized: toggle.minimized)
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

extension RexController: FloatingPaneController {
    var supportsMinimizingFloatingPanes: Bool { true }

    func requestRaiseLayer(_ layerID: String, in tab: TabModel) {
        guard let sessionID = tab.rexSessionId, frontFloatingLayer(of: tab) != layerID else { return }
        requestRaiseLayer(layerID, sessionID: sessionID)
    }

    func requestCloseLayer(_ layerID: String, in tab: TabModel) {
        guard let sessionID = tab.rexSessionId else { return }
        requestCloseLayer(layerID, sessionID: sessionID)
    }

    /// The server places a layer by fractions of the window.
    func cardFrame(for layer: SplitTree<SplitPaneView>.Floating, in tab: TabModel, bounds: CGRect) -> CGRect {
        if let aspect = layer.simulatorAspect, case .leaf(let pane) = layer.node,
           let terminal = pane.asTerminal, let metrics = terminal.surfaceSize,
           let frame = RexGridPolicy.simulatorFrame(
               aspect: aspect, bounds: bounds, chrome: terminal.herdrLayoutChrome,
               rowHeight: CGFloat(metrics.cell_height_px) / max(1, terminal.contentScaleFactor),
               header: FloatingPaneHeaderModel.height, minimum: FloatingPaneLayerView.minimumSize) {
            return frame
        }
        return SplitTreeHostingView.floatingFrame(layer.frame, in: bounds)
    }

    func requestMoveLayer(_ layerID: String, in tab: TabModel, from start: CGRect, to cardFrame: CGRect,
                          bounds: CGRect, completion: @escaping (Bool) -> Void) {
        guard let sessionID = tab.rexSessionId, bounds.width > 0, bounds.height > 0 else {
            completion(false)
            return
        }
        let fractions = [
            Double((cardFrame.minX - bounds.minX) / bounds.width), Double((cardFrame.minY - bounds.minY) / bounds.height),
            Double(cardFrame.width / bounds.width), Double(cardFrame.height / bounds.height),
        ]
        requestMoveLayer(layerID, sessionID: sessionID, bounds: fractions) { [weak self, weak tab] accepted in
            defer { completion(accepted) }
            // Only an accepted resize chooses this client's grid. Recheck
            // the layer because the tab can change while awaiting the reply.
            guard accepted, start.size != cardFrame.size, let self, let tab, tab.rexSessionId == sessionID,
                  let layer = self.window(of: tab)?.floatingLayers.first(where: { $0.layerId == layerID }) else { return }
            for block in layer.blocks {
                if let session = self.paneSessions[block.blockId], session.sessionID == sessionID {
                    self.takeOwnership(of: session)
                }
            }
        }
    }
}
