//
//  SplitTreeHostingView+Floating.swift
//  rootshell
//
//  Panes that float over a tab's layout (a Rex window's floating layers,
//  a tmux window's floating panes, or a local tab's own):
//  each group sits in a card of its own, shaped like the window's panes,
//  under a title bar with its menu and buttons to minimize and close it,
//  and with edges to resize it from. Its owner decides where a group sits;
//  a drag shows its new place until the owner agrees.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import RootshellEffects
import SwiftUI
import UIKit

extension SplitTreeHostingView {

    /// Lays out every floating group over the layout, back to front.
    func layoutFloatingLayers() {
        let layers = tree?.floating ?? []
        let minimized = tree?.minimized ?? []
        guard !layers.isEmpty || !minimized.isEmpty || !floatingLayerViews.isEmpty || !floatingContainers.isEmpty
            || floatingTaskbar != nil else { return }
        let host = floatingHost ?? {
            let host = FloatingPaneHostView()
            floatingHost = host
            return host
        }()
        if host.superview !== self { addSubview(host) }
        host.frame = bounds
        // Only a change the owner made animates, never a tab coming on screen.
        let animates = floatingTransitionPending && window != nil
        floatingTransitionPending = false
        let capsulesBefore = animates ? floatingTaskbar?.capsuleFrames(in: host) ?? [:] : [:]

        var usedPanes = Set<ObjectIdentifier>()
        var liveLayers = Set<String>()
        for layer in layers {
            liveLayers.insert(layer.id)
            let isNew = floatingLayerViews[layer.id] == nil
            let card = floatingLayerViews[layer.id] ?? makeFloatingCard(id: layer.id)
            if card.superview !== host { host.addSubview(card) }
            host.bringSubviewToFront(card)
            card.fillsWindow = layer.fillsWindow
            let area = floatingBounds(for: layer.id)
            if layer.fillsWindow || card.pendingMove?.applies(to: layer.frame, aspect: layer.simulatorAspect, in: area) == false {
                card.pendingMove = nil
            }
            if let drag = card.dragStart, layer.fillsWindow || drag.bounds != area {
                card.dragStart = nil
                card.isLifted = false
            }
            if layer.fillsWindow {
                card.frame = area
            } else if card.dragStart == nil {
                card.frame = card.pendingMove?.frame ?? cardFrame(for: layer)
            }
            configureFloatingCard(card, for: layer)
            card.layoutIfNeeded()
            layoutFloating(node: layer.node, in: card.contentView.bounds, content: card.contentView, used: &usedPanes)
            if isNew, animates, !layer.fillsWindow { card.animateIn(from: capsulesBefore[layer.id]) }
        }
        var departing: [(id: String, snapshot: UIView)] = []
        for (id, card) in floatingLayerViews where !liveLayers.contains(id) {
            // Taken before its panes leave, so it can fly to its capsule.
            if animates, !card.fillsWindow, let snapshot = card.snapshotView(afterScreenUpdates: false) {
                snapshot.frame = card.frame
                host.addSubview(snapshot)
                departing.append((id, snapshot))
            }
            card.removeFromSuperview()
            floatingLayerViews.removeValue(forKey: id)
        }
        for (identifier, container) in floatingContainers where !usedPanes.contains(identifier) {
            // Left alone once the layout below, or another host, has it.
            if ownsFloating(container) { container.removeFromSuperview() }
            floatingContainers.removeValue(forKey: identifier)
        }
        layoutFloatingTaskbar(minimized, in: host)
        for (id, snapshot) in departing {
            FloatingPaneLayerView.animateOut(snapshot, to: floatingTaskbar?.capsuleFrame(for: id, in: host))
        }
        // Above the layout and its dividers; the drag preview and pickers
        // that follow bring themselves forward again.
        bringSubviewToFront(host)
    }

    /// Restyles the cards and capsules for a focus, theme or setting change.
    func refreshFloatingCards() {
        for layer in tree?.floating ?? [] {
            guard let card = floatingLayerViews[layer.id] else { continue }
            configureFloatingCard(card, for: layer)
        }
        floatingTaskbar?.look = floatingTheme
    }

