//
//  TabPreviewMirrorView.swift
//  rootshell
//
//  A live, scaled picture of one tab's panes without touching the panes:
//  every terminal pane's renderer layer holds the current frame's IOSurface
//  in `contents`, so a mirror CALayer assigned the same `contents` shows the
//  live pixels at no extra GPU cost. Resizing the real TerminalView would
//  SIGWINCH the shell; mirroring never changes any pane's frame.
//

import UIKit

@MainActor
final class TabPreviewMirrorView: UIView {
    weak var tab: TabModel? {
        didSet { if tab !== oldValue { rebuild() } }
    }

    /// Text Above Effect leaves frames glyph-only: paint each pane's own
    /// background (host tint included) beneath its pixels.
    var fillsPaneBackgrounds = false

    private final class PaneMirror {
        let layer = CALayer()
        /// Remote screens, followed live from their own layers.
        var live: PaneLayerMirror?
        /// Other panes without a renderer, pictured about twice a second.
        var vncSnapshot: UIView?
        var lastVNCSnapshotAt: CFTimeInterval = 0
        var placeholder: CALayer?
    }

    private var mirrors: [ObjectIdentifier: PaneMirror] = [:]
    /// Mirrors bottom to top: the layout, then floating panes back to front.
    private var stackOrder: [ObjectIdentifier] = []
    /// Minimized floating panes wait as capsules in the tab's corner.
    private var taskbarSnapshot: UIView?
    private var lastTaskbarSnapshotAt: CFTimeInterval = 0
    /// Shown where a pane has no frame yet (fresh surface, VNC without a snapshot).
    private let placeholderSymbol = "terminal"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        sync()
    }

    /// Bytes `tab`'s renderers hold while awake: a three-deep swap chain of
    /// 32-bit targets at each terminal's drawable size.
    static func rendererCost(of tab: TabModel) -> Int {
        tab.splitTree.terminalLeaves.reduce(0) { total, terminal in
            let scale = max(terminal.contentScaleFactor, 1)
            let size = terminal.bounds.size
            return total + Int(size.width * scale) * Int(size.height * scale) * 4 * 3
        }
    }

    /// Refresh geometry and contents. Cheap when nothing changed: called every
    /// display-link tick while the exposé is visible.
    func sync() {
        guard !Ghostty.isSecureDrawProhibitedAtomic else { return }
        // A zoomed pane leaves the others outside the host, so find it from
        // any hosted pane and picture only the panes inside it. With every
        // pane minimized none is hosted, but the taskbar still shows.
        guard let tab,
              let host = tab.splitTree.lazy.compactMap(\.enclosingSplitHost).first
                ?? SplitTreeHostingView.hostsByTab.object(forKey: tab.id as NSUUID) else {
            removeAllMirrors()
            return
        }
        let hostSize = host.bounds.size
        guard hostSize.width > 0, hostSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let scaleX = bounds.width / hostSize.width
        let scaleY = bounds.height / hostSize.height

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var seen: Set<ObjectIdentifier> = []
        var order: [ObjectIdentifier] = []
        for pane in tab.splitTree where pane.enclosingSplitHost === host {
            let key = ObjectIdentifier(pane)
            seen.insert(key)
            order.append(key)
            let mirror = mirrors[key] ?? makeMirror(for: key)
            // A floating pane reads as raised over the layout, as its card does.
            let floats = tab.splitTree.floatingLayer(containing: pane).map { !$0.fillsWindow } ?? false
            let rim: CGFloat = floats ? 1 / max(traitCollection.displayScale, 1) : 0
            if mirror.layer.borderWidth != rim {
                mirror.layer.borderWidth = rim
                mirror.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
            }

            // Where the pane's picture actually sits inside the tab, in host coords.
            let sourceRect: CGRect
            if let terminal = pane.asTerminal, let source = terminal.rendererLayer {
                sourceRect = source.convert(source.bounds, to: host.layer)
                if let contents = source.contents {
                    // Re-assign every tick even when it's the same IOSurface:
                    // the renderer draws into it in place, and CA only
                    // re-reads the pixels when `contents` is set (the core's
                    // own layer does the same per frame).
                    mirror.layer.contents = contents
                    if mirror.layer.contentsScale != source.contentsScale {
                        mirror.layer.contentsScale = source.contentsScale
                    }
                    if mirror.layer.isGeometryFlipped != source.isGeometryFlipped {
                        mirror.layer.isGeometryFlipped = source.isGeometryFlipped
                    }
                    mirror.placeholder?.removeFromSuperlayer()
                    mirror.placeholder = nil
                }
                let paneFill = fillsPaneBackgrounds
                    ? terminal.paneBackgroundColor?.withAlphaComponent(TransparencyManager.shared.effectiveBackgroundOpacity)
                    : terminal.backgroundColor
                mirror.layer.backgroundColor = paneFill?.cgColor ?? backgroundColor?.cgColor
            } else if PaneLayerMirror.canMirror(pane) {
                sourceRect = pane.convert(pane.bounds, to: host)
                if mirror.live == nil {
                    let live = PaneLayerMirror()
                    mirror.layer.addSublayer(live.layer)
                    mirror.layer.backgroundColor = UIColor.black.cgColor
                    mirror.live = live
                }
            } else {
                sourceRect = pane.convert(pane.bounds, to: host)
                refreshVNCSnapshot(for: pane, mirror: mirror)
            }

            let frame = CGRect(
                x: sourceRect.minX * scaleX,
                y: sourceRect.minY * scaleY,
                width: sourceRect.width * scaleX,
                height: sourceRect.height * scaleY
            )
            mirror.layer.frame = frame
            mirror.vncSnapshot?.frame = frame
            if let live = mirror.live {
                live.layer.frame = mirror.layer.bounds
                live.sync(pane: pane, scaleX: scaleX, scaleY: scaleY)
                // No shareable picture yet (connecting, a CGImage fallback):
                // picture the pane as before, over the live layers.
                if live.showsPicture {
                    mirror.vncSnapshot?.removeFromSuperview()
                    mirror.vncSnapshot = nil
                    mirror.lastVNCSnapshotAt = 0
                } else {
                    refreshVNCSnapshot(for: pane, mirror: mirror)
                    mirror.vncSnapshot?.frame = frame
                }
            }
            if mirror.layer.contents == nil, mirror.vncSnapshot == nil, mirror.live == nil {
                ensurePlaceholder(mirror, in: frame)
            }
            mirror.placeholder?.position = CGPoint(x: frame.midX, y: frame.midY)
        }

        for key in Array(mirrors.keys) where !seen.contains(key) {
            guard let mirror = mirrors.removeValue(forKey: key) else { continue }
            removeMirror(mirror)
        }
        restack(order)
        syncMinimizedTaskbar(of: host, scaleX: scaleX, scaleY: scaleY)
    }

    /// Pictures the tab's minimized capsules over its panes, about twice a
    /// second as VNC panes are: they are views, not renderer frames.
    private func syncMinimizedTaskbar(of host: UIView, scaleX: CGFloat, scaleY: CGFloat) {
        guard let bar = (host as? SplitTreeHostingView)?.floatingTaskbar, bar.window != nil else {
            taskbarSnapshot?.removeFromSuperview()
            taskbarSnapshot = nil
            return
        }
        let now = CACurrentMediaTime()
        if taskbarSnapshot == nil || now - lastTaskbarSnapshotAt > 0.5,
           let snapshot = bar.snapshotView(afterScreenUpdates: false) {
            lastTaskbarSnapshotAt = now
            snapshot.isUserInteractionEnabled = false
            taskbarSnapshot?.removeFromSuperview()
            taskbarSnapshot = snapshot
            addSubview(snapshot)
        }
        guard let snapshot = taskbarSnapshot else { return }
        let rect = bar.convert(bar.bounds, to: host)
        snapshot.frame = CGRect(x: rect.minX * scaleX, y: rect.minY * scaleY,
                                width: rect.width * scaleX, height: rect.height * scaleY)
        // Restacked mirror layers can land above it.
        if layer.sublayers?.last !== snapshot.layer {
            snapshot.removeFromSuperview()
            addSubview(snapshot)
        }
    }

    /// Mirrors are created as panes appear, so a pane floated later can sit
    /// under the layout. Stack them as the tab does whenever that changes.
    private func restack(_ order: [ObjectIdentifier]) {
        guard order != stackOrder else { return }
        stackOrder = order
        for key in order {
            guard let mirror = mirrors[key] else { continue }
            layer.addSublayer(mirror.layer)
            if let placeholder = mirror.placeholder { layer.addSublayer(placeholder) }
            if let snapshot = mirror.vncSnapshot { bringSubviewToFront(snapshot) }
        }
    }

    private func makeMirror(for key: ObjectIdentifier) -> PaneMirror {
        let mirror = PaneMirror()
        // `.resize` maps the source layer's bounds (exactly the IOSurface) onto
        // the scaled mirror frame; the source itself uses top-left gravity.
        mirror.layer.contentsGravity = .resize
        mirror.layer.minificationFilter = .trilinear
        mirror.layer.masksToBounds = true
        layer.addSublayer(mirror.layer)
        mirrors[key] = mirror
        return mirror
    }

    private func ensurePlaceholder(_ mirror: PaneMirror, in frame: CGRect) {
        guard mirror.placeholder == nil else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
        guard let image = UIImage(systemName: placeholderSymbol, withConfiguration: config)?
            .withTintColor(.white.withAlphaComponent(0.3), renderingMode: .alwaysOriginal) else { return }
        let symbol = CALayer()
        symbol.contents = image.cgImage
        symbol.contentsGravity = .resizeAspect
        symbol.bounds = CGRect(origin: .zero, size: image.size)
        symbol.position = CGPoint(x: frame.midX, y: frame.midY)
        layer.addSublayer(symbol)
        mirror.placeholder = symbol
    }

    /// A pane with nothing to follow live is pictured at ~2 Hz.
    private func refreshVNCSnapshot(for pane: SplitPaneView, mirror: PaneMirror) {
        let now = CACurrentMediaTime()
        guard now - mirror.lastVNCSnapshotAt > 0.5 else { return }
        mirror.lastVNCSnapshotAt = now
        guard let snapshot = pane.snapshotView(afterScreenUpdates: false) else { return }
        snapshot.isUserInteractionEnabled = false
        snapshot.contentMode = .scaleToFill
        mirror.vncSnapshot?.removeFromSuperview()
        mirror.vncSnapshot = snapshot
        addSubview(snapshot)
        // On top of every pane now; restack to put it back in its pane's place.
        stackOrder.removeAll()
        mirror.placeholder?.removeFromSuperlayer()
        mirror.placeholder = nil
    }

    private func rebuild() {
        removeAllMirrors()
        setNeedsLayout()
    }

    /// Drop every reference to the source frame immediately. Removing a layer
    /// from the hierarchy is not sufficient: Core Animation can keep the
    /// IOSurface assigned to `contents` alive after the preview disappears.
    func releaseContents() {
        tab = nil
        removeAllMirrors()
    }

    private func removeMirror(_ mirror: PaneMirror) {
        mirror.layer.contents = nil
        mirror.live?.releaseContents()
        mirror.live = nil
        mirror.layer.removeFromSuperlayer()
        mirror.vncSnapshot?.removeFromSuperview()
        mirror.vncSnapshot = nil
        mirror.placeholder?.contents = nil
        mirror.placeholder?.removeFromSuperlayer()
        mirror.placeholder = nil
    }

    private func removeAllMirrors() {
        guard !Ghostty.isSecureDrawProhibitedAtomic else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for mirror in mirrors.values {
            removeMirror(mirror)
        }
        mirrors.removeAll()
        stackOrder.removeAll()
        taskbarSnapshot?.removeFromSuperview()
        taskbarSnapshot = nil
    }
}
