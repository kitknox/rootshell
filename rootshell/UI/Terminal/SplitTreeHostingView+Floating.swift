//
//  SplitTreeHostingView+Floating.swift
//  rootshell
//
//  Panes that float over a tab's layout (a Rex window's floating layers):
//  each group sits in a card of its own with a title bar to drag it by,
//  buttons to minimize and close it, and a corner to resize it from. The
//  server decides where a group sits; a drag shows its new place until the
//  server's next view agrees.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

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

        var usedPanes = Set<ObjectIdentifier>()
        var liveLayers = Set<String>()
        for layer in layers {
            liveLayers.insert(layer.id)
            let card = floatingLayerViews[layer.id] ?? makeFloatingCard(id: layer.id)
            if card.superview !== host { host.addSubview(card) }
            host.bringSubviewToFront(card)
            card.fillsWindow = layer.fillsWindow
            card.frame = layer.fillsWindow
                ? bounds
                : floatingFrameOverrides[layer.id] ?? Self.floatingFrame(layer.frame, in: bounds)
            card.highlightColor = highlightColor
            card.layoutIfNeeded()
            let terminals = layer.node.leaves().compactMap(\.asTerminal)
            card.holdsFocus = focusedPane.map { layer.node.contains($0) } ?? false
            let named = (focusedPane?.asTerminal).flatMap { terminals.contains($0) ? $0 : nil } ?? terminals.first
            let paneTitle = named.map { $0.title == "ghostty" ? "" : $0.title } ?? ""
            card.title = paneTitle.isEmpty ? layer.title : paneTitle
            layoutFloating(node: layer.node, in: card.contentView.bounds, content: card.contentView, used: &usedPanes)
        }
        for (id, card) in floatingLayerViews where !liveLayers.contains(id) {
            card.removeFromSuperview()
            floatingLayerViews.removeValue(forKey: id)
            floatingFrameOverrides.removeValue(forKey: id)
        }
        for (identifier, container) in floatingContainers where !usedPanes.contains(identifier) {
            // Left alone once the layout below, or another host, has it.
            if ownsFloating(container) { container.removeFromSuperview() }
            floatingContainers.removeValue(forKey: identifier)
        }
        layoutFloatingTaskbar(minimized, in: host)
        // Above the layout and its dividers; the drag preview and pickers
        // that follow bring themselves forward again.
        bringSubviewToFront(host)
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
        floatingFrameOverrides.removeAll()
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
            bar.onRestore = { [weak self] id in self?.anyRexPane?.requestRexLayerState(id, minimized: false) }
            bar.onRestoreAll = { [weak self] in self?.anyRexPane?.requestRexShowAllFloating() }
            bar.onClose = { [weak self] id in self?.anyRexPane?.requestRexCloseLayer(id) }
            floatingTaskbar = bar
            return bar
        }()
        if bar.superview !== host { host.addSubview(bar) }
        host.bringSubviewToFront(bar)
        // Clear of the screen's rounded corners and home indicator.
        bar.place(minimized.map { .init(id: $0.id, title: $0.title) }, in: host.bounds.inset(by: host.safeAreaInsets))
    }

    /// Any pane of the tab, to send a window-wide request through.
    private var anyRexPane: Ghostty.TerminalView? {
        tree?.terminalLeaves.first { $0.isRexPane }
    }

    /// The container sits in one of this host's own cards.
    private func ownsFloating(_ container: UIView) -> Bool {
        guard let content = container.superview as? FloatingPaneContentView, let host = floatingHost else { return false }
        return content.isDescendant(of: host)
    }

    /// A dragged group's place is kept until the server reports a move.
    func dropSettledFloatingOverrides(old: [SplitTree<SplitPaneView>.Floating], new: [SplitTree<SplitPaneView>.Floating]) {
        for id in Array(floatingFrameOverrides.keys) {
            let before = old.first { $0.id == id }?.frame
            let after = new.first { $0.id == id }?.frame
            if before != after { floatingFrameOverrides.removeValue(forKey: id) }
        }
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
        floatingContainers[identifier] = container
        if container.superview !== content {
            container.removeFromSuperview()
            content.addSubview(container)
        }
        container.frame = frame
        container.setNeedsLayout()
    }

    // MARK: - Cards

    private func makeFloatingCard(id: String) -> FloatingPaneLayerView {
        let card = FloatingPaneLayerView()
        card.highlightColor = highlightColor
        card.onDrag = { [weak self, weak card] translation, phase in
            guard let self, let card else { return }
            self.dragFloating(id: id, card: card, phase: phase) { start in
                Self.clamped(start.offsetBy(dx: translation.x, dy: translation.y), in: self.bounds)
            }
        }
        card.onResize = { [weak self, weak card] edges, translation, phase in
            guard let self, let card else { return }
            self.dragFloating(id: id, card: card, phase: phase) { start in
                Self.resized(start, edges: edges, by: translation, in: self.bounds)
            }
        }
        card.onMinimize = { [weak self] in self?.floatingAction(id: id) { $0.requestRexLayerState(id, minimized: true) } }
        card.onClose = { [weak self] in self?.floatingAction(id: id) { $0.requestRexCloseLayer(id) } }
        card.onRaise = { [weak self] in self?.floatingAction(id: id) { $0.requestRexRaiseLayer(id) } }
        floatingLayerViews[id] = card
        return card
    }

    private func dragFloating(
        id: String,
        card: FloatingPaneLayerView,
        phase: UIGestureRecognizer.State,
        frame: (CGRect) -> CGRect
    ) {
        switch phase {
        case .began:
            card.dragStart = card.frame
            floatingAction(id: id) { $0.requestRexRaiseLayer(id) }
        case .changed:
            guard let start = card.dragStart else { return }
            let next = frame(start)
            floatingFrameOverrides[id] = next
            card.frame = next
            card.layoutIfNeeded()
            if let layer = tree?.floating.first(where: { $0.id == id }) {
                var used = Set<ObjectIdentifier>()
                layoutFloating(node: layer.node, in: card.contentView.bounds, content: card.contentView, used: &used)
            }
        case .ended:
            card.dragStart = nil
            guard let moved = floatingFrameOverrides[id], bounds.width > 0, bounds.height > 0 else { return }
            let fractions = [
                Double(moved.minX / bounds.width), Double(moved.minY / bounds.height),
                Double(moved.width / bounds.width), Double(moved.height / bounds.height),
            ]
            floatingAction(id: id) { pane in
                pane.requestRexMoveLayer(id, bounds: fractions) { [weak self] moved in
                    guard !moved else { return }
                    self?.floatingFrameOverrides.removeValue(forKey: id)
                    self?.setNeedsLayout()
                }
            }
        default:
            card.dragStart = nil
            floatingFrameOverrides.removeValue(forKey: id)
            setNeedsLayout()
        }
    }

    /// Runs a request on behalf of a floating group, through one of its panes.
    private func floatingAction(id: String, _ action: (Ghostty.TerminalView) -> Void) {
        guard let layer = tree?.floating.first(where: { $0.id == id }),
              let pane = layer.node.leaves().lazy.compactMap(\.asTerminal).first else { return }
        action(pane)
    }

    static func floatingFrame(_ fractions: CGRect, in bounds: CGRect) -> CGRect {
        let frame = CGRect(
            x: bounds.minX + fractions.minX * bounds.width,
            y: bounds.minY + fractions.minY * bounds.height,
            width: fractions.width * bounds.width,
            height: fractions.height * bounds.height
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
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).integral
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

/// Where a floating group's panes go, below its title bar.
final class FloatingPaneContentView: UIView {}

/// The card one floating group sits in.
final class FloatingPaneLayerView: UIView {
    static let minimumSize = CGSize(width: 180, height: 110)
    private static let titleHeight: CGFloat = 26
    private static let cornerRadius: CGFloat = 10

    var onDrag: ((CGPoint, UIGestureRecognizer.State) -> Void)?
    var onResize: ((FloatingResizeEdges, CGPoint, UIGestureRecognizer.State) -> Void)?
    var onMinimize: (() -> Void)?
    var onClose: (() -> Void)?
    var onRaise: (() -> Void)?
    var dragStart: CGRect?

    var highlightColor: UIColor = .systemBlue {
        didSet { updateBorder() }
    }
    var holdsFocus = false {
        didSet {
            guard oldValue != holdsFocus else { return }
            updateBorder()
        }
    }
    /// A pane zoomed over the whole window: the card has no chrome.
    var fillsWindow = false {
        didSet {
            guard oldValue != fillsWindow else { return }
            titleBar.isHidden = fillsWindow
            resizeGrip.isHidden = fillsWindow
            for handle in resizeHandleViews { handle.isHidden = fillsWindow }
            layer.shadowOpacity = fillsWindow ? 0 : 0.35
            clip.layer.cornerRadius = fillsWindow ? 0 : Self.cornerRadius
            updateBorder()
            setNeedsLayout()
        }
    }
    var title: String {
        get { titleLabel.text ?? "" }
        set {
            let text = newValue.isEmpty ? String(localized: "Floating Pane", comment: "Rex: title of a floating pane with no title") : newValue
            if titleLabel.text != text { titleLabel.text = text }
        }
    }

    let contentView = FloatingPaneContentView()
    private let clip = UIView()
    private let titleBar = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let titleLabel = UILabel()
    private let minimizeButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let resizeGrip = UIImageView()
    fileprivate var resizeHandleViews: [FloatingResizeHandle] = []
    /// How far the resize handles reach past the card, and into it.
    fileprivate static let resizeHandleOutset: CGFloat = 10
    fileprivate static let resizeHandleInset: CGFloat = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 14
        layer.shadowOffset = CGSize(width: 0, height: 6)

        clip.layer.cornerRadius = Self.cornerRadius
        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        clip.backgroundColor = .systemBackground
        addSubview(clip)

        contentView.clipsToBounds = true
        clip.addSubview(contentView)
        clip.addSubview(titleBar)

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .secondaryLabel
        titleLabel.lineBreakMode = .byTruncatingTail
        titleBar.contentView.addSubview(titleLabel)

        configure(minimizeButton, symbol: "minus", label: String(localized: "Minimize", comment: "Rex: minimize a floating pane"))
        minimizeButton.addAction(UIAction { [weak self] _ in self?.onMinimize?() }, for: .primaryActionTriggered)
        configure(closeButton, symbol: "xmark", label: String(localized: "Close", comment: "Rex: close a floating pane"))
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .primaryActionTriggered)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragTitle(_:)))
        drag.maximumNumberOfTouches = 1
        titleBar.addGestureRecognizer(drag)
        titleBar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapTitle)))

        resizeGrip.image = UIImage(systemName: "arrow.down.right",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold))
        resizeGrip.tintColor = .tertiaryLabel
        resizeGrip.contentMode = .center
        // A cue only; the bottom right handle takes the drag.
        resizeGrip.isUserInteractionEnabled = false
        resizeGrip.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.6)
        resizeGrip.layer.cornerRadius = 4
        clip.addSubview(resizeGrip)

        let positions: [FloatingResizeEdges] = [
            .top, .bottom, .left, .right,
            [.top, .left], [.top, .right], [.bottom, .left], [.bottom, .right],
        ]
        for edges in positions {
            let handle = FloatingResizeHandle(edges: edges)
            handle.onPan = { [weak self] translation, state in self?.onResize?(edges, translation, state) }
            handle.accessibilityLabel = String(localized: "Resize", comment: "Rex: resize a floating pane")
            addSubview(handle)
            resizeHandleViews.append(handle)
        }

        updateBorder()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in self.updateBorder() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure(_ button: UIButton, symbol: String, label: String) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol,
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        configuration.baseForegroundColor = .secondaryLabel
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.accessibilityLabel = label
        titleBar.contentView.addSubview(button)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.cornerRadius).cgPath
        let titleHeight = fillsWindow ? 0 : Self.titleHeight
        titleBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: titleHeight)
        let buttonSize = CGSize(width: 28, height: titleHeight)
        closeButton.frame = CGRect(origin: CGPoint(x: bounds.width - buttonSize.width - 4, y: 0), size: buttonSize)
        minimizeButton.frame = closeButton.frame.offsetBy(dx: -buttonSize.width, dy: 0)
        titleLabel.frame = CGRect(x: 10, y: 0, width: max(0, minimizeButton.frame.minX - 14), height: titleHeight)
        contentView.frame = CGRect(x: 0, y: titleHeight, width: bounds.width, height: max(0, bounds.height - titleHeight))
        resizeGrip.frame = CGRect(x: bounds.width - 18, y: bounds.height - 18, width: 16, height: 16)
        clip.bringSubviewToFront(resizeGrip)
        layoutResizeHandles()
    }

    private func updateBorder() {
        guard !fillsWindow else {
            clip.layer.borderWidth = 0
            return
        }
        clip.layer.borderWidth = holdsFocus ? 1.5 : 1
        clip.layer.borderColor = (holdsFocus ? highlightColor : UIColor.separator).cgColor
    }

    @objc private func dragTitle(_ recognizer: UIPanGestureRecognizer) {
        onDrag?(recognizer.translation(in: superview), recognizer.state)
    }

    @objc private func tapTitle() {
        onRaise?()
    }

    /// The resize handles reach past the card's edges.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let reach = fillsWindow ? 0 : Self.resizeHandleOutset
        return bounds.insetBy(dx: -reach, dy: -reach).contains(point)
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