    private func configureFloatingCard(_ card: FloatingPaneLayerView, for layer: SplitTree<SplitPaneView>.Floating) {
        let panes = layer.node.leaves()
        let focused = focusedPane.flatMap { pane in panes.contains { $0 === pane } ? pane : nil }
        let named = focused ?? panes.first
        card.holdsFocus = focusedPane.map { layer.node.contains($0) } ?? false
        let borderStyle = SettingsStore.shared.value(Settings.Window.splitFocusBorderStyle)
        card.focusBorder = card.holdsFocus && borderStyle != .none && !focusBorderIsSliding
            ? .init(color: resolvedBorderColor().withAlphaComponent(borderStyle.opacity), width: borderStyle.borderWidth)
            : nil
        card.rounded = roundsPanes
        card.look = floatingTheme
        card.surface = named.map { $0.asTerminal?.paneBackgroundColor ?? .systemBackground }
        let header = card.header
        if header.pane !== named {
            header.pane = named
            header.titleRevision &+= 1
        }
        if header.fallbackTitle != layer.title { header.fallbackTitle = layer.title }
        let canMinimize = floatingContext?.controller.supportsMinimizingFloatingPanes ?? false
        if header.canMinimize != canMinimize { header.canMinimize = canMinimize }
    }

    func detachFloatingLayers() {
        // A host replacing this one may already have taken a pane into a
        // card of its own; that one stays where it is.
        for container in floatingContainers.values where ownsFloating(container) {
            container.removeFromSuperview()
        }
        floatingContainers.removeAll()
        for card in floatingLayerViews.values { card.removeFromSuperview() }
        floatingLayerViews.removeAll()
        floatingTaskbar?.removeFromSuperview()
        floatingTaskbar = nil
    }

    /// Minimized groups wait as capsules in a corner, in front of every card.
    private func layoutFloatingTaskbar(_ minimized: [SplitTree<SplitPaneView>.Minimized], in host: UIView) {
        guard !minimized.isEmpty else {
            floatingTaskbar?.removeFromSuperview()
            floatingTaskbar = nil
            return
        }
        let bar = floatingTaskbar ?? {
            let bar = FloatingTaskbarView()
            bar.onRestore = { [weak self] id in
                guard let (controller, tab) = self?.floatingContext else { return }
                controller.requestLayerState(id, in: tab, minimized: false)
            }
            bar.onRestoreAll = { [weak self] in
                guard let (controller, tab) = self?.floatingContext else { return }
                controller.requestShowAllFloating(in: tab)
            }
            bar.onClose = { [weak self] id in
                guard let (controller, tab) = self?.floatingContext else { return }
                controller.requestCloseLayer(id, in: tab)
            }
            floatingTaskbar = bar
            return bar
        }()
        bar.look = floatingTheme
        if bar.superview !== host { host.addSubview(bar) }
        host.bringSubviewToFront(bar)
        // Clear of the screen's rounded corners and home indicator.
        bar.place(minimized.map { item in
            // A restored browser's favicon can arrive after the group was minimized.
            let mark = item.layer?.node.leftmostLeaf().presentation.paneMark ?? item.mark
            return .init(id: item.id, title: item.title, mark: mark)
        }, in: host.bounds.inset(by: host.safeAreaInsets).intersection(bounds.inset(by: floatingRailInsets)))
    }

    /// The tab's floating pane controller, found through any of its panes, or
    /// through the tab when every pane is minimized.
    private var floatingContext: (controller: any FloatingPaneController, tab: TabModel)? {
        if let context = tree?.lazy.compactMap(\.paneFloatingContext).first { return context }
        guard let surfaceTabID,
              let tab = TmuxWindowRegistry.allTabsModels().lazy.compactMap({ $0.tab(withID: surfaceTabID) }).first,
              let controller = FloatingPanes.controller(forTab: tab) else { return nil }
        return (controller, tab)
    }

    private func floatingBounds(for id: String) -> CGRect {
        let base = LocalFloatingPanes.isLocalLayer(id) ? bounds : serverBounds
        let clear = base.intersection(bounds.inset(by: floatingRailInsets))
        return clear.isNull || clear.isEmpty ? base : clear
    }

