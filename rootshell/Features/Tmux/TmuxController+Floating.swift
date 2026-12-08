//
//  TmuxController+Floating.swift
//  rootshell
//
//  Floating panes of a tmux 3.8 window: panes over the layout that tmux
//  places in window cells. Opening, floating, docking, raising, moving,
//  resizing and closing them are tmux commands; the tab changes when tmux's
//  next layout says so. tmux 3.8 has no way to hide a floating pane, so a
//  minimized one carries a pane option of ours, which every rootshell
//  client hides it by; other clients still show it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

extension TmuxController: FloatingPaneController {

    /// tmux sends JSON layouts from 3.8, the release whose floating pane
    /// commands everything below uses.
    func supportsFloatingPanes(in tab: TabModel) -> Bool {
        guard let windowId = tab.tmuxWindowId else { return false }
        return windowLayout(windowId: windowId)?.supportsFloating == true
    }

    func floatingLayers(of tab: TabModel) -> [FloatingLayerSummary] {
        guard let windowId = tab.tmuxWindowId, let layout = windowLayout(windowId: windowId) else { return [] }
        return layout.floating.map { pane in
            FloatingLayerSummary(
                id: Self.floatingLayerID(pane.paneId),
                title: paneView(paneId: pane.paneId).flatMap { displayTitle(of: $0) } ?? FloatingPanes.untitled,
                isMinimized: isMinimized(pane.paneId, in: layout))
        }
    }

    func floatingLayer(of view: Ghostty.TerminalView) -> String? {
        guard let pane = floatingPane(of: view) else { return nil }
        return Self.floatingLayerID(pane.paneId)
    }

    /// tmux floats any tiled pane, the last one too, but not while the
    /// window is zoomed.
    func canFloat(_ view: Ghostty.TerminalView) -> Bool {
        guard let binding = view.tmuxPaneBinding, let layout = windowLayout(windowId: binding.windowId),
              layout.supportsFloating, layout.tiled?.paneIDs.contains(binding.paneId) == true else { return false }
        return !isWindowZoomed(windowId: binding.windowId)
    }

    func displayTitle(of view: Ghostty.TerminalView) -> String? {
        let title = view.presentation.title
        return title.isEmpty ? nil : title
    }

    // MARK: - Requests

    /// A new floating pane takes the keyboard, as a new split does.
    func requestNewFloatingPane(in tab: TabModel) {
        guard let windowId = tab.tmuxWindowId,
              let pane = (tab.focusedTerminal ?? tab.splitTree.terminalLeaves.first)?.tmuxPaneBinding else { return }
        noteSplitRequest(windowId: windowId)
        runFloatingCommands(["new-pane -t %\(pane.paneId)"])
    }

    /// Docking puts a pane back where it last was in the layout.
    func requestFloat(_ view: Ghostty.TerminalView) {
        guard let binding = view.tmuxPaneBinding else { return }
        if floatingPane(of: view) != nil {
            runFloatingCommands(["join-pane -s %\(binding.paneId) -t %\(binding.paneId)"])
        } else if canFloat(view) {
            runFloatingCommands(["break-pane -W -s %\(binding.paneId)"])
        }
    }

    func requestRaiseLayer(_ layerID: String, in tab: TabModel) {
        guard let paneId = Self.paneId(ofFloatingLayer: layerID), frontFloatingLayer(of: tab) != layerID else { return }
        runFloatingCommands(["move-pane -t %\(paneId) -P front"])
    }

    func requestCloseLayer(_ layerID: String, in tab: TabModel) {
        guard let paneId = Self.paneId(ofFloatingLayer: layerID) else { return }
        runFloatingCommands(["kill-pane -t %\(paneId)"])
    }

    // MARK: - Minimizing

    /// The pane option GhosttyKit's layout subscription reports
    /// (`control.minimized_option`).
    nonisolated static let minimizedOption = "@rootshell-minimized"

    var supportsMinimizingFloatingPanes: Bool { true }

    /// Shown again in order, so the last one ends up in front with the
    /// keyboard. A minimized pane that had the keyboard hands it to the
    /// front pane still shown, else to the layout.
    func requestLayerStates(_ layerIDs: [String], in tab: TabModel, minimized: Bool) {
        guard let windowId = tab.tmuxWindowId, let layout = windowLayout(windowId: windowId) else { return }
        let paneIds = layerIDs.compactMap(Self.paneId(ofFloatingLayer:)).filter { id in
            layout.floating.contains { $0.paneId == id }
        }
        guard !paneIds.isEmpty else { return }
        var commands = paneIds.map {
            minimized ? "set-option -p -t %\($0) \(Self.minimizedOption) 1"
                : "set-option -pu -t %\($0) \(Self.minimizedOption)"
        }
        let zoomed = isWindowZoomed(windowId: windowId)
        if !minimized {
            // A float hidden behind the zoom has no place to be raised to
            // until the zoom ends, as selecting it in tmux would end it.
            let hidden = zoomed && layout.floating.contains { paneIds.contains($0.paneId) && !$0.aboveZoom }
            if hidden { commands.append("resize-pane -Z -t %\(paneIds[0])") }
            commands += paneIds.map { "move-pane -t %\($0) -P front" }
            commands.append("select-pane -t %\(paneIds[paneIds.count - 1])")
        } else if let focused = tab.focusedTerminal?.tmuxPaneBinding?.paneId, paneIds.contains(focused) {
            // Only to a pane on screen: selecting one the zoom hides ends it.
            let shown = layout.floating.last {
                !paneIds.contains($0.paneId) && !isMinimized($0.paneId, in: layout) && (!zoomed || $0.aboveZoom)
            }
            let zoomTarget = tab.splitTree.floating.first(where: \.fillsWindow)?.node ?? tab.splitTree.zoomed
            let layoutPane = (zoomTarget ?? tab.splitTree.root)?.leaves().first?.asTerminal
            if let next = shown?.paneId ?? layoutPane?.tmuxPaneBinding?.paneId {
                commands.append("select-pane -t %\(next)")
            }
        }
        setPendingMinimized(minimized, paneIds: paneIds, windowId: windowId)
        runFloatingCommands(commands) { [weak self] taken in
            if !taken { self?.setPendingMinimized(nil, paneIds: paneIds, windowId: windowId) }
        }
    }

