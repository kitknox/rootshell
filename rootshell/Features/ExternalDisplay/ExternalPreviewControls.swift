//
//  ExternalPreviewControls.swift
//  rootshell
//

import SwiftUI

/// The device keeps the interactive WebKit view. Only its local transform
/// changes. The overview shows where touches land on the external page.
struct BrowserPresenterControls: View {
    let presentation: ExternalDisplayPresentation
    let pane: BrowserPaneView
    let layout: ExternalPreviewLayout
    let stage: CGSize
    let regions: ExternalPreviewRegions
    @GestureState private var dragCenter: CGPoint?

    private var model: BrowserPageModel { pane.model }

    private var session: BrowserSession {
        // Follow route changes without replacing the field or its open popover.
        _ = model.route
        return pane.session
    }

    private var previewControls: some View {
        ExternalPreviewControls(presentation: presentation, state: model.externalPreview,
                                layout: layout, stage: stage, browser: pane, browserDrag: $dragCenter)
            .frame(height: ExternalPreviewRegions.controlsHeight)
            .disabled(model.overlay != nil)
    }

    var body: some View {
        let suggestions = model.isEditingAddress || model.overlay == .start
        VStack(spacing: 0) {
            if suggestions {
                BrowserSuggestions(pane: pane)
            } else {
                // Panning a live WKWebView under a clip can expose partially
                // repainted tiles in its snapshots. Move the phone's copy
                // during the gesture and reposition WebKit once on release.
                GeometryReader { proxy in
                    if let dragCenter {
                        let moving = ExternalPreviewLayout(stage: stage, available: proxy.size,
                                                           zoom: layout.zoom, center: dragCenter)
                        BrowserPreviewImage(pane: pane, isDragPreview: true)
                            .frame(width: stage.width * moving.scale, height: stage.height * moving.scale)
                            .offset(x: moving.origin.x, y: moving.origin.y)
                    }
                }
                .clipped()
                .allowsHitTesting(false)
                if !regions.inlineBrowserControls, regions.controls.height > 0 {
                    previewControls.frame(height: regions.controls.height)
                }
            }
            // Keep the editor mounted as it expands into the preview's space.
            HStack(spacing: 0) {
                if regions.inlineBrowserControls, !suggestions {
                    previewControls.padding(.leading, 8)
                        .frame(width: regions.controls.width)
                }
                BrowserChromeView(pane: pane, model: model, session: session, isPresenter: true)
                    .frame(height: BrowserPaneView.barHeight)
                    .frame(height: regions.addressBarHeight)
                    .clipped()
                    .contentShape(Rectangle())
            }
        }
    }
}

@MainActor @Observable
final class ExternalPreviewState {
    var zoom: CGFloat?
    var center: CGPoint?
}

