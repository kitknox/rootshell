import SwiftUI
import UIKit

/// Each pane's handle, a small pill at its top edge: a drag moves the pane,
/// a tap opens its zoom and floating menu, and on a zoomed pane it is the way
/// back to the layout. On a touch screen the focused pane always shows its own.
/// The drag is tab-local, not a system drag payload: terminal text/file drops
/// and tab transfers keep their own interactions, and a pane cannot escape its tab.
@MainActor
final class SplitPaneRearrangementController: NSObject, UIGestureRecognizerDelegate {
    private weak var host: SplitTreeHostingView?
    private var tree = SplitTree<SplitPaneView>()
    private var handles: [UUID: PaneGrabHandleView] = [:]
    private var frames: [UUID: CGRect] = [:]
    private var enabled = false
    private var canMove = false
    private var touchHandlesVisible = false
    /// The pane a touch just focused, whose handle shows for a moment.
    private var revealedPaneID: UUID?
    private var hoveredPaneID: UUID?
    private var source: SplitPaneView?
    private var target: (pane: SplitPaneView, zone: PaneDropZone, kind: PaneMoveKind)?
    private let preview = UIView()
    private var hideTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var windowObserver: NSObjectProtocol?

    var isDragging: Bool { source != nil }

    init(host: SplitTreeHostingView) {
        self.host = host
        super.init()
        preview.isUserInteractionEnabled = false
        preview.layer.cornerRadius = 4
        preview.isHidden = true
        host.addSubview(preview)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))
        hover.cancelsTouchesInView = false
        hover.delegate = self
        host.addGestureRecognizer(hover)
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reset() }
        }
        windowObserver = NotificationCenter.default.addObserver(
            forName: UIWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let window = notification.object as? UIWindow,
                      window === self.host?.window else { return }
                self.reset()
            }
        }
    }

    deinit {
        hideTask?.cancel()
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    }

    /// Called before a model update as well as after layout. Any changed
    /// topology invalidates the gesture's destination, including remote tmux edits.
    func update(tree: SplitTree<SplitPaneView>, enabled: Bool) {
        let shows = enabled && tree.isSplit && !tree.contains(where: { $0.isDetachedForFullScreen })
        let canMove = shows && tree.zoomed == nil
        let eligibilityChanged = self.enabled != shows
        if self.tree.root != tree.root || self.tree.zoomed != tree.zoomed || !shows {
            reset()
        }
        self.tree = tree
        self.enabled = shows
        self.canMove = canMove
        if eligibilityChanged { host?.setNeedsLayout() }
        if !shows { refreshHandles() }
    }

    func layout() {
        guard let host else { return }
        var nextFrames: [UUID: CGRect] = [:]
        for pane in tree {
            if let frame = host.slotFrame(for: pane) { nextFrames[pane.uuid] = frame }
        }
        if frames != nextFrames, isDragging { reset() }
        frames = nextFrames

        for id in Array(handles.keys) where nextFrames[id] == nil {
            handles.removeValue(forKey: id)?.removeFromSuperview()
        }
        if enabled {
            for pane in tree where handles[pane.uuid] == nil {
                let handle = PaneGrabHandleView(paneID: pane.uuid)
                handle.onPressChanged = { [weak self] pressed in
                    guard let self, self.touchHandlesVisible || self.revealedPaneID != nil else { return }
                    if pressed { self.hideTask?.cancel() }
                    else if !self.isDragging { self.scheduleHide() }
                }
                let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
                pan.maximumNumberOfTouches = 1
                handle.addGestureRecognizer(pan)
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
                handle.addGestureRecognizer(tap)
                host.addSubview(handle)
                handles[pane.uuid] = handle
            }
        }
        refreshHandles()
        host.bringSubviewToFront(preview)
    }

    func revealTouchHandles() {
        guard enabled, !isDragging else { return }
        touchHandlesVisible = true
        refreshHandles()
        scheduleHide()
    }

    /// A touch moved focus to `pane`: its handle shows briefly.
    func revealTouchHandle(for pane: SplitPaneView) {
        guard enabled, !isDragging, !touchHandlesVisible else { return }
        revealedPaneID = pane.uuid
        refreshHandles()
        scheduleHide(after: .seconds(3))
    }

    private func scheduleHide(after delay: Duration = .seconds(5)) {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, !self.isDragging else { return }
            self.touchHandlesVisible = false
            self.revealedPaneID = nil
            self.refreshHandles()
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Observing the reveal band must not suppress terminal mouse tracking.
        gestureRecognizer is UIHoverGestureRecognizer || otherGestureRecognizer is UIHoverGestureRecognizer
    }

    /// Returns true only when Escape belongs to an active pane drag.
    @discardableResult
    func cancelDrag() -> Bool {
        guard isDragging else { return false }
        reset()
        // Cancel the recognizer too: its eventual finger/mouse release must
        // never commit a gesture that Escape already cancelled.
        for handle in handles.values {
            for recognizer in handle.gestureRecognizers ?? [] {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }
        return true
    }

    func reset() {
        hideTask?.cancel()
        hideTask = nil
        source = nil
        target = nil
        touchHandlesVisible = false
        revealedPaneID = nil
        hoveredPaneID = nil
        preview.isHidden = true
        refreshHandles()
    }

    func detach() {
        reset()
        enabled = false
        canMove = false
        tree = SplitTree()
        frames.removeAll()
        for handle in handles.values { handle.removeFromSuperview() }
        handles.removeAll()
        preview.removeFromSuperview()
    }

    private func refreshHandles() {
        guard let host else { return }
        for (id, handle) in handles {
            let pane = tree.first(where: { $0.uuid == id })
            let kind = pane.flatMap { candidate in
                tree.compactMap { PaneMoveEligibility.kind(candidate, $0) }.first
            }
            handle.moveKind = canMove ? kind : nil
            let zoomed = tree.zoomed != nil
            handle.showsZoomed = zoomed
            let revealed = touchHandlesVisible || revealedPaneID == id
            let pinned = Self.pinsHandle && (zoomed || host.focusedPane?.uuid == id)
            let raised = revealed || hoveredPaneID == id || source?.uuid == id
            let visible = enabled && frames[id] != nil && (raised || pinned)
            // At rest the focused pane's handle is only a hint over its text.
            handle.setLevel(!visible ? 0 : raised || zoomed ? 1 : 0.5)
            guard let frame = frames[id] else { continue }
            // A finger gets a full-height target; a pinned or hovered handle
            // takes little more than it draws.
            let width = min(revealed ? 80 : 56, frame.width)
            let height = min(revealed ? 44 : pinned ? 26 : 16, frame.height)
            handle.frame = CGRect(x: frame.midX - width / 2, y: frame.minY, width: width, height: height)
            handle.tintColor = host.highlightColor
            handle.look = host.floatingTheme
            if visible { host.bringSubviewToFront(handle) }
        }
    }

    /// A pointer finds the handle by hovering; a touch screen has no hover, so
    /// the focused pane keeps its handle in view.
    private static var pinsHandle: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, enabled, let host, let handle = recognizer.view as? PaneGrabHandleView,
              let pane = tree.first(where: { $0.uuid == handle.paneID }) else { return }
        if tree.zoomed != nil {
            host.onZoom?(pane)
            return
        }
        let elements = pane.zoomMenuElements() + pane.floatingMenuElements()
        guard !elements.isEmpty else { return }
        hideTask?.cancel()
        handle.presentMenu(UIMenu.contextMenuWithImages(children: elements))
        scheduleHide()
    }

    @objc private func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        guard enabled, !isDragging, let host else { return }
        hoveredPaneID = nil
        if recognizer.state == .began || recognizer.state == .changed {
            let point = recognizer.location(in: host)
            for (id, frame) in frames where frame.contains(point) {
                if point.y <= frame.minY + max(16, frame.height * 0.2) { hoveredPaneID = id }
                break
            }
        }
        refreshHandles()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let host else { return }
        switch recognizer.state {
        case .began:
            guard canMove, let handle = recognizer.view as? PaneGrabHandleView,
                  let pane = tree.first(where: { $0.uuid == handle.paneID }),
                  tree.contains(where: { PaneMoveEligibility.allows(pane, $0) }) else { return }
            source = pane
            hideTask?.cancel()
            hideTask = nil
            refreshHandles()
            updateTarget(at: recognizer.location(in: host))
        case .changed:
            guard isDragging else { return }
            updateTarget(at: recognizer.location(in: host))
        case .ended:
            guard let source else { return }
            updateTarget(at: recognizer.location(in: host))
            let destination = target
            reset()
            if let destination {
                host.onMove?(source, destination.pane, destination.zone)
            }
        case .cancelled, .failed:
            reset()
        default: break
        }
    }

    private func updateTarget(at point: CGPoint) {
        target = nil
        preview.isHidden = true
        guard let source, let host, host.bounds.contains(point) else { return }
        for pane in tree {
            guard let kind = PaneMoveEligibility.kind(source, pane),
                  let frame = frames[pane.uuid],
                  let zone = PaneDropZone.calculate(at: point, in: frame) else { continue }
            target = (pane, zone, kind)
            // A swap ignores the zone, so previewing a half-rect would promise
            // an insert herdr cannot perform.
            preview.frame = kind == .swap ? frame : zone.previewFrame(in: frame)
            preview.backgroundColor = host.highlightColor.withAlphaComponent(0.3)
            preview.isHidden = false
            host.bringSubviewToFront(preview)
            break
        }
    }
}