    /// A pane the user turns to comes to the front, as a click does in tmux.
    func raiseIfFloating(windowId: Int, paneId: Int) {
        guard let tab = windowTab(windowId: windowId),
              windowLayout(windowId: windowId)?.floating.contains(where: { $0.paneId == paneId }) == true else { return }
        requestRaiseLayer(Self.floatingLayerID(paneId), in: tab)
    }

    // MARK: - Geometry

    /// The pane's cells at the same cell size as the layout's, under its
    /// header, so tmux's grid fits the card exactly.
    func cardFrame(for layer: SplitTree<SplitPaneView>.Floating, in tab: TabModel, bounds: CGRect) -> CGRect {
        let fallback = SplitTreeHostingView.floatingFrame(layer.frame, in: bounds)
        guard !layer.fillsWindow, let (pane, metrics) = floatingGeometry(layerID: layer.id, in: tab) else { return fallback }
        let content = CGRect(
            x: bounds.minX + CGFloat(pane.x) * metrics.cellW,
            y: bounds.minY + CGFloat(pane.y) * metrics.cellH,
            width: CGFloat(pane.width) * metrics.cellW + metrics.padX * 2,
            height: CGFloat(pane.height) * metrics.cellH + metrics.padY * 2)
        return SplitTreeHostingView.clamped(FloatingPaneLayerView.cardFrame(aroundContent: content).integral, in: bounds)
    }

    /// Relative to where the card started, never to its shown size: a small
    /// pane's card is held to a minimum size, which is not the pane's. One
    /// command per edge: given both `-U` and `-R`, tmux 3.8 also slides the
    /// pane sideways.
    func requestMoveLayer(_ layerID: String, in tab: TabModel, from start: CGRect, to cardFrame: CGRect,
                          bounds: CGRect, completion: @escaping (Bool) -> Void) {
        guard let (pane, metrics) = floatingGeometry(layerID: layerID, in: tab) else {
            completion(false)
            return
        }
        func cells(_ points: CGFloat, _ cell: CGFloat) -> Int { Int((points / cell).rounded()) }
        let target = "-t %\(pane.paneId)"
        var commands: [String] = []
        if abs(cardFrame.width - start.width) < 0.5, abs(cardFrame.height - start.height) < 0.5 {
            let dx = cells(cardFrame.minX - start.minX, metrics.cellW)
            let dy = cells(cardFrame.minY - start.minY, metrics.cellH)
            if dx != 0 || dy != 0 { commands.append("move-pane \(target) -R \(dx) -D \(dy)") }
        } else {
            let edges = [("L", cells(start.minX - cardFrame.minX, metrics.cellW)),
                         ("U", cells(start.minY - cardFrame.minY, metrics.cellH)),
                         ("R", cells(cardFrame.maxX - start.maxX, metrics.cellW)),
                         ("D", cells(cardFrame.maxY - start.maxY, metrics.cellH))]
            commands = edges.filter { $0.1 != 0 }.map { "resize-pane \(target) -\($0.0) \($0.1)" }
        }
        // Less than a cell: the card goes back where tmux has it.
        guard !commands.isEmpty else {
            completion(false)
            return
        }
        runFloatingCommands(commands, completion: completion)
    }

    // MARK: - Helpers

    static func paneId(ofFloatingLayer layerID: String) -> Int? {
        guard layerID.first == "%" else { return nil }
        return Int(layerID.dropFirst())
    }

    private func floatingPane(of view: Ghostty.TerminalView) -> TmuxFloatingPane? {
        guard let binding = view.tmuxPaneBinding else { return nil }
        return windowLayout(windowId: binding.windowId)?.floating.first { $0.paneId == binding.paneId }
    }

    /// The floating pane and the cell metrics its card is laid out with:
    /// its own surface's, else the layout's.
    private func floatingGeometry(layerID: String, in tab: TabModel) -> (TmuxFloatingPane, PaneMetrics)? {
        guard let windowId = tab.tmuxWindowId, let layout = windowLayout(windowId: windowId),
              let paneId = Self.paneId(ofFloatingLayer: layerID),
              let pane = layout.floating.first(where: { $0.paneId == paneId }) else { return nil }
        let own = TmuxLayoutNode.pane(paneId: paneId, width: pane.width, height: pane.height, x: 0, y: 0)
        guard let metrics = paneMetrics(for: own) ?? layout.tiled.flatMap({ paneMetrics(for: $0) }),
              metrics.cellW > 0, metrics.cellH > 0 else { return nil }
        return (pane, metrics)
    }

    private func runFloatingCommands(_ commands: [String], completion: ((Bool) -> Void)? = nil) {
        guard isActive else {
            completion?(false)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                for command in commands { _ = try await self.sendCommandWithReply(command) }
                completion?(true)
            } catch {
                TmuxDebugLogger.shared.event("FLOAT", "\(commands.first?.split(separator: " ").first ?? "?") failed: \(error)")
                completion?(false)
            }
        }
    }
}
