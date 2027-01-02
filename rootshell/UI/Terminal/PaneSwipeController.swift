//
//  PaneSwipeController.swift
//  rootshell
//
//  The interactive pane swipe: while a finger moves, a minimap of the tab's
//  panes shows the focus highlight sliding from the focused pane to its
//  neighbour, and the focus border slides with it. Letting go commits the
//  move or springs back. Zoom is kept: a zoomed tab zooms the next pane.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import UIKit

@MainActor
final class PaneSwipeController {
    private struct Move {
        weak var source: SplitPaneView?
        weak var target: SplitPaneView?
        /// The focus when the swipe began; a change since then wins over it.
        weak var focus: SplitPaneView?
        /// The pane whose gesture drives this; nil for a one-shot step.
        weak var gesturePane: SplitPaneView?
        /// The finger's direction: -1 left, 1 right.
        let sign: CGFloat
        var progress: CGFloat = 0
        var isPresented = false
        var isSettling = false
    }

    private weak var host: SplitTreeHostingView?
    private var move: Move?
    /// Tells a settle animation's completion whether it is still current.
    private var generation = 0
    private var border: UIView?
    private weak var minimap: PaneSwipeMinimapView?

    init(host: SplitTreeHostingView) {
        self.host = host
    }

    // MARK: - Gesture

    func isTracking(_ pane: SplitPaneView) -> Bool {
        guard let move, !move.isSettling else { return false }
        return move.gesturePane === pane
    }

    /// Starts from the focused pane, wherever the finger is. False when there
    /// is no other pane to go to. Shows nothing yet: a recognizer asks this
    /// before it begins, and one that then fails never reports back.
    func begin(forward: Bool, direction: SwipeDirection, from pane: SplitPaneView?) -> Bool {
        finish()
        minimap?.removeFromSuperview()
        guard let host, host.window != nil, host.isActiveTab, host.allowsPaneRearrangement,
              !host.bounds.isEmpty, let tree = host.tree else { return false }
        let panes = host.swipeablePanes
        // Panes a swipe can't reach, such as a local one over a server's zoom,
        // leave the zoomed pane as the start.
        let source = tree.swipeSource(focused: panes.first { $0 === host.focusedPane })
        guard let index = panes.firstIndex(where: { $0 === source }) ?? panes.indices.first,
              let next = PaneSwipeMotion.target(from: index, count: panes.count, forward: forward)
        else { return false }

        generation &+= 1
        move = Move(source: panes[index], target: panes[next], focus: host.focusedPane,
                    gesturePane: pane, sign: direction == .left ? -1 : 1)
        return true
    }

    /// Puts up the minimap and the sliding border on the first movement.
    private func present() {
        guard let move, !move.isPresented, let host, let window = host.window, let tree = host.tree,
              let source = move.source, let target = move.target else { return }
        self.move?.isPresented = true
        let minimap = PaneSwipeMinimapView(
            tree: tree, source: source, target: target,
            hostSize: host.bounds.size, color: host.resolvedBorderColor(),
            isLight: host.floatingTheme.theme.isLight)
        // On the window: a change to the splits replaces the host before this fades.
        minimap.center = host.convert(CGPoint(x: host.bounds.midX, y: host.bounds.midY), to: window)
        window.addSubview(minimap)
        self.minimap = minimap
        minimap.fadeIn()

        if let from = host.focusBorderFrame(for: source), host.focusBorderFrame(for: target) != nil,
           source === host.focusedPane {
            let style = SettingsStore.shared.value(Settings.Window.splitFocusBorderStyle)
            let border = UIView(frame: from)
            border.isUserInteractionEnabled = false
            border.layer.borderWidth = style.borderWidth
            border.layer.borderColor = host.resolvedBorderColor().withAlphaComponent(style.opacity)
                .resolvedColor(with: host.traitCollection).cgColor
            border.applyPaneCorners(rounded: host.roundsPanes)
            host.addSubview(border)
            self.border = border
            host.focusBorderIsSliding = true
        }
    }

    func update(translationX: CGFloat) {
        guard let move, !move.isSettling, let host else { return }
        present()
        self.move?.progress = PaneSwipeMotion.progress(
            translation: translationX, sign: move.sign, width: host.bounds.width)
        applyProgress()
    }

    func end(translationX: CGFloat, velocityX: CGFloat) {
        guard let move, !move.isSettling, let host else { return }
        let progress = PaneSwipeMotion.progress(
            translation: translationX, sign: move.sign, width: host.bounds.width)
        settle(committing: PaneSwipeMotion.commits(progress: progress, velocity: velocityX, sign: move.sign))
    }

    /// The whole move at once, for swipes that only report they happened.
    func step(forward: Bool) {
        guard begin(forward: forward, direction: forward ? .left : .right, from: nil) else { return }
        settle(committing: true)
    }

    // MARK: - Host

    /// The tree or the focus changed: a move whose ends no longer hold stops.
    func hostDidUpdate() {
        guard let move, !move.isSettling, let host else { return }
        let panes = host.swipeablePanes
        guard host.focusedPane === move.focus, panes.contains(where: { $0 === move.source }),
              panes.contains(where: { $0 === move.target }) else { return finish() }
    }

    func layout() {
        guard let border, let host else { return }
        applyProgress()
        host.bringSubviewToFront(border)
    }

    /// Drops the move. A minimap that is already fading out is left to it.
    func finish() {
        guard let move else { return }
        self.move = nil
        generation &+= 1
        border?.removeFromSuperview()
        border = nil
        if !move.isSettling { minimap?.removeFromSuperview() }
        host?.focusBorderIsSliding = false
    }

