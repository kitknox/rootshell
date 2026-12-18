import SwiftUI
import UIKit

/// Each pane's handle, a small pill at its top edge: a drag moves the pane,
/// a tap opens the pane menu, and a zoomed pane uses it to return to the
/// layout. Touch users get a compact hint on the focused pane at rest.
/// Panes use a window-local gesture so terminal text/file drops and system
/// tab transfers keep their own interactions.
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
    private var target: (pane: SplitPaneView, zone: PaneDropZone)?
    private var tabTarget: PaneTabMove.Destination?
    private var floatingID: String?
    private let preview = PaneDropPreview()
    #if targetEnvironment(macCatalyst)
    private var cursorToken: UUID?

    private func showGrabCursor(_ visible: Bool) {
        if visible {
            let token = cursorToken ?? UUID()
            cursorToken = token
            CatalystCursorCoordinator.shared.ensure(token, cursor: isDragging ? .closedHand : .openHand)
        } else if let cursorToken {
            CatalystCursorCoordinator.shared.unregister(cursorToken)
            self.cursorToken = nil
        }
    }
    #endif
    private var hideTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?
    private var windowObserver: NSObjectProtocol?

    var isDragging: Bool { source != nil }

    init(host: SplitTreeHostingView) {
        self.host = host
        super.init()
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
        let active = enabled && !tree.contains(where: { $0.isDetachedForFullScreen })
        let shows = active && tree.isSplit
        let canMove = shows && tree.zoomed == nil
        let eligibilityChanged = self.enabled != shows
        if let floatingID {
            let card = tree.floating.first { $0.id == floatingID }
            let previous = self.tree.floating.first { $0.id == floatingID }
            // A fallback title can change on every spinner frame.
            if !active || card == nil || card?.frame != previous?.frame
                || card?.node != previous?.node || card?.fillsWindow != previous?.fillsWindow
                || tree.zoomed != self.tree.zoomed || self.tree.root != tree.root {
                reset()
            }
        } else if self.tree.root != tree.root || self.tree.zoomed != tree.zoomed || !shows {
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
        for pane in tree.root?.leaves() ?? [] {
            if let frame = host.slotFrame(for: pane) { nextFrames[pane.uuid] = frame }
        }
        if frames != nextFrames, isDragging, floatingID == nil { reset() }
        frames = nextFrames

        for id in Array(handles.keys) where nextFrames[id] == nil {
            handles.removeValue(forKey: id)?.removeFromSuperview()
        }
        if enabled {
            for id in nextFrames.keys where handles[id] == nil {
                let handle = PaneGrabHandleView(paneID: id)
                handle.onActivate = { [weak self, weak handle] in
                    guard let handle else { return }
                    self?.openOptions(handle)
                }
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
                handles[id] = handle
            }
        }
        refreshHandles()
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
        tabTarget = nil
        if let id = floatingID {
            floatingID = nil
            host?.cancelFloatingDrag(id: id)
        }
        touchHandlesVisible = false
        revealedPaneID = nil
        hoveredPaneID = nil
        #if targetEnvironment(macCatalyst)
        showGrabCursor(false)
        #endif
        preview.end()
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
    }

    private func refreshHandles() {
        guard let host else { return }
        guard !handles.isEmpty else { return }
        let panes = tree.root?.leaves() ?? []
        for (id, handle) in handles {
            let pane = panes.first(where: { $0.uuid == id })
            let kind = pane.flatMap { candidate in
                panes.lazy.compactMap { PaneMoveEligibility.kind(candidate, $0) }.first
            }
            handle.moveKind = canMove ? kind : nil
            let zoomed = tree.zoomed != nil
            handle.showsZoomed = zoomed
            let revealed = touchHandlesVisible || revealedPaneID == id
            #if targetEnvironment(macCatalyst)
            let pinned = zoomed || UIAccessibility.isVoiceOverRunning
            #else
            let pinned = zoomed || host.focusedPane?.uuid == id
            #endif
            let raised = revealed || hoveredPaneID == id || source?.uuid == id
            let visible = enabled && frames[id] != nil && (raised || pinned)
            // At rest the focused pane's handle is only a hint over its text.
            handle.setLevel(!visible ? 0 : raised || zoomed ? 1 : 0.85)
            guard let frame = frames[id] else { continue }
            // A finger gets a full-height target; a pinned or hovered handle
            // takes little more than it draws.
            let width = min(raised ? 80 : 56, frame.width)
            #if targetEnvironment(macCatalyst)
            let height = min(raised ? 26 : 18, frame.height)
            #else
            let height = min(revealed ? 44 : 26, frame.height)
            #endif
            handle.frame = CGRect(x: frame.midX - width / 2, y: frame.minY, width: width, height: height)
            handle.tintColor = host.highlightColor
            handle.look = host.floatingTheme
            if visible {
                if let cards = host.floatingHost, cards.superview === host {
                    host.insertSubview(handle, belowSubview: cards)
                } else {
                    host.bringSubviewToFront(handle)
                }
            }
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let handle = recognizer.view as? PaneGrabHandleView else { return }
        openOptions(handle)
    }

    private func openOptions(_ handle: PaneGrabHandleView) {
        guard enabled, let host, let pane = tree.first(where: { $0.uuid == handle.paneID }) else { return }
        if tree.zoomed != nil {
            host.onZoom?(pane)
            return
        }
        let elements = pane.moveTabMenuElements() + rearrangeMenu(for: pane)
            + pane.zoomMenuElements() + pane.floatingMenuElements()
        guard !elements.isEmpty else { return }
        hideTask?.cancel()
        handle.presentMenu(UIMenu.contextMenuWithImages(children: elements))
        scheduleHide()
    }

    /// A tap alternative for short splits, precise placement and VoiceOver.
    private func rearrangeMenu(for pane: SplitPaneView) -> [UIMenuElement] {
        guard canMove, let panes = tree.root?.leaves() else { return [] }
        let destinations = panes.filter { PaneMoveEligibility.allows(pane, $0) }
        var items: [UIMenuElement] = []
        for other in destinations {
            let swapOnly = PaneMoveEligibility.kind(pane, other) == .swapOnly
            let actions = PaneDropZone.allCases.filter { !swapOnly || $0 == .swap }.map { zone in
                UIAction(title: zone.title, image: UIImage(systemName: zone.symbol)) {
                    [weak host, weak pane, weak other] _ in
                    guard let pane, let other else { return }
                    host?.onMove?(pane, other, zone)
                }
            }
            if destinations.count == 1 {
                items.append(contentsOf: actions)
            } else {
                let index = (panes.firstIndex(of: other) ?? 0) + 1
                let name = FloatingPanes.title(of: other) ?? String(localized: "Pane")
                items.append(UIMenu(title: "\(index)  ·  \(name)", children: actions))
            }
        }
        guard !items.isEmpty else { return [] }
        return [UIMenu(title: String(localized: "Rearrange Pane"), image: UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right"),
                       children: items)]
    }

    @objc private func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        guard enabled, !isDragging, let host else { return }
        let previous = hoveredPaneID
        hoveredPaneID = nil
        if recognizer.state == .began || recognizer.state == .changed {
            let point = recognizer.location(in: host)
            for (id, frame) in frames where frame.contains(point) {
                if point.y <= frame.minY + max(16, frame.height * 0.2) { hoveredPaneID = id }
                break
            }
        }
        if previous != hoveredPaneID { refreshHandles() }
        #if targetEnvironment(macCatalyst)
        let point = recognizer.location(in: host)
        let overHandle = hoveredPaneID.flatMap { handles[$0] }?.frame.contains(point) == true
        showGrabCursor(canMove && overHandle && host.floatingHost?.hitTest(point, with: nil) == nil)
        #endif
    }

    private func beginDrag(_ pane: SplitPaneView, in host: SplitTreeHostingView) {
        source = pane
        hideTask?.cancel()
        hideTask = nil
        preview.begin(in: host)
        #if targetEnvironment(macCatalyst)
        showGrabCursor(true)
        #endif
        refreshHandles()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let host else { return }
        switch recognizer.state {
        case .began:
            guard canMove, !isDragging, let handle = recognizer.view as? PaneGrabHandleView,
                  let pane = tree.first(where: { $0.uuid == handle.paneID }) else { return }
            beginDrag(pane, in: host)
            updateTarget(at: recognizer.location(in: host))
        case .changed:
            guard isDragging, floatingID == nil else { return }
            updateTarget(at: recognizer.location(in: host))
        case .ended:
            guard let source, floatingID == nil else { return }
            updateTarget(at: recognizer.location(in: host))
            let destination = target
            let tab = tabTarget
            reset()
            if let tab {
                host.tabMove?.perform(source, tab)
            } else if let destination {
                host.onMove?(source, destination.pane, destination.zone)
            }
        case .cancelled, .failed:
            if floatingID == nil { reset() }
        default: break
        }
    }

    private func updateTarget(at point: CGPoint) {
        target = nil
        tabTarget = nil
        guard let source, let host else { return }
        if let hit = preview.tab(at: point, in: host, pane: source) {
            if hit.accepts { tabTarget = hit.destination }
            return
        }
        guard host.bounds.contains(point), host.floatingHost?.hitTest(point, with: nil) == nil
        else { preview.clear(); return }
        for pane in tree {
            guard let frame = frames[pane.uuid], let kind = PaneMoveEligibility.kind(source, pane),
                  let edge = PaneDropZone.calculate(at: point, in: frame) else { continue }
            let zone: PaneDropZone = kind == .swapOnly ? .swap : edge
            target = (pane, zone)
            preview.show(in: host, frame: zone.previewFrame(in: frame), label: zone.title, target: .pane(pane.uuid, zone))
            return
        }
        preview.clear()
    }

    /// Track the finger in host coordinates, independent of the card's
    /// clamped frame. A drop outside the tabs remains an ordinary card drag.
    func dragCard(_ id: String, pane: SplitPaneView?, at point: CGPoint, phase: UIGestureRecognizer.State) -> Bool {
        guard let host else { return false }
        if phase == .began, !isDragging, host.isActiveTab, host.allowsPaneRearrangement, let pane {
            floatingID = id
            beginDrag(pane, in: host)
        }
        guard floatingID == id, let source else { return false }
        let hit = preview.tab(at: point, in: host, pane: source)
        if hit == nil { preview.clear() }
        if phase == .ended, let hit {
            reset()
            if hit.accepts { host.tabMove?.perform(source, hit.destination) }
            return true
        }
        if phase == .ended || phase == .cancelled || phase == .failed {
            floatingID = nil
            reset()
        }
        return false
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
    var onActivate: (() -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    /// nil while the pane has no reachable destination.
    var moveKind: PaneMoveKind? {
        didSet {
            guard moveKind != oldValue else { return }
            accessibilityHint = moveKind == .swapOnly
                ? String(localized: "Drag onto a pane to swap, or onto a tab to move.")
                : String(localized: "Tap for options. Drag to a pane edge to move, its center to swap, or a tab to move there.")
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
        accessibilityHint = String(localized: "Tap for options. Drag to a pane edge to move, its center to swap, or a tab to move there.")
        accessibilityTraits = .button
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

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let raised = showsZoomed || alpha == 1
        let size = raised ? CGSize(width: 42, height: 20) : CGSize(width: 34, height: 11)
        symbol.frame = CGRect(x: (bounds.width - size.width) / 2, y: raised ? 2 : 0, width: size.width, height: size.height)
        symbol.layer.cornerRadius = size.height / 2
        menuAnchor.frame = CGRect(x: bounds.midX, y: symbol.frame.maxY + 2, width: 1, height: 1)
    }

    private func applyLook() {
        let theme = look.theme
        menuAnchor.overrideUserInterfaceStyle = theme.isLight ? .light : .dark
        symbol.backgroundColor = UIColor(theme.selectedBackground)
        symbol.layer.borderColor = UIColor(theme.tabSecondaryText).withAlphaComponent(0.55).cgColor
        symbol.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
        // Zoomed, the glyph takes the accent: the pane is in a state to leave.
        symbol.tintColor = showsZoomed ? nil : UIColor(theme.tabText)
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
            self.setNeedsLayout()
            self.layoutIfNeeded()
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
