//
//  ExternalDisplayScreen.swift
//  rootshell
//
//  The accessory scene's content: the window's selected tab, mirrored frame
//  by frame from its renderers. The terminals already render at this
//  display's size and density (see ExternalDisplayPresentation), so the
//  mirror maps their pixels one to one. A remote screen taken full screen is
//  followed live from its own layers (PaneLayerMirror). BrowserPaneMirror
//  supplies browser frames asynchronously from WebKit.
//

#if !targetEnvironment(macCatalyst) && !os(visionOS)
import SwiftUI
import UIKit

@available(iOS 27.0, *)
struct ExternalDisplayScreen: UIViewRepresentable {
    let presentation: ExternalDisplayPresentation
    let tabsModel: TabsModel

    func makeUIView(context: Context) -> ExternalDisplayScreenView {
        ExternalDisplayScreenView(presentation: presentation, tabsModel: tabsModel)
    }

    func updateUIView(_ uiView: ExternalDisplayScreenView, context: Context) {}
}

@available(iOS 27.0, *)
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
    /// A remote screen taken full screen, followed live, and whose it is.
    private var liveMirror: PaneLayerMirror?
    private var liveSourceID: UUID?

    init(presentation: ExternalDisplayPresentation, tabsModel: TabsModel) {
        self.presentation = presentation
        self.tabsModel = tabsModel
        super.init(frame: .zero)
        backgroundColor = .black
        isUserInteractionEnabled = false
        mirror.isExternalDisplay = true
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
        // Drive the mirror from the device like the source renderers. An accessory
        // scene can stop delivering ticks, and both late terminal frames and
        // completed WebKit snapshots need another tick to reach the display.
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
            Task { @MainActor [weak self] in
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
        presentation.overview?.clear()
        clearSnapshot()
        releaseLive()
    }

    // MARK: - Frames

    private func requestMaximumFrameRate(for link: CADisplayLink, on screen: UIScreen) {
        let fps = Float(screen.maximumFramesPerSecond)
        guard fps > 0, link.preferredFrameRateRange.preferred != fps else { return }
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, fps), maximum: fps, preferred: fps)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard !Ghostty.isSecureDrawProhibitedAtomic else {
            suspendPreviewRendering()
            return
        }
        // Use the accessory's refresh rate as a preference, even after a screen change.
        if let screen = window?.windowScene?.screen { requestMaximumFrameRate(for: link, on: screen) }
        // The displayed tab, as on the device: a cold tab stays hidden until its
        // first frame (nil meanwhile), and rapid switching skips the tabs between.
        let tab = tabsModel.flatMap { model in model.displayedTabID.flatMap(model.tab(withID:)) }
        if let tab, let source = snapshotSource(in: tab) {
            if mirror.tab != nil { mirror.releaseContents() }
            presentation.overview?.sync(tab: nil, detached: source.view)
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
        mirror.sync(refreshSnapshots: true)
        presentation.overview?.sync(tab: tab)
    }

    /// A remote screen taken full screen leaves the split layout.
    private func snapshotSource(in tab: TabModel) -> (id: UUID, view: UIView?, fill: UIColor)? {
        if let paneID = tabsModel?.fullScreenPaneID,
           let pane = tab.splitTree.first(where: { $0.uuid == paneID }) {
            return (paneID, pane, .black)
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

    /// Fitted whole and centered, once per display tick.
    private func syncSnapshot(of view: UIView?, id: UUID, fill: UIColor) {
        if snapshotSourceID != id {
            clearSnapshot()
            snapshotSourceID = id
        }
        if backgroundColor != fill { backgroundColor = fill }
        guard let view, view.window != nil, view.bounds.width > 0, view.bounds.height > 0 else { return }
        if let picture = view.snapshotView(afterScreenUpdates: false) {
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
    }
}
#endif