extension SplitPaneView {
    /// Zoom for a pane's handle and context menu; empty where it cannot zoom.
    func zoomMenuElements() -> [UIMenuElement] {
        guard let host = enclosingSplitHost, host.canZoom(self) else { return [] }
        let zoomed = host.isZoomed
        return [UIAction(
            title: zoomed ? String(localized: "Unzoom Pane") : String(localized: "Zoom Pane"),
            image: UIImage(systemName: zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        ) { [weak self] _ in
            guard let self else { return }
            self.enclosingSplitHost?.onZoom?(self)
        }]
    }
}

private final class PaneGrabHandleView: UIView {
    let paneID: UUID
    var onPressChanged: ((Bool) -> Void)?
    /// nil while the pane has no reachable destination.
    var moveKind: PaneMoveKind? {
        didSet {
            guard moveKind != oldValue else { return }
            accessibilityHint = moveKind == .swap
                ? String(localized: "Drag onto another pane in this tab to swap the two panes.")
                : String(localized: "Drag to an edge of another pane in this tab.")
        }
    }
    /// On a zoomed pane the handle is the way back to the layout.
    var showsZoomed = false {
        didSet {
            guard showsZoomed != oldValue else { return }
            symbol.image = UIImage(systemName: showsZoomed ? "arrow.down.right.and.arrow.up.left" : "ellipsis")
            accessibilityLabel = showsZoomed
                ? String(localized: "Unzoom Pane") : String(localized: "Pane Options")
            applyLook()
            setNeedsLayout()
        }
    }
    /// The tab bar's look, which the pill wears as the minimized chips do.
    var look = FloatingPaneTheme.fallback {
        didSet { if oldValue != look { applyLook() } }
    }
    private let symbol = UIImageView(image: UIImage(systemName: "ellipsis"))
    private let menuAnchor = UIButton(type: .custom)