    private func cardFrame(for layer: SplitTree<SplitPaneView>.Floating) -> CGRect {
        let bounds = floatingBounds(for: layer.id)
        guard let (controller, tab) = floatingContext else { return Self.floatingFrame(layer.frame, in: bounds) }
        return controller.cardFrame(for: layer, in: tab, bounds: bounds)
    }

    /// The container sits in one of this host's own cards.
    private func ownsFloating(_ container: UIView) -> Bool {
        guard let content = container.superview as? FloatingPaneContentView, let host = floatingHost else { return false }
        return content.isDescendant(of: host)
    }

    private func layoutFloating(
        node: SplitTree<SplitPaneView>.Node,
        in rect: CGRect,
        content: UIView,
        used: inout Set<ObjectIdentifier>
    ) {
        switch node {
        case .leaf(let pane):
            used.insert(ObjectIdentifier(pane))
            guard !pane.isDetachedForFullScreen else { return }
            var frame = rect.integral
            if let terminal = pane.asTerminal, terminal.isRexPane { frame = rexPaneFrame(frame, for: terminal) }
            attachFloating(pane, frame: frame, in: content)
        case .split(let split):
            let (first, second, _) = frames(
                for: rect, ratio: min(max(CGFloat(split.ratio), 0), 1), direction: split.direction)
            layoutFloating(node: split.left, in: first, content: content, used: &used)
            layoutFloating(node: split.right, in: second, content: content, used: &used)
        }
    }

    private func attachFloating(_ pane: SplitPaneView, frame: CGRect, in content: UIView) {
        let identifier = ObjectIdentifier(pane)
        let container: UIView
        if let existing = floatingContainers[identifier] {
            container = existing
        } else if let terminal = pane.asTerminal {
            // The wrapper it had in the layout, when it floated from there.
            container = terminal.enclosingTerminalScrollView ?? Ghostty.TerminalScrollView(terminalView: terminal)
        } else {
            container = pane
        }
        // A terminal moved out of an inactive split can reuse its wrapper.
        pane.asTerminal?.isDimmedInSplit = false
        floatingContainers[identifier] = container
        if container.superview !== content {
            container.removeFromSuperview()
            // As in the layout: a pane's child view controller needs its new
            // parent before UIKit inserts its view.
            guard pane.prepareForAttachment(to: nearestViewController()) else {
                setNeedsLayout()
                return
            }
            content.addSubview(container)
        }
        container.frame = frame
        container.setNeedsLayout()
        // As a docked pane's: a tmux pane takes sizes only once it has a real
        // frame. ROOTSHELL-TMUX (id=tmux-pane-defer-size-until-laid-out)
        if let terminal = pane.asTerminal, terminal.isTmuxPane, !frame.isEmpty {
            terminal.tmuxPaneContainerLaidOut = true
        }
    }

    // MARK: - Cards

    private func makeFloatingCard(id: String) -> FloatingPaneLayerView {
        let card = FloatingPaneLayerView()
        card.onDrag = { [weak self, weak card] translation, point, phase in
            guard let self, let card else { return }
            if self.paneRearrangement.dragCard(id, pane: card.header.pane, at: point, phase: phase) { return }
            self.dragFloating(id: id, card: card, phase: phase) { start, area in
                Self.clamped(start.offsetBy(dx: translation.x, dy: translation.y), in: area)
            }
        }
        card.onResize = { [weak self, weak card] edges, translation, phase in
            guard let self, let card else { return }
            self.dragFloating(id: id, card: card, phase: phase) { start, area in
                Self.resized(start, edges: edges, by: translation, in: area)
            }
        }
        let header = card.header
        header.paneTitle = { $0.paneFloatingContext?.controller.displayTitle(ofPane: $0) }
        header.onMinimize = { [weak self] in
            self?.floatingAction(id: id) { $0.requestLayerState(id, in: $1, minimized: true) }
        }
        header.onClose = { [weak self] in self?.floatingAction(id: id) { $0.requestCloseLayer(id, in: $1) } }
        header.onRaise = { [weak self, weak header] in
            // An explicit tap takes keyboard focus and ownership through
            // the same path as a terminal tap. A drag only raises the card.
            if let terminal = header?.pane?.asTerminal, terminal.isRexPane {
                NotificationCenter.default.post(name: .focusSplit, object: terminal)
            } else {
                self?.floatingAction(id: id) { $0.requestRaiseLayer(id, in: $1) }
            }
        }
        header.menu = { [weak header] in
            guard let header, let pane = header.pane else { return [] }
            let close = UIAction(title: String(localized: "Close", comment: "Floating panes: close a floating pane"),
                                 image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in header.onClose() }
            return pane.moveTabMenuElements() + pane.floatingMenuElements()
                + [UIMenu(options: .displayInline, children: [close])]
        }
        floatingLayerViews[id] = card
        return card
    }