/// The device zoom never changes the terminal grid, page zoom or remote resolution.
struct ExternalPreviewControls: View {
    let presentation: ExternalDisplayPresentation
    let state: ExternalPreviewState
    let layout: ExternalPreviewLayout
    let stage: CGSize
    var browser: BrowserPaneView?
    var browserDrag: GestureState<CGPoint?>?
    var terminal: Ghostty.TerminalView?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Leave space beside the glass without forcing the font controls to scroll.
            let width = min(size.width, max(304, size.width - 16))
            let stacked = width < 304 && size.height >= 144
            let rowWidth = ExternalPreviewRegions.previewControlsWidth + (terminal == nil ? 0 : 100)
            let rowHeight = ExternalPreviewRegions.controlsHeight
            let panelWidth = min(width, stacked ? 168 : rowWidth)
            let panelHeight = stacked ? min(size.height - 8, terminal == nil ? 144 : 184) : rowHeight
            Group {
                if stacked {
                    VStack(spacing: 0) {
                        overview
                        HStack(spacing: 0) { fitButton; zoomButtons }
                        if let terminal { ExternalFontControls(terminal: terminal) }
                    }
                } else if panelWidth < 304, let terminal {
                    // In narrow split windows keep the pan target usable and
                    // let the font buttons scroll into reach on the same row.
                    HStack(spacing: 0) {
                        fitButton
                        overview.frame(width: min(90, max(44, panelWidth - 150)))
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                zoomButtons
                                ExternalFontControls(terminal: terminal)
                            }
                        }
                        .frame(maxWidth: 176)
                    }
                } else {
                    HStack(spacing: 0) {
                        fitButton
                        Spacer(minLength: 0)
                        overview
                        Spacer(minLength: 0)
                        zoomButtons
                        if let terminal {
                            Divider().frame(height: 24).padding(.horizontal, 3)
                            ExternalFontControls(terminal: terminal)
                        }
                    }
                    .padding(.horizontal, panelWidth < 340 ? 2 : 8)
                }
            }
            .frame(width: panelWidth, height: panelHeight)
            .foregroundStyle(.primary)
            .floatingHUDPanelBackground(cornerRadius: rowHeight / 2)
            .frame(width: size.width, height: size.height)
        }
        .buttonStyle(.plain)
        .font(.system(size: 18, weight: .medium))
    }

    private var fitButton: some View {
        Button {
            state.center = nil
            if layout.zoom > 1 {
                state.zoom = 1
            } else {
                state.zoom = browser != nil && layout.automaticZoom > 1 ? nil : max(2, layout.automaticZoom)
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: layout.zoom > 1 ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                Text(layout.zoom, format: .percent.precision(.fractionLength(0)))
                    .font(.caption.monospacedDigit())
            }
            .frame(width: 50, height: 44)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(layout.zoom > 1 ? "Fit on Device" : "Enlarge Device Preview")
        .accessibilityValue(Text(layout.zoom, format: .percent.precision(.fractionLength(0))))
    }

    private var zoomButtons: some View {
        HStack(spacing: 0) {
            zoomButton("minus.magnifyingglass", label: "Zoom Out on Device", step: -0.5)
                .disabled(layout.zoom <= 1)
            zoomButton("plus.magnifyingglass", label: "Zoom In on Device", step: 0.5)
                .disabled(layout.zoom >= 4)
        }
    }

    private func zoomButton(_ symbol: String, label: LocalizedStringKey, step: CGFloat) -> some View {
        Button {
            let next = min(4, max(1, layout.zoom + step))
            if next == 1 { state.center = nil }
            state.zoom = next
        } label: {
            Image(systemName: symbol)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private var overview: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let rect = layout.visibleRect(centeredAt: browserDrag?.wrappedValue)
                .applying(CGAffineTransform(scaleX: size.width, y: size.height))
            Group {
                if let browser {
                    BrowserPreviewImage(pane: browser)
                } else {
                    ExternalOverview(presentation: presentation)
                }
            }
            .overlay {
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(rect)
                }
                .fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
            }
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            // Include the padding in the pan target on the compact row.
            .contentShape(Rectangle().inset(by: -4))
            .gesture(panGesture(size: size))
        }
        .aspectRatio(stage, contentMode: .fit)
        .padding(.vertical, 4)
        .accessibilityElement()
        .accessibilityLabel("Pan Device Preview")
        .accessibilityScrollAction { edge in
            let rect = layout.visible
            var center = CGPoint(x: rect.midX, y: rect.midY)
            switch edge {
            case .leading: center.x -= rect.width
            case .trailing: center.x += rect.width
            case .top: center.y -= rect.height
            case .bottom: center.y += rect.height
            }
            pan(to: center)
        }
    }

    private func panGesture(size: CGSize) -> some Gesture {
        func position(_ drag: DragGesture.Value) -> CGPoint {
            CGPoint(x: drag.location.x / max(1, size.width), y: drag.location.y / max(1, size.height))
        }
        let drag = DragGesture(minimumDistance: 0)
        if let browserDrag {
            return AnyGesture(drag.updating(browserDrag) { value, center, _ in
                if layout.zoom > 1 { center = position(value) }
            }.onEnded { pan(to: position($0)) })
        }
        return AnyGesture(drag.onChanged { pan(to: position($0)) })
    }

    private func pan(to center: CGPoint) {
        guard layout.zoom > 1 else { return }
        let rect = layout.visibleRect(centeredAt: center)
        state.center = CGPoint(x: rect.midX, y: rect.midY)
    }
}

