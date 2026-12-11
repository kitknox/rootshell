//
//  ExternalDisplayScreen.swift
//  rootshell
//
//  The accessory scene's content: the window's selected tab, mirrored frame
//  by frame from its renderers. The terminals already render at this
//  display's size and density (see ExternalDisplayPresentation), so the
//  mirror maps their pixels one to one. A remote screen taken full screen is
//  followed live from its own layers (PaneLayerMirror); a page tab is
//  pictured a few times a second.
//

#if !targetEnvironment(macCatalyst) && !os(visionOS)
import SwiftUI
import UIKit

struct ExternalDisplayScreen: UIViewRepresentable {
    let presentation: ExternalDisplayPresentation
    let tabsModel: TabsModel

    func makeUIView(context: Context) -> ExternalDisplayScreenView {
        ExternalDisplayScreenView(presentation: presentation, tabsModel: tabsModel)
    }

    func updateUIView(_ uiView: ExternalDisplayScreenView, context: Context) {}
}

final class ExternalDisplayScreenView: UIView, PreviewRenderingParticipant {
    private let presentation: ExternalDisplayPresentation
    private weak var tabsModel: TabsModel?
    private let mirror = TabPreviewMirrorView()
    private var displayLink: CADisplayLink?
    private var tracksPresenting = false
    private var renderingSuspended = false

    /// A picture of a view the mirror cannot follow, and whose it is.
    private var snapshot: UIView?
    private var snapshotSourceID: UUID?
    private var lastSnapshotAt: CFTimeInterval = 0
    /// A remote screen taken full screen, followed live, and whose it is.
    private var liveMirror: PaneLayerMirror?
    private var liveSourceID: UUID?

    init(presentation: ExternalDisplayPresentation, tabsModel: TabsModel) {
        self.presentation = presentation
        self.tabsModel = tabsModel
        super.init(frame: .zero)
        backgroundColor = .black
        isUserInteractionEnabled = false
        mirror.showsPaneChrome = true
        addSubview(mirror)
        PreviewRenderingLifecycle.register(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else {
            releaseContents()
            presentation.update(measuredScreen: nil)
            return
        }
        // The link retains its target; invalidating on removal breaks the cycle.
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        trackPresenting()
        updateLink()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mirror.frame = bounds
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return }
        presentation.update(measuredScreen: .init(size: bounds.size, scale: traitCollection.displayScale))
    }

    // MARK: - Lifecycle

    /// A disabled accessory keeps this view in its window, so the link follows
    /// the presentation rather than the window.
    private func trackPresenting() {
        guard !tracksPresenting else { return }
        tracksPresenting = true
        withObservationTracking {
            _ = presentation.isPresenting
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.tracksPresenting = false
                guard self.window != nil else { return }
                self.updateLink()
                self.trackPresenting()
            }
        }
    }

    private func updateLink() {
        displayLink?.isPaused = !presentation.isPresenting || renderingSuspended
        if !presentation.isPresenting { releaseContents() }
    }

    func suspendPreviewRendering() {
        renderingSuspended = true
        updateLink()
    }

    func resumePreviewRendering() {
        guard !Ghostty.isSecureDrawProhibitedAtomic else { return }
        renderingSuspended = false
        updateLink()
    }

    private func releaseContents() {
        mirror.releaseContents()
        clearSnapshot()
        releaseLive()
    }

    // MARK: - Frames

    @objc private func tick() {
        guard !Ghostty.isSecureDrawProhibitedAtomic else {
            suspendPreviewRendering()
            return
        }
        // The displayed tab, as on the device: a cold tab stays hidden until its
        // first frame (nil meanwhile), and rapid switching skips the tabs between.
        let tab = tabsModel.flatMap { model in model.displayedTabID.flatMap(model.tab(withID:)) }
        if let tab, let source = snapshotSource(in: tab) {
            if mirror.tab != nil { mirror.releaseContents() }
            if let view = source.view, PaneLayerMirror.canMirror(view) {
                syncLive(of: view, id: source.id, fill: source.fill)
                // No shareable picture yet (connecting, a CGImage fallback).
                if liveMirror?.showsPicture == true {
                    clearSnapshot()
                } else {
                    syncSnapshot(of: view, id: source.id, fill: source.fill)
                }
            } else {
                releaseLive()
                syncSnapshot(of: source.view, id: source.id, fill: source.fill)
            }
            return
        }
        clearSnapshot()
        releaseLive()
        if mirror.tab !== tab { mirror.tab = tab }
        // Text Above Effect leaves frames glyph-only: each pane brings its own background.
        mirror.fillsPaneBackgrounds = EffectManager.shared.isTextAboveEffectActive
        let fill = tab?.focusedTerminal?.paneBackgroundColor?.withAlphaComponent(1) ?? .black
        if backgroundColor != fill { backgroundColor = fill }
        mirror.sync()
    }

    /// A remote screen taken full screen leaves the split layout; a page tab
    /// never had one. A page whose web view is not up yet shows its background.
    private func snapshotSource(in tab: TabModel) -> (id: UUID, view: UIView?, fill: UIColor)? {
        if let paneID = tabsModel?.fullScreenPaneID,
           let pane = tab.splitTree.first(where: { $0.uuid == paneID }) {
            return (paneID, pane, .black)
        }
        if tab.splitTree.isEmpty, let preview = tab.webPreview {
            return (preview.id, PortPreview.webViews.object(forKey: preview.id as NSUUID), .systemBackground)
        }
        return nil
    }

    /// Fitted whole and centered, frame by frame from the pane's own layers.
    private func syncLive(of view: UIView, id: UUID, fill: UIColor) {
        if liveSourceID != id {
            releaseLive()
            liveSourceID = id
        }
        if backgroundColor != fill { backgroundColor = fill }
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let live: PaneLayerMirror
        if let liveMirror {
            live = liveMirror
        } else {
            live = PaneLayerMirror()
            layer.addSublayer(live.layer)
            liveMirror = live
        }
        let scale = min(bounds.width / view.bounds.width, bounds.height / view.bounds.height)
        let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.layer.frame = CGRect(
            x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
            width: size.width, height: size.height)
        CATransaction.commit()
        live.sync(pane: view, scaleX: scale, scaleY: scale)
    }

    /// Kept while secure drawing is prohibited, as the tab mirror keeps its
    /// panes; the next release after unlock drops it.
    private func releaseLive() {
        guard liveMirror?.releaseContents() ?? true else { return }
        liveMirror?.layer.removeFromSuperlayer()
        liveMirror = nil
        liveSourceID = nil
    }

    /// Fitted whole and centered, at about four pictures a second.
    private func syncSnapshot(of view: UIView?, id: UUID, fill: UIColor) {
        if snapshotSourceID != id {
            clearSnapshot()
            snapshotSourceID = id
        }
        if backgroundColor != fill { backgroundColor = fill }
        guard let view, view.window != nil, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let now = CACurrentMediaTime()
        if snapshot == nil || now - lastSnapshotAt > 0.25,
           let picture = view.snapshotView(afterScreenUpdates: false) {
            lastSnapshotAt = now
            picture.isUserInteractionEnabled = false
            picture.contentMode = .scaleToFill
            snapshot?.removeFromSuperview()
            snapshot = picture
            addSubview(picture)
        }
        let scale = min(bounds.width / view.bounds.width, bounds.height / view.bounds.height)
        let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        snapshot?.frame = CGRect(
            x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
            width: size.width, height: size.height)
    }

    private func clearSnapshot() {
        snapshot?.removeFromSuperview()
        snapshot = nil
        snapshotSourceID = nil
        lastSnapshotAt = 0
    }
}
#endif