    // MARK: - Settle

    private func settle(committing: Bool) {
        // A flick can end before any movement was reported.
        if committing { present() }
        guard let move, move.isPresented, let target = move.target, let host else { return finish() }
        self.move?.isSettling = true
        minimap?.fadeOut(after: 0.3)
        // A zoomed neighbor is off screen until this lands.
        let arrives = committing && host.visibleFrame(of: target) == nil
        if arrives { target.noteSwipeArrival(direction: -move.sign) }
        let commits = committing && host.onFocusPane?(target) ?? false
        if arrives, !commits { target.noteSwipeArrival(direction: nil) }
        guard self.move != nil else { return }
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        if commits { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        #endif
        self.move?.progress = commits ? 1 : 0

        guard !UIAccessibility.isReduceMotionEnabled else {
            applyProgress()
            finish()
            return
        }
        let settling = generation
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.applyProgress()
        } completion: { [weak self] _ in
            guard let self, self.generation == settling else { return }
            self.finish()
        }
    }

    private func applyProgress() {
        guard let move else { return }
        minimap?.progress = move.progress
        guard let border, let host, let source = move.source, let target = move.target,
              let from = host.focusBorderFrame(for: source),
              let to = host.focusBorderFrame(for: target) else { return }
        border.frame = from.interpolated(to: to, by: move.progress)
    }
}

/// The tab's panes in miniature, with the focus highlight between two of them.
private final class PaneSwipeMinimapView: UIVisualEffectView {
    private let highlight = UIView()
    private let from: CGRect
    private let to: CGRect

    var progress: CGFloat = 0 {
        didSet { highlight.frame = from.interpolated(to: to, by: progress) }
    }

    init(tree: SplitTree<SplitPaneView>, source: SplitPaneView, target: SplitPaneView,
         hostSize: CGSize, color: UIColor, isLight: Bool) {
        let padding: CGFloat = 10
        let scale = min(150 / max(hostSize.width, 1), 130 / max(hostSize.height, 1))
        let map = CGRect(x: padding, y: padding,
                         width: max(hostSize.width * scale, 44), height: max(hostSize.height * scale, 44))

        // The split ratios, not the panes' frames: a zoom hides the others.
        var frames: [(pane: SplitPaneView, frame: CGRect, floats: Bool)] = []
        func add(_ node: SplitTree<SplitPaneView>.Node, in area: CGRect, floats: Bool) {
            for slot in node.spatial(within: area.size).slots {
                guard case .leaf(let pane) = slot.node else { continue }
                let frame = PaneSwipeMotion.miniature(
                    of: slot.bounds.offsetBy(dx: area.minX, dy: area.minY), in: hostSize, map: map)
                frames.append((pane, frame, floats))
            }
        }
        let area = CGRect(origin: .zero, size: hostSize)
        if let root = tree.root { add(root, in: area, floats: false) }
        for layer in tree.floating {
            add(layer.node, in: SplitTreeHostingView.floatingFrame(layer.frame, in: area), floats: true)
        }
        from = frames.first { $0.pane === source }?.frame ?? map
        to = frames.first { $0.pane === target }?.frame ?? from

        super.init(effect: nil)
        // The terminal's look, not the system's.
        overrideUserInterfaceStyle = isLight ? .light : .dark
        let traits = UITraitCollection(userInterfaceStyle: overrideUserInterfaceStyle)
        bounds.size = CGSize(width: map.width + padding * 2, height: map.height + padding * 2)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            cornerConfiguration = .uniformCorners(radius: .fixed(16))
        } else {
            roundCorners()
        }
        #else
        roundCorners()
        #endif
        contentView.alpha = 0

        for item in frames {
            let view = UIView(frame: item.frame)
            view.backgroundColor = item.floats ? .secondarySystemBackground : .label.withAlphaComponent(0.16)
            view.layer.cornerRadius = 4
            if item.floats {
                view.layer.borderWidth = 1
                view.layer.borderColor = UIColor.label.withAlphaComponent(0.3)
                    .resolvedColor(with: traits).cgColor
            }
            contentView.addSubview(view)
        }
        highlight.frame = from
        highlight.backgroundColor = color.withAlphaComponent(0.35)
        highlight.layer.borderWidth = 2
        highlight.layer.borderColor = color.resolvedColor(with: traits).cgColor
        highlight.layer.cornerRadius = 4
        contentView.addSubview(highlight)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func roundCorners() {
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        clipsToBounds = true
    }

    private static var backdrop: UIVisualEffect {
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return UIGlassEffect(style: .regular) }
        #endif
        return UIBlurEffect(style: .systemThinMaterial)
    }

    /// Glass fades through its effect; the view's own alpha would break it.
    func fadeIn() {
        UIView.animate(withDuration: 0.12, delay: 0, options: .allowUserInteraction) {
            self.effect = Self.backdrop
            self.contentView.alpha = 1
        }
    }

    func fadeOut(after delay: TimeInterval) {
        UIView.animate(withDuration: 0.2, delay: delay, options: .allowUserInteraction) {
            self.effect = nil
            self.contentView.alpha = 0
        } completion: { _ in
            self.removeFromSuperview()
        }
    }
}

private extension CGRect {
    func interpolated(to other: CGRect, by t: CGFloat) -> CGRect {
        CGRect(x: minX + (other.minX - minX) * t, y: minY + (other.minY - minY) * t,
               width: width + (other.width - width) * t, height: height + (other.height - height) * t)
    }
}