private struct BrowserPreviewImage: UIViewRepresentable {
    let pane: BrowserPaneView
    var isDragPreview = false

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        if isDragPreview {
            view.layer.contents = pane.previewOverview?.contents
            pane.dragPreview = view.layer
        } else {
            pane.previewOverview = view.layer
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Driven by the accessory display link, so locking or hiding the scene also
/// stops the overview. The tab mirror shares surfaces with the live renderers.
private struct ExternalOverview: UIViewRepresentable {
    let presentation: ExternalDisplayPresentation

    func makeUIView(context: Context) -> ExternalOverviewView {
        let view = ExternalOverviewView()
        presentation.overview = view
        return view
    }

    func updateUIView(_ uiView: ExternalOverviewView, context: Context) {}

    static func dismantleUIView(_ uiView: ExternalOverviewView, coordinator: ()) {
        uiView.clear()
    }
}

final class ExternalOverviewView: UIView, PreviewRenderingParticipant {
    // SwiftUI may dismantle the overview while the device is locked. Keep
    // the layers alive until the activation callback can safely flush them.
    private static var pendingCleanup = Set<ExternalOverviewView>()
    private let mirror = TabPreviewMirrorView()
    private var remote: PaneLayerMirror?
    private weak var source: UIView?
    private var lastSync: CFTimeInterval = 0
    private var fallback: UIView?
    private var lastSnapshot: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        addSubview(mirror)
        mirror.frame = bounds
        mirror.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        PreviewRenderingLifecycle.register(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // The external display owns the only display link.
    func suspendPreviewRendering() {}
    func resumePreviewRendering() {}

    func preparePreviewForActivation() {
        if Self.pendingCleanup.contains(self) { clear() }
    }

    @discardableResult
    func clear() -> Bool {
        guard !Ghostty.isSecureDrawProhibitedAtomic, remote?.releaseContents() ?? true else {
            Self.pendingCleanup.insert(self)
            return false
        }
        Self.pendingCleanup.remove(self)
        mirror.releaseContents()
        remote?.layer.removeFromSuperlayer()
        remote = nil
        source = nil
        fallback?.removeFromSuperview()
        fallback = nil
        lastSnapshot = 0
        lastSync = 0
        return true
    }

    func sync(tab: TabModel?, detached: UIView? = nil) {
        guard !Ghostty.isSecureDrawProhibitedAtomic, window != nil, !bounds.isEmpty else { return }
        if mirror.tab !== tab || source !== detached {
            guard clear() else { return }
            mirror.tab = tab
            source = detached
        }
        let now = CACurrentMediaTime()
        guard now - lastSync >= 1.0 / 15 else { return }
        lastSync = now
        guard let detached else {
            mirror.fillsPaneBackgrounds = EffectManager.shared.isTextAboveEffectActive
            mirror.sync()
            return
        }
        guard !detached.bounds.isEmpty else { return }
        let live = remote ?? PaneLayerMirror()
        if remote == nil {
            remote = live
            layer.addSublayer(live.layer)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        live.layer.frame = bounds
        live.sync(pane: detached, scaleX: bounds.width / detached.bounds.width,
                  scaleY: bounds.height / detached.bounds.height)
        if live.showsPicture {
            fallback?.removeFromSuperview()
            fallback = nil
        } else if now - lastSnapshot > 0.5 {
            lastSnapshot = now
            fallback?.removeFromSuperview()
            fallback = detached.snapshotView(afterScreenUpdates: false)
            if let fallback {
                fallback.frame = bounds
                fallback.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                addSubview(fallback)
            }
        }
    }
}