    /// A card under a finger moves without a layout pass for effects to follow.
    var isDraggingFloatingCard: Bool { floatingLayerViews.values.contains { $0.dragStart != nil } }

    func cancelFloatingDrag(id: String) {
        guard let card = floatingLayerViews[id] else { return }
        card.dragStart = nil
        card.isLifted = false
        setNeedsLayout()
    }

    private func dragFloating(
        id: String,
        card: FloatingPaneLayerView,
        phase: UIGestureRecognizer.State,
        frame: (CGRect, CGRect) -> CGRect
    ) {
        switch phase {
        case .began:
            card.dragStart = (card.frame, floatingBounds(for: id))
            card.isLifted = true
            focusEffectStage?.dismissLight()
            floatingAction(id: id) { $0.requestRaiseLayer(id, in: $1) }
        case .changed, .ended:
            guard let (start, area) = card.dragStart else { return }
            // The viewport can change before the next layout pass.
            guard area == floatingBounds(for: id) else {
                cancelFloatingDrag(id: id)
                return
            }
            // A short pan can end without a changed event. Always commit
            // the release location, even if the owner relaid out mid-drag.
            let next = frame(start, area)
            card.frame = next
            card.layoutIfNeeded()
            if let layer = tree?.floating.first(where: { $0.id == id }) {
                var used = Set<ObjectIdentifier>()
                layoutFloating(node: layer.node, in: card.contentView.bounds, content: card.contentView, used: &used)
            }
            guard phase == .ended else { return }
            card.dragStart = nil
            card.isLifted = false
            guard next != start, !area.isEmpty, let layer = tree?.floating.first(where: { $0.id == id }),
                  let (controller, tab) = floatingContext else {
                setNeedsLayout()
                return
            }
            let move = PendingFloatingMove(frame: next, original: layer.frame, aspect: layer.simulatorAspect, bounds: area)
            card.pendingMove = move
            controller.requestMoveLayer(id, in: tab, from: start, to: next, bounds: area) { [weak self, weak card] accepted in
                guard !accepted, let card, card.pendingMove === move else { return }
                card.pendingMove = nil
                self?.setNeedsLayout()
            }
        default:
            cancelFloatingDrag(id: id)
        }
    }

    /// Runs a request on behalf of a floating group, through its tab's
    /// controller: the group may hold no terminal, only a remote screen.
    private func floatingAction(id: String, _ action: (any FloatingPaneController, TabModel) -> Void) {
        guard tree?.floating.contains(where: { $0.id == id }) == true,
              let (controller, tab) = floatingContext else { return }
        action(controller, tab)
    }

    static func floatingFrame(_ fractions: CGRect, in bounds: CGRect) -> CGRect {
        // A huge server fraction overflows to inf, and `.integral` turns that
        // into a NaN size. `clamped` keeps the card inside anyway.
        func unit(_ value: CGFloat) -> CGFloat { value.isFinite ? min(max(value, 0), 1) : 0 }
        let frame = CGRect(
            x: bounds.minX + unit(fractions.minX) * bounds.width,
            y: bounds.minY + unit(fractions.minY) * bounds.height,
            width: unit(fractions.width) * bounds.width,
            height: unit(fractions.height) * bounds.height
        ).integral
        return clamped(frame, in: bounds)
    }

