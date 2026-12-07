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
        guard !layers.isEmpty || !floatingLayerViews.isEmpty || !floatingContainers.isEmpty else { return }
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
            card.title = named.map { $0.title == "ghostty" ? "" : $0.title } ?? ""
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
        card.onResize = { [weak self, weak card] translation, phase in
            guard let self, let card else { return }
            self.dragFloating(id: id, card: card, phase: phase) { start in
                var frame = start
                frame.size.width = max(FloatingPaneLayerView.minimumSize.width, start.width + translation.x)
                frame.size.height = max(FloatingPaneLayerView.minimumSize.height, start.height + translation.y)
                return Self.clamped(frame, in: self.bounds)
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
    var onResize: ((CGPoint, UIGestureRecognizer.State) -> Void)?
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
        resizeGrip.isUserInteractionEnabled = true
        resizeGrip.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.6)
        resizeGrip.layer.cornerRadius = 4
        resizeGrip.accessibilityLabel = String(localized: "Resize", comment: "Rex: resize a floating pane")
        let resize = UIPanGestureRecognizer(target: self, action: #selector(dragGrip(_:)))
        resize.maximumNumberOfTouches = 1
        resizeGrip.addGestureRecognizer(resize)
        clip.addSubview(resizeGrip)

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

    @objc private func dragGrip(_ recognizer: UIPanGestureRecognizer) {
        onResize?(recognizer.translation(in: superview), recognizer.state)
    }

    @objc private func tapTitle() {
        onRaise?()
    }
}