    init(paneID: UUID) {
        self.paneID = paneID
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Pane Options")
        accessibilityHint = String(localized: "Drag to an edge of another pane in this tab.")
        accessibilityTraits = [.button, .allowsDirectInteraction]
        alpha = 0
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        symbol.isUserInteractionEnabled = false
        symbol.contentMode = .center
        symbol.layer.cornerCurve = .continuous
        symbol.clipsToBounds = true
        addSubview(symbol)
        // The supported way to open a menu from code: a button that owns it.
        menuAnchor.showsMenuAsPrimaryAction = true
        menuAnchor.isAccessibilityElement = false
        addSubview(menuAnchor)
        applyLook()
        registerForTraitChanges([UITraitDisplayScale.self]) { (self: Self, _) in self.applyLook() }
        #if !os(visionOS)
        addInteraction(UIPointerInteraction(delegate: nil))
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = showsZoomed ? CGSize(width: 34, height: 18) : CGSize(width: 30, height: 13)
        symbol.frame = CGRect(x: (bounds.width - size.width) / 2, y: 2, width: size.width, height: size.height)
        symbol.layer.cornerRadius = size.height / 2
        menuAnchor.frame = CGRect(x: bounds.midX, y: symbol.frame.maxY + 2, width: 1, height: 1)
    }

    private func applyLook() {
        let theme = look.theme
        symbol.backgroundColor = UIColor(theme.selectedBackground)
        symbol.layer.borderColor = look.keyline.cgColor
        symbol.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        // Zoomed, the glyph takes the accent: the pane is in a state to leave.
        symbol.tintColor = showsZoomed ? nil : UIColor(theme.tabSecondaryText)
    }

    /// Touches go to the handle's own recognizers, never the menu's anchor.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) == nil ? nil : self
    }

    /// Fades between hidden, a resting hint and full; a hidden handle takes no touches.
    func setLevel(_ level: CGFloat) {
        guard level != alpha else { return }
        UIView.animate(withDuration: level > alpha ? 0.18 : 0.3, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = level
        }
    }

    func presentMenu(_ menu: UIMenu) {
        menuAnchor.menu = menu
        menuAnchor.performPrimaryAction()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onPressChanged?(true)
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        onPressChanged?(false)
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        onPressChanged?(false)
        super.touchesCancelled(touches, with: event)
    }
}