    /// `start` with the grabbed edges moved, the others held, inside the tab
    /// and no smaller than a usable card.
    static func resized(_ start: CGRect, edges: FloatingResizeEdges, by translation: CGPoint, in bounds: CGRect) -> CGRect {
        let minimum = FloatingPaneLayerView.minimumSize
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if edges.contains(.left) { minX = min(max(start.minX + translation.x, bounds.minX), maxX - minimum.width) }
        if edges.contains(.right) { maxX = max(min(start.maxX + translation.x, bounds.maxX), minX + minimum.width) }
        if edges.contains(.top) { minY = min(max(start.minY + translation.y, bounds.minY), maxY - minimum.height) }
        if edges.contains(.bottom) { maxY = max(min(start.maxY + translation.y, bounds.maxY), minY + minimum.height) }
        return clamped(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).integral, in: bounds)
    }

    /// Keeps a group inside the tab, no smaller than a usable card.
    static func clamped(_ frame: CGRect, in bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return frame }
        var frame = frame
        frame.size.width = min(max(frame.width, min(FloatingPaneLayerView.minimumSize.width, bounds.width)), bounds.width)
        frame.size.height = min(max(frame.height, min(FloatingPaneLayerView.minimumSize.height, bounds.height)), bounds.height)
        frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        return frame
    }
}

// MARK: - Views

/// Covers the layout without taking a touch that misses every card.
final class FloatingPaneHostView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Where a floating group's panes go, below its header.
final class FloatingPaneContentView: UIView {}

/// The card one floating group sits in: a pane card raised over the layout.
final class FloatingPaneLayerView: UIView {
    static let minimumSize = CGSize(width: 220, height: 120)

    /// A card whose panes fill `content`, under its header.
    static func cardFrame(aroundContent content: CGRect) -> CGRect {
        let header = FloatingPaneHeaderModel.height
        return CGRect(x: content.minX, y: content.minY - header, width: content.width, height: content.height + header)
    }

    /// Where a card `card` big puts its panes.
    static func contentFrame(inCard card: CGRect) -> CGRect {
        let header = FloatingPaneHeaderModel.height
        return CGRect(x: card.minX, y: card.minY + header, width: card.width, height: max(0, card.height - header))
    }

    struct FocusBorder: Equatable {
        let color: UIColor
        let width: CGFloat
    }

    var onDrag: ((CGPoint, CGPoint, UIGestureRecognizer.State) -> Void)?
    var onResize: ((FloatingResizeEdges, CGPoint, UIGestureRecognizer.State) -> Void)?
    var dragStart: (frame: CGRect, bounds: CGRect)?
    var pendingMove: PendingFloatingMove?

    let header: FloatingPaneHeaderModel
    let contentView = FloatingPaneContentView()

    /// Rounded Panes: the docked cards' radius and rim. Square otherwise.
    var rounded = false {
        didSet { if oldValue != rounded { updateChrome() } }
    }
    var look = FloatingPaneTheme.fallback {
        didSet {
            guard oldValue != look else { return }
            header.look = look
            updateChrome()
        }
    }
    /// The pane's own background, which the card is filled with.
    var surface: UIColor? {
        didSet {
            guard oldValue != surface else { return }
            header.surface = surface.map { Color(uiColor: $0) }
            updateChrome()
        }
    }
    var holdsFocus = false {
        didSet {
            guard oldValue != holdsFocus else { return }
            header.isFocused = holdsFocus
            updateChrome(animated: true)
        }
    }
    /// Drawn in place of the rim, as on a focused docked pane.
    var focusBorder: FocusBorder? {
        didSet { if oldValue != focusBorder { updateChrome(animated: true) } }
    }
    /// Held up while it is dragged or resized.
    var isLifted = false {
        didSet { if oldValue != isLifted { updateChrome(animated: true) } }
    }
    /// A pane zoomed over the whole window: the card has no chrome.
    var fillsWindow = false {
        didSet {
            guard oldValue != fillsWindow else { return }
            for handle in resizeHandleViews { handle.isHidden = fillsWindow }
            headerView.isHidden = fillsWindow
            updateChrome()
            setNeedsLayout()
        }
    }

    private let clip = UIView()
    private let headerHost: UIHostingController<FloatingPaneHeaderView>
    private var headerView: UIView { headerHost.view }
    private let ambientShadow = CALayer()
    private let rim = CardRimView()
    private let border = CAShapeLayer()
    private let grip = CAShapeLayer()
    fileprivate var resizeHandleViews: [FloatingResizeHandle] = []
    /// How far the resize handles reach past the card, and into it.
    fileprivate static let resizeHandleOutset: CGFloat = 10
    fileprivate static let resizeHandleInset: CGFloat = 6

