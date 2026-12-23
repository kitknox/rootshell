// JellyfishSurfaceView.swift
// rootshell

import SwiftUI
import UIKit

struct JellyfishSurface: UIViewRepresentable {
    let look: JellyfishLook
    let state: JellyfishVisitState
    let frameRate: Double
    let reduceMotion: Bool
    let bottomInset: CGFloat
    let onUnavailable: () -> Void

    func makeUIView(context: Context) -> JellyfishSurfaceView {
        let view = JellyfishSurfaceView(state: state) { onUnavailable() }
        view.update(look: look, frameRate: frameRate, calm: reduceMotion, bottomInset: bottomInset)
        return view
    }
    func updateUIView(_ view: JellyfishSurfaceView, context: Context) {
        view.update(look: look, frameRate: frameRate, calm: reduceMotion, bottomInset: bottomInset)
    }
    static func dismantleUIView(_ view: JellyfishSurfaceView, coordinator: ()) { view.tearDown() }
}

/// Hosts the renderer's layer and reports layout, activity, and arrivals to
/// it. It watches its own scene, so another window can't pause it.
final class JellyfishSurfaceView: UIView {
    private weak var state: JellyfishVisitState?
    private var renderer: JellyfishRenderer?
    private var sceneSuppressed = false
    private var appSuppressed = false

    private var canRender: Bool {
        window != nil && !isHidden && !sceneSuppressed && !appSuppressed
            && window?.windowScene?.activationState == .foregroundActive
            && UIApplication.shared.applicationState == .active
    }

    /// `onUnavailable` runs on the main actor when Metal can't start.
    init(state: JellyfishVisitState, onUnavailable: @escaping @MainActor () -> Void) {
        self.state = state
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        guard let device = MTLCreateSystemDefaultDevice() else {
            // SwiftUI state can't change while the view is being made.
            Task { @MainActor in onUnavailable() }
            return
        }
        let renderer = JellyfishRenderer(device: device, host: layer, onDeparture: { [weak state] count, generation in
            Task { @MainActor in state?.departed(count, generation: generation) }
        }, onFailure: { Task { @MainActor in onUnavailable() } })
        self.renderer = renderer
        state.stage = JellyfishVisitState.Stage(
            owner: ObjectIdentifier(self),
            enter: { visitors in renderer.post { $0.arrivals += visitors } },
            clear: { generation in renderer.post { $0.generation = generation; $0.arrivals = []; $0.field = nil } },
            avoid: { field in renderer.post(waking: false) { $0.field = field } })
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: JellyfishSurfaceView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillDeactivate), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    required init(coder: NSCoder) { fatalError("JellyfishSurfaceView is created programmatically") }
    deinit { NotificationCenter.default.removeObserver(self) }

    func update(look: JellyfishLook, frameRate: Double, calm: Bool, bottomInset: CGFloat) {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        renderer?.post {
            $0.look = look
            $0.frameRate = frameRate
            $0.calm = calm
            $0.bottomInset = bottomInset
            $0.lowPower = lowPower
        }
    }

    func tearDown() {
        renderer?.stop()
        renderer = nil
        if state?.stage?.owner == ObjectIdentifier(self) { state?.stage = nil }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneSuppressed = window?.windowScene?.activationState != .foregroundActive
        appSuppressed = UIApplication.shared.applicationState != .active
        refreshActivity()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size, scale = max(traitCollection.displayScale, 1)
        renderer?.post { $0.bounds = size; $0.scale = scale }
    }

    private func refreshActivity() {
        let active = canRender
        renderer?.post { $0.active = active }
    }

    @objc private func sceneWillDeactivate(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        sceneSuppressed = true
        refreshActivity()
    }
    @objc private func sceneDidActivate(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        sceneSuppressed = false
        refreshActivity()
    }
    @objc private func appWillDeactivate() {
        appSuppressed = true
        refreshActivity()
    }
    @objc private func appDidActivate() {
        appSuppressed = false
        refreshActivity()
    }
}
