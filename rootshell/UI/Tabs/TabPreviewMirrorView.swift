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

    /// Mirror pane chrome from the source split host: active focus borders,
    /// split dividers, rounded pane corners, card hairline rims, and card gap
    /// backdrop. Enabled on external displays; left off for compact tab thumbnails.
    var isExternalDisplay = false

    private final class PaneMirror {
        /// Stationary clip/chrome container (matches TerminalScrollView / pane bounds).
        let containerLayer = CALayer()
        /// Paints only the exposed strip during a rubber-band overscroll so it
        /// never stacks beneath a translucent renderer.
        var overscrollFillLayer: CAShapeLayer?
        /// Live pixels layer (IOSurface or live remote screen), positioned inside
        /// `containerLayer` so rubber-band overscroll moves pixels without moving borders.
        let layer = CALayer()
        /// Remote screens, followed live from their own layers.
        var live: PaneLayerMirror?
        var browser: BrowserPaneMirror?
        /// Stable container for snapshots of browser panes and remote fallbacks.
        var snapshotContainer: UIView?
        var lastSnapshotAt: CFTimeInterval = 0
        var lastSnapshotBorderWidth: CGFloat = 0
        var lastSnapshotBorderColor: CGColor?
        var placeholder: CALayer?
    }

    private final class FloatingGroupMirror {
        /// View-backed clip container so both layer mirrors and VNC snapshot
        /// subviews share the group's rounded clip and card fill.
        let clipView = UIView()
        let borderLayer = CALayer()
    }

    private struct CardRimState: Equatable {
        var cards: [CGRect]
        var color: CGColor
        var lineWidth: CGFloat
        var cornerRadius: CGFloat
    }

    private struct CardBackdropState: Equatable {
        var bounds: CGRect
        var cards: [CGRect]
        var color: CGColor
        var cornerRadius: CGFloat
    }

    private struct FloatingGroupStack: Equatable {
        var id: String
        var panes: [ObjectIdentifier]
    }

    private struct StackSignature: Equatable {
        var docked: [ObjectIdentifier]
        var floatingGroups: [FloatingGroupStack]
        var ungroupedFloating: [ObjectIdentifier]
    }

    private var mirrors: [ObjectIdentifier: PaneMirror] = [:]
    private var floatingGroups: [String: FloatingGroupMirror] = [:]
    private var lastStackSignature: StackSignature?
    /// Even-odd gap backdrop behind docked rounded cards.
    private var cardBackdropLayer: CAShapeLayer?
    private var lastCardBackdropState: CardBackdropState?
    /// Mirrored split divider lines (square panes), above docked panes.
    private var dividerLayers: [CALayer] = []
    /// Mirrored top-lit hairline rims (rounded panes), above docked panes.
    private var cardRimView: CardRimView?
    private var lastCardRimState: CardRimState?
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
    func sync(refreshSnapshots: Bool = false) {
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
        let scale = min(scaleX, scaleY)
        let splitHost = host as? SplitTreeHostingView

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var seen: Set<ObjectIdentifier> = []
        var dockedOrder: [ObjectIdentifier] = []
        var ungroupedFloatingOrder: [ObjectIdentifier] = []
        var floatingGroupOrder: [String] = []
        var floatingGroupPanes: [String: [ObjectIdentifier]] = [:]
        var floatingGroupOrigin: [String: CGPoint] = [:]
        var dockedCardFrames: [CGRect] = []
        var rimmedCardFrames: [CGRect] = []

        if isExternalDisplay, let splitHost {
            for floating in tab.splitTree.floating {
                guard let info = splitHost.mirroredFloatingGroup(id: floating.id) else { continue }
                let group = floatingGroups[floating.id] ?? makeFloatingGroup(id: floating.id)
                let groupFrame = CGRect(
                    x: info.contentFrame.minX * scaleX,
                    y: info.contentFrame.minY * scaleY,
                    width: info.contentFrame.width * scaleX,
                    height: info.contentFrame.height * scaleY
                )
                let groupRadius = info.cornerRadius * scale
                let groupBorderWidth: CGFloat
                let groupBorderColor: CGColor?
                if info.fillsWindow {
                    groupBorderWidth = 0
                    groupBorderColor = nil
                } else if info.borderWidth > 0 {
                    groupBorderWidth = info.borderWidth * scale
                    groupBorderColor = info.borderColor
                } else {
                    groupBorderWidth = 1 / max(traitCollection.displayScale, 1)
                    groupBorderColor = info.borderColor ?? UIColor.white.withAlphaComponent(0.35).cgColor
                }
                if group.clipView.frame != groupFrame { group.clipView.frame = groupFrame }
                if group.clipView.layer.cornerRadius != groupRadius {
                    group.clipView.layer.cornerRadius = groupRadius
                    group.clipView.layer.cornerCurve = .continuous
                }
                if group.clipView.layer.backgroundColor != info.fillColor {
                    group.clipView.layer.backgroundColor = info.fillColor
                }
                if group.borderLayer.frame != groupFrame { group.borderLayer.frame = groupFrame }
                applyChrome(to: group.borderLayer, cornerRadius: groupRadius,
                            borderWidth: groupBorderWidth, borderColor: groupBorderColor)
                floatingGroupOrder.append(floating.id)
                floatingGroupOrigin[floating.id] = groupFrame.origin
            }
        }

        for pane in tab.splitTree where pane.enclosingSplitHost === host {
            let key = ObjectIdentifier(pane)
            seen.insert(key)
            let floatingLayer = tab.splitTree.floatingLayer(containing: pane)
            let groupID = (isExternalDisplay && floatingLayer != nil && floatingGroupOrigin[floatingLayer!.id] != nil)
                ? floatingLayer!.id
                : nil
            if let groupID {
                floatingGroupPanes[groupID, default: []].append(key)
            } else if floatingLayer != nil {
                ungroupedFloatingOrder.append(key)
            } else {
                dockedOrder.append(key)
            }
            let mirror = mirrors[key] ?? makeMirror(for: key)
            // A floating pane reads as raised over the layout, as its card does.
            let floats = floatingLayer.map { !$0.fillsWindow } ?? false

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
            } else if isExternalDisplay, let browser = pane as? BrowserPaneView {
                sourceRect = pane.convert(pane.bounds, to: host)
                let preview = mirror.browser ?? BrowserPaneMirror(layer: mirror.layer)
                mirror.browser = preview
                mirror.layer.backgroundColor = browser.backgroundColor?.resolvedColor(with: browser.traitCollection).cgColor
                preview.sync(pane: browser, scaleX: scaleX, scaleY: scaleY, displayScale: traitCollection.displayScale)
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
                refreshSnapshot(for: pane, mirror: mirror, force: refreshSnapshots)
            }

            let containerRect: CGRect
            let borderWidth: CGFloat
            let borderColor: CGColor?
            let cornerRadius: CGFloat
            if isExternalDisplay, let splitHost {
                if groupID != nil {
                    // Chrome (clip, corners, focus border) is drawn once on the floating group.
                    containerRect = splitHost.mirroredFloatingPaneFrame(for: pane)
                    cornerRadius = 0
                    borderWidth = 0
                    borderColor = nil
                } else {
                    let chrome = splitHost.mirroredDockedChrome(for: pane)
                    containerRect = chrome.containerFrame
                    cornerRadius = chrome.cornerRadius * scale
                    borderWidth = chrome.borderWidth * scale
                    borderColor = chrome.borderColor
                    let scaledContainer = CGRect(
                        x: containerRect.minX * scaleX,
                        y: containerRect.minY * scaleY,
                        width: containerRect.width * scaleX,
                        height: containerRect.height * scaleY
                    )
                    if chrome.cornerRadius > 0 {
                        dockedCardFrames.append(scaledContainer)
                    }
                    if chrome.showsCardRim {
                        rimmedCardFrames.append(scaledContainer)
                    }
                }
            } else {
                containerRect = sourceRect
                cornerRadius = 0
                borderWidth = floats ? 1 / max(traitCollection.displayScale, 1) : 0
                borderColor = floats ? UIColor.white.withAlphaComponent(0.35).cgColor : nil
            }

            let containerFrame = CGRect(
                x: containerRect.minX * scaleX,
                y: containerRect.minY * scaleY,
                width: containerRect.width * scaleX,
                height: containerRect.height * scaleY
            )
            let localContainerFrame: CGRect
            if let groupID, let origin = floatingGroupOrigin[groupID] {
                localContainerFrame = containerFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            } else {
                localContainerFrame = containerFrame
            }
            if mirror.containerLayer.frame != localContainerFrame {
                mirror.containerLayer.frame = localContainerFrame
            }
            applyChrome(to: mirror.containerLayer, cornerRadius: cornerRadius,
                        borderWidth: borderWidth, borderColor: borderColor)

            let contentFrame = CGRect(
                x: (sourceRect.minX - containerRect.minX) * scaleX,
                y: (sourceRect.minY - containerRect.minY) * scaleY,
                width: sourceRect.width * scaleX,
                height: sourceRect.height * scaleY
            )
            if mirror.layer.frame != contentFrame {
                mirror.layer.frame = contentFrame
            }
            // Paint only the strip uncovered by a rubber-band pull so the fill
            // never stacks beneath a translucent terminal.
            let containerBounds = mirror.containerLayer.bounds
            let isOverscrolled = abs(contentFrame.minX) > 0.5 || abs(contentFrame.minY) > 0.5
                || abs(contentFrame.width - containerBounds.width) > 0.5
                || abs(contentFrame.height - containerBounds.height) > 0.5
            if isOverscrolled, let terminal = pane.asTerminal {
                let opacity = fillsPaneBackgrounds
                    ? TransparencyManager.shared.effectiveBackgroundOpacity
                    : TransparencyManager.shared.terminalSurfaceOpacity
                let fill = terminal.paneBackgroundColor?.withAlphaComponent(opacity).cgColor
                let overscroll = mirror.overscrollFillLayer ?? {
                    let layer = CAShapeLayer()
                    layer.fillRule = .evenOdd
                    mirror.containerLayer.insertSublayer(layer, at: 0)
                    mirror.overscrollFillLayer = layer
                    return layer
                }()
                overscroll.isHidden = false
                overscroll.frame = containerBounds
                let path = UIBezierPath(rect: containerBounds)
                path.append(UIBezierPath(rect: contentFrame))
                overscroll.path = path.cgPath
                overscroll.fillColor = fill
            } else {
                mirror.overscrollFillLayer?.isHidden = true
            }

            if let live = mirror.live {
                live.layer.frame = mirror.layer.bounds
                live.sync(pane: pane, scaleX: scaleX, scaleY: scaleY)
                // No shareable picture yet (connecting, a CGImage fallback):
                // picture the pane as before, over the live layers.
                if live.showsPicture {
                    mirror.snapshotContainer?.removeFromSuperview()
                    mirror.snapshotContainer = nil
                    mirror.lastSnapshotAt = 0
                } else {
                    refreshSnapshot(for: pane, mirror: mirror, force: refreshSnapshots)
                }
            }
            if let snapshot = mirror.snapshotContainer {
                let snapshotParent: UIView = groupID.flatMap { floatingGroups[$0]?.clipView } ?? self
                if snapshot.superview !== snapshotParent {
                    snapshotParent.addSubview(snapshot)
                    lastStackSignature = nil
                }
                snapshot.frame = localContainerFrame
                // A docked non-terminal pane owns its focus border directly, so
                // snapshotView already captured it; don't paint a second border over it.
                let snapshotCapturedBorder = pane.layer.borderWidth > 0
                applyChrome(to: snapshot.layer, cornerRadius: cornerRadius,
                            borderWidth: snapshotCapturedBorder ? 0 : borderWidth,
                            borderColor: snapshotCapturedBorder ? nil : borderColor,
                            clipWhenRounded: true)
            }
            if mirror.layer.contents == nil, mirror.snapshotContainer == nil, mirror.live == nil, mirror.browser == nil {
                ensurePlaceholder(mirror)
            }
            mirror.placeholder?.position = CGPoint(x: mirror.containerLayer.bounds.midX,
                                                   y: mirror.containerLayer.bounds.midY)
        }

        for key in Array(mirrors.keys) where !seen.contains(key) {
            guard let mirror = mirrors.removeValue(forKey: key) else { continue }
            removeMirror(mirror)
        }
        let activeGroupIDs = Set(floatingGroupOrder)
        for id in Array(floatingGroups.keys) where !activeGroupIDs.contains(id) {
            guard let group = floatingGroups.removeValue(forKey: id) else { continue }
            group.clipView.removeFromSuperview()
            group.borderLayer.removeFromSuperlayer()
            lastStackSignature = nil
        }

        syncCardBackdrop(of: splitHost, frames: dockedCardFrames, scale: scale)
        syncDividers(of: splitHost, scaleX: scaleX, scaleY: scaleY)
        syncCardRims(of: splitHost, frames: rimmedCardFrames, scale: scale)
        let groupStacks = floatingGroupOrder.map {
            FloatingGroupStack(id: $0, panes: floatingGroupPanes[$0] ?? [])
        }
        restack(StackSignature(docked: dockedOrder, floatingGroups: groupStacks,
                               ungroupedFloating: ungroupedFloatingOrder))
        syncMinimizedTaskbar(of: host, scaleX: scaleX, scaleY: scaleY, force: refreshSnapshots)
    }

    private func applyChrome(
        to target: CALayer,
        cornerRadius: CGFloat,
        borderWidth: CGFloat,
        borderColor: CGColor?,
        clipWhenRounded: Bool = false
    ) {
        if target.cornerRadius != cornerRadius {
            target.cornerRadius = cornerRadius
            target.cornerCurve = .continuous
            if clipWhenRounded { target.masksToBounds = cornerRadius > 0 }
        }
        if target.borderWidth != borderWidth { target.borderWidth = borderWidth }
        if target.borderColor != borderColor { target.borderColor = borderColor }
    }

    private func syncCardBackdrop(of host: SplitTreeHostingView?, frames: [CGRect], scale: CGFloat) {
        guard isExternalDisplay, let gapColor = host?.mirroredCardBackdropColor else {
            cardBackdropLayer?.isHidden = true
            lastCardBackdropState = nil
            return
        }
        let backdrop: CAShapeLayer
        if let existing = cardBackdropLayer {
            backdrop = existing
        } else {
            backdrop = CAShapeLayer()
            backdrop.fillRule = .evenOdd
            layer.insertSublayer(backdrop, at: 0)
            cardBackdropLayer = backdrop
            lastStackSignature = nil
        }
        backdrop.isHidden = false
        let radius = PaneCardStyle.cornerRadius * scale
        let state = CardBackdropState(bounds: bounds, cards: frames, color: gapColor.cgColor, cornerRadius: radius)
        guard state != lastCardBackdropState else { return }
        lastCardBackdropState = state
        backdrop.frame = bounds
        let path = UIBezierPath(rect: bounds)
        for card in frames {
            path.append(UIBezierPath(roundedRect: card, cornerRadius: radius))
        }
        backdrop.path = path.cgPath
        backdrop.fillColor = gapColor.cgColor
    }

    private func syncDividers(of host: SplitTreeHostingView?, scaleX: CGFloat, scaleY: CGFloat) {
        let dividers = isExternalDisplay ? (host?.mirroredDividers() ?? []) : []
        var created = false
        while dividerLayers.count < dividers.count {
            let divider = CALayer()
            layer.addSublayer(divider)
            dividerLayers.append(divider)
            created = true
        }
        for (index, dividerLayer) in dividerLayers.enumerated() {
            guard index < dividers.count else {
                dividerLayer.isHidden = true
                continue
            }
            let divider = dividers[index]
            dividerLayer.isHidden = false
            let rect = CGRect(
                x: divider.frame.minX * scaleX,
                y: divider.frame.minY * scaleY,
                width: divider.frame.width * scaleX,
                height: divider.frame.height * scaleY
            )
            if dividerLayer.frame != rect { dividerLayer.frame = rect }
            if dividerLayer.backgroundColor != divider.color { dividerLayer.backgroundColor = divider.color }
        }
        if created { lastStackSignature = nil }
    }

    private func syncCardRims(of host: SplitTreeHostingView?, frames: [CGRect], scale: CGFloat) {
        guard isExternalDisplay, let host, !frames.isEmpty else {
            cardRimView?.isHidden = true
            lastCardRimState = nil
            return
        }
        let rim: CardRimView
        if let existing = cardRimView {
            rim = existing
        } else {
            rim = CardRimView()
            addSubview(rim)
            cardRimView = rim
            lastStackSignature = nil
        }
        rim.isHidden = false
        if rim.frame != bounds { rim.frame = bounds }
        let color = host.mirroredCardRimColor
        let lineWidth = 1 / max(1, traitCollection.displayScale)
        let radius = PaneCardStyle.cornerRadius * scale
        let state = CardRimState(cards: frames, color: color.cgColor, lineWidth: lineWidth, cornerRadius: radius)
        guard state != lastCardRimState else { return }
        lastCardRimState = state
        rim.update(cards: frames, color: color, lineWidth: lineWidth,
                   opening: nil, openingEdgeY: 0, cornerRadius: radius)
    }

    /// Pictures the minimized capsules above their panes.
    private func syncMinimizedTaskbar(of host: UIView, scaleX: CGFloat, scaleY: CGFloat, force: Bool) {
        guard let bar = (host as? SplitTreeHostingView)?.floatingTaskbar, bar.window != nil else {
            taskbarSnapshot?.removeFromSuperview()
            taskbarSnapshot = nil
            return
        }
        let now = CACurrentMediaTime()
        if force || taskbarSnapshot == nil || now - lastTaskbarSnapshotAt > 0.5,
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
    /// under the layout. Stack them as the tab does whenever that changes:
    /// gap backdrop, docked panes, card rims and split dividers, floating groups.
    private func restack(_ signature: StackSignature) {
        guard signature != lastStackSignature else { return }
        lastStackSignature = signature
        if let cardBackdropLayer { layer.addSublayer(cardBackdropLayer) }
        for key in signature.docked {
            guard let mirror = mirrors[key] else { continue }
            layer.addSublayer(mirror.containerLayer)
            if let snapshot = mirror.snapshotContainer { bringSubviewToFront(snapshot) }
        }
        if let cardRimView { bringSubviewToFront(cardRimView) }
        for divider in dividerLayers { layer.addSublayer(divider) }
        for groupStack in signature.floatingGroups {
            guard let group = floatingGroups[groupStack.id] else { continue }
            bringSubviewToFront(group.clipView)
            for key in groupStack.panes {
                guard let mirror = mirrors[key] else { continue }
                group.clipView.layer.addSublayer(mirror.containerLayer)
                if let snapshot = mirror.snapshotContainer {
                    if snapshot.superview !== group.clipView { group.clipView.addSubview(snapshot) }
                    group.clipView.bringSubviewToFront(snapshot)
                }
            }
            layer.addSublayer(group.borderLayer)
        }
        for key in signature.ungroupedFloating {
            guard let mirror = mirrors[key] else { continue }
            layer.addSublayer(mirror.containerLayer)
            if let snapshot = mirror.snapshotContainer {
                if snapshot.superview !== self { addSubview(snapshot) }
                bringSubviewToFront(snapshot)
            }
        }
    }

    private func makeFloatingGroup(id: String) -> FloatingGroupMirror {
        let group = FloatingGroupMirror()
        group.clipView.isUserInteractionEnabled = false
        group.clipView.clipsToBounds = true
        addSubview(group.clipView)
        layer.addSublayer(group.borderLayer)
        floatingGroups[id] = group
        lastStackSignature = nil
        return group
    }

    private func makeMirror(for key: ObjectIdentifier) -> PaneMirror {
        let mirror = PaneMirror()
        mirror.containerLayer.masksToBounds = true
        // `.resize` maps the source layer's bounds (exactly the IOSurface) onto
        // the scaled mirror frame; the source itself uses top-left gravity.
        mirror.layer.contentsGravity = .resize
        mirror.layer.minificationFilter = .trilinear
        mirror.layer.masksToBounds = true
        mirror.containerLayer.addSublayer(mirror.layer)
        layer.addSublayer(mirror.containerLayer)
        mirrors[key] = mirror
        return mirror
    }

    private func ensurePlaceholder(_ mirror: PaneMirror) {
        guard mirror.placeholder == nil else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 28, weight: .light)
        guard let image = UIImage(systemName: placeholderSymbol, withConfiguration: config)?
            .withTintColor(.white.withAlphaComponent(0.3), renderingMode: .alwaysOriginal) else { return }
        let symbol = CALayer()
        symbol.contents = image.cgImage
        symbol.contentsGravity = .resizeAspect
        symbol.bounds = CGRect(origin: .zero, size: image.size)
        symbol.position = CGPoint(x: mirror.containerLayer.bounds.midX,
                                  y: mirror.containerLayer.bounds.midY)
        mirror.containerLayer.addSublayer(symbol)
        mirror.placeholder = symbol
    }

    /// Remote fallbacks and thumbnails use a picture of the whole pane.
    /// Thumbnails refresh at ~2 Hz or when the focus border changes.
    private func refreshSnapshot(for pane: SplitPaneView, mirror: PaneMirror, force: Bool) {
        let now = CACurrentMediaTime()
        let borderChanged = pane.layer.borderWidth != mirror.lastSnapshotBorderWidth
            || pane.layer.borderColor != mirror.lastSnapshotBorderColor
        guard force || borderChanged || now - mirror.lastSnapshotAt > 0.5 else { return }
        mirror.lastSnapshotAt = now
        mirror.lastSnapshotBorderWidth = pane.layer.borderWidth
        mirror.lastSnapshotBorderColor = pane.layer.borderColor
        guard let snapshot = pane.snapshotView(afterScreenUpdates: false) else { return }
        snapshot.isUserInteractionEnabled = false
        snapshot.contentMode = .scaleToFill
        // Replace just the picture. The container retains its position among
        // terminal layers, split borders and floating panes on every refresh.
        let container: UIView
        if let existing = mirror.snapshotContainer {
            container = existing
            container.subviews.first?.removeFromSuperview()
        } else {
            container = UIView(frame: pane.bounds)
            container.isUserInteractionEnabled = false
            mirror.snapshotContainer = container
        }
        snapshot.frame = container.bounds
        snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(snapshot)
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
        mirror.overscrollFillLayer?.removeFromSuperlayer()
        mirror.overscrollFillLayer = nil
        mirror.layer.removeFromSuperlayer()
        mirror.containerLayer.removeFromSuperlayer()
        mirror.snapshotContainer?.removeFromSuperview()
        mirror.snapshotContainer = nil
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
        for group in floatingGroups.values {
            group.clipView.removeFromSuperview()
            group.borderLayer.removeFromSuperlayer()
        }
        floatingGroups.removeAll()
        lastStackSignature = nil
        cardBackdropLayer?.removeFromSuperlayer()
        cardBackdropLayer = nil
        lastCardBackdropState = nil
        for divider in dividerLayers { divider.removeFromSuperlayer() }
        dividerLayers.removeAll()
        cardRimView?.removeFromSuperview()
        cardRimView = nil
        lastCardRimState = nil
        taskbarSnapshot?.removeFromSuperview()
        taskbarSnapshot = nil
    }
}