    private var cornerRadius: CGFloat { fillsWindow || !rounded ? 0 : PaneCardStyle.cornerRadius }
    private var headerHeight: CGFloat { fillsWindow ? 0 : FloatingPaneHeaderModel.height }

    override init(frame: CGRect) {
        let model = FloatingPaneHeaderModel()
        header = model
        headerHost = UIHostingController(rootView: FloatingPaneHeaderView(model: model))
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        ambientShadow.shadowColor = UIColor.black.cgColor
        ambientShadow.shadowOffset = CGSize(width: 0, height: 1)
        ambientShadow.shadowRadius = 2
        layer.addSublayer(ambientShadow)

        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        addSubview(clip)

        contentView.clipsToBounds = true
        clip.addSubview(contentView)

        headerHost.safeAreaRegions = []
        headerView.backgroundColor = .clear
        clip.addSubview(headerView)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragHeader(_:)))
        drag.maximumNumberOfTouches = 1
        headerView.addGestureRecognizer(drag)
        headerView.addInteraction(UIContextMenuInteraction(delegate: self))

        grip.fillColor = nil
        grip.lineWidth = 1.25
        grip.lineCap = .round
        clip.layer.addSublayer(grip)

        addSubview(rim)
        border.fillColor = nil
        layer.addSublayer(border)

        let positions: [FloatingResizeEdges] = [
            .top, .bottom, .left, .right,
            [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
        ]
        for edges in positions {
            let handle = FloatingResizeHandle(edges: edges)
            handle.onPan = { [weak self] translation, state in self?.onResize?(edges, translation, state) }
            handle.accessibilityLabel = String(localized: "Resize", comment: "Floating panes: resize a floating pane")
            addSubview(handle)
            resizeHandleViews.append(handle)
        }

        updateChrome()
        registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in self.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        clip.frame = bounds
        headerView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        contentView.frame = CGRect(x: 0, y: headerHeight, width: bounds.width, height: max(0, bounds.height - headerHeight))

        let shape = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
        layer.shadowPath = shape
        ambientShadow.frame = bounds
        ambientShadow.shadowPath = shape
        rim.frame = bounds
        let scale = max(1, traitCollection.displayScale)
        rim.update(cards: [bounds], color: look.keyline, lineWidth: 1 / scale,
                   opening: nil, openingEdgeY: 0, cornerRadius: cornerRadius)
        if let focusBorder {
            // Stroked on the outline at twice its width, the outer half masked away.
            border.frame = bounds
            border.path = shape
            border.lineWidth = focusBorder.width * 2
            let mask = (border.mask as? CAShapeLayer) ?? CAShapeLayer()
            mask.frame = bounds
            mask.path = shape
            border.mask = mask
        }
        // Two short strokes in the corner the grip resizes from, inside its curve.
        let corner = CGPoint(x: clip.bounds.maxX - (rounded ? 5 : 4), y: clip.bounds.maxY - (rounded ? 5 : 4))
        let path = UIBezierPath()
        for length: CGFloat in [10, 5] {
            path.move(to: CGPoint(x: corner.x - length, y: corner.y))
            path.addLine(to: CGPoint(x: corner.x, y: corner.y - length))
        }
        grip.path = path.cgPath
        layoutResizeHandles()
    }

    /// Fill, outline, focus and depth, from the card's state.
    private func updateChrome(animated: Bool = false) {
        let resolved = look.theme
        clip.backgroundColor = surface ?? look.stripColor
        clip.layer.cornerRadius = cornerRadius
        rim.isHidden = fillsWindow || focusBorder != nil
        grip.isHidden = fillsWindow
        grip.strokeColor = UIColor(resolved.tabSecondaryText).withAlphaComponent(0.55).cgColor

        let depth: (opacity: Float, radius: CGFloat, offset: CGFloat) = fillsWindow ? (0, 0, 0)
            : isLifted ? (0.42, 28, 14)
            : holdsFocus ? (0.34, 22, 10)
            : (0.2, 14, 6)
        // Shadows read heavier on a light surface.
        let lightScale: Float = resolved.isLight ? 0.6 : 1
        let opacity = depth.opacity * lightScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated {
            let presented = layer.presentation() ?? layer
            let fade = CABasicAnimation(keyPath: "shadowOpacity")
            fade.fromValue = presented.shadowOpacity
            let spread = CABasicAnimation(keyPath: "shadowRadius")
            spread.fromValue = presented.shadowRadius
            let group = CAAnimationGroup()
            group.animations = [fade, spread]
            group.duration = 0.18
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(group, forKey: "depth")
        }
        layer.shadowOpacity = opacity
        layer.shadowRadius = depth.radius
        layer.shadowOffset = CGSize(width: 0, height: depth.offset)
        ambientShadow.shadowOpacity = fillsWindow ? 0 : 0.18 * lightScale
        border.isHidden = fillsWindow || focusBorder == nil
        border.strokeColor = focusBorder?.color.cgColor
        CATransaction.commit()
        setNeedsLayout()
    }

    @objc private func dragHeader(_ recognizer: UIPanGestureRecognizer) {
        onDrag?(recognizer.translation(in: superview), recognizer.location(in: superview), recognizer.state)
    }

    /// The resize handles reach past the card's edges.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let reach = fillsWindow ? 0 : Self.resizeHandleOutset
        return bounds.insetBy(dx: -reach, dy: -reach).contains(point)
    }
}

// MARK: - Arriving and leaving

extension FloatingPaneLayerView {
    /// Grows in from its capsule when it comes back from minimized, else
    /// settles in from slightly smaller.
    func animateIn(from capsule: CGRect?) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        alpha = 0
        if !reduceMotion {
            transform = capsule.map { Self.transform(from: frame, to: $0) }
                ?? CGAffineTransform(translationX: 0, y: 10).scaledBy(x: 0.94, y: 0.94)
        }
        UIView.animate(springDuration: reduceMotion ? 0.2 : 0.42, bounce: 0.12) {
            self.alpha = 1
            self.transform = .identity
        }
    }

    /// Flies a departing card's snapshot into its capsule, or fades it away.
    static func animateOut(_ snapshot: UIView, to capsule: CGRect?) {
        snapshot.isUserInteractionEnabled = false
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        UIView.animate(springDuration: reduceMotion ? 0.18 : 0.36, bounce: 0) {
            snapshot.alpha = 0
            if !reduceMotion {
                snapshot.transform = capsule.map { transform(from: snapshot.frame, to: $0) }
                    ?? CGAffineTransform(scaleX: 0.96, y: 0.96)
            }
        } completion: { _ in
            snapshot.removeFromSuperview()
        }
    }

    /// Maps `frame` onto `target`'s center, uniformly scaled so text stays square.
    private static func transform(from frame: CGRect, to target: CGRect) -> CGAffineTransform {
        guard frame.width > 0, frame.height > 0 else { return .identity }
        let scale = max(target.width / frame.width, target.height / frame.height)
        return CGAffineTransform(translationX: target.midX - frame.midX, y: target.midY - frame.midY)
            .scaledBy(x: scale, y: scale)
    }
}

// MARK: - Header menu

extension FloatingPaneLayerView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !fillsWindow else { return nil }
        let elements = header.menu()
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu.contextMenuWithImages(children: elements) })
    }
}

// MARK: - Resizing

extension FloatingPaneLayerView {
    /// Thin strips along each edge and squares at the corners, half outside
    /// the card. The top ones stay shallow so the title bar keeps its drag
    /// and buttons; the bottom corners are larger, as the grip shows.
    fileprivate func layoutResizeHandles() {
        let outset = Self.resizeHandleOutset, inset = Self.resizeHandleInset, corner: CGFloat = 16
        let width = bounds.width, height = bounds.height
        for handle in resizeHandleViews {
            let frame: CGRect = switch handle.edges {
            case .top: CGRect(x: inset, y: -outset, width: width - inset * 2, height: outset + inset)
            case .bottom: CGRect(x: corner, y: height - inset, width: width - corner * 2, height: outset + inset)
            case .left: CGRect(x: -outset, y: inset, width: outset + inset, height: height - inset - corner)
            case .right: CGRect(x: width - inset, y: inset, width: outset + inset, height: height - inset - corner)
            case [.top, .left]: CGRect(x: -outset, y: -outset, width: outset + inset, height: outset + inset)
            case [.top, .right]: CGRect(x: width - inset, y: -outset, width: outset + inset, height: outset + inset)
            case [.bottom, .left]: CGRect(x: -outset, y: height - corner, width: outset + corner, height: outset + corner)
            default: CGRect(x: width - corner, y: height - corner, width: outset + corner, height: outset + corner)
            }
            if handle.frame != frame { handle.frame = frame }
        }
    }
}

/// The edges a resize handle moves.
struct FloatingResizeEdges: OptionSet, Hashable {
    let rawValue: Int
    // The same bits as AppKit's frame resize positions.
    static let top = Self(rawValue: 1 << 0)
    static let left = Self(rawValue: 1 << 1)
    static let bottom = Self(rawValue: 1 << 2)
    static let right = Self(rawValue: 1 << 3)
}

/// One edge or corner of a floating card to resize it from, by touch or
/// pointer. Invisible; the pointer takes the resize shape over it.
final class FloatingResizeHandle: UIView {
    let edges: FloatingResizeEdges
    var onPan: ((CGPoint, UIGestureRecognizer.State) -> Void)?
    #if targetEnvironment(macCatalyst)
    private var cursorToken: UUID?
    private var isHovering = false
    private var isResizing = false
    #endif

    init(edges: FloatingResizeEdges) {
        self.edges = edges
        super.init(frame: .zero)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        #if targetEnvironment(macCatalyst)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
        #elseif !os(visionOS)
        addInteraction(UIPointerInteraction(delegate: self))
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        #if targetEnvironment(macCatalyst)
        switch recognizer.state {
        case .began:
            isResizing = true
            claimCursor()
        case .ended, .cancelled, .failed:
            isResizing = false
            if !isHovering { releaseCursor() }
        default:
            break
        }
        #endif
        // The card moves while it resizes; the host beneath it does not.
        onPan?(recognizer.translation(in: superview?.superview), recognizer.state)
    }

    #if targetEnvironment(macCatalyst)
    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            isHovering = true
            claimCursor()
        default:
            isHovering = false
            if !isResizing { releaseCursor() }
        }
    }

    private func claimCursor() {
        let token = cursorToken ?? UUID()
        cursorToken = token
        let position = NSCursor.FrameResizePosition(rawValue: UInt(edges.rawValue)) ?? .bottomRight
        CatalystCursorCoordinator.shared.ensure(
            token, cursor: .frameResize(position: position, directions: .all), priority: .ui)
    }

    private func releaseCursor() {
        guard let cursorToken else { return }
        CatalystCursorCoordinator.shared.unregister(cursorToken)
        self.cursorToken = nil
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { releaseCursor() }
    }
    #endif
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
extension FloatingResizeHandle: UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        let angle: CGFloat = switch edges {
        case .left, .right: 0
        case .top, .bottom: .pi / 2
        case [.top, .left], [.bottom, .right]: .pi / 4
        default: -.pi / 4
        }
        return UIPointerStyle(shape: .path(Self.arrowPath(rotatedBy: angle)))
    }

    /// A double-headed arrow along the resize axis, centered on the pointer.
    private static func arrowPath(rotatedBy angle: CGFloat) -> UIBezierPath {
        let points: [CGPoint] = [
            CGPoint(x: -9, y: 0), CGPoint(x: -4, y: -4.5), CGPoint(x: -4, y: -1.5),
            CGPoint(x: 4, y: -1.5), CGPoint(x: 4, y: -4.5), CGPoint(x: 9, y: 0),
            CGPoint(x: 4, y: 4.5), CGPoint(x: 4, y: 1.5), CGPoint(x: -4, y: 1.5),
            CGPoint(x: -4, y: 4.5),
        ]
        let path = UIBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.addLine(to: $0) }
        path.close()
        path.apply(CGAffineTransform(rotationAngle: angle))
        return path
    }
}
#endif

extension UIView {
    /// The floating card this view sits in, if any.
    var enclosingFloatingCard: FloatingPaneLayerView? {
        var view = superview
        while let current = view {
            if let card = current as? FloatingPaneLayerView { return card }
            view = current.superview
        }
        return nil
    }
}
