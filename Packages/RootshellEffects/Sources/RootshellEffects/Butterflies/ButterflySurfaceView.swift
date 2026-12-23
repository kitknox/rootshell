// ButterflySurfaceView.swift
// rootshell

import Metal
import os
import QuartzCore
import SwiftUI
import UIKit

/// Shows a visit on one small Metal layer per butterfly, plus one for the
/// flower. A layer moves with its butterfly in the same transaction as its
/// picture, so the system blends a few small squares into the terminal instead
/// of a full screen of nothing.
final class ButterflySurfaceView: UIView {
    private final class TileLayer {
        let layer = CAMetalLayer()
        let target = ButterflyTileTarget()
    }

    private let state: ButterflyVisitState
    private var layers: [Int: TileLayer] = [:]
    private var link: CADisplayLink?
    private var linkRate = 0.0
    private var lastTime: CFTimeInterval?
    private var frameCount = 0
    private let inFlight = DispatchSemaphore(value: 2)
    private let logger = Logger(subsystem: "com.rootshell", category: "Butterflies")
    private var sceneSuppressed = false
    private var appSuppressed = false

    /// At least 1; larger in battery saver, which stretches the time between frames.
    var intervalScale = 1.0
    /// How strongly the visit shows, 0 to 1.
    var strength = 1.0 {
        didSet { if strength != oldValue { layer.opacity = Float(strength) } }
    }

    private var canRender: Bool {
        window != nil && !isHidden && !sceneSuppressed && !appSuppressed
            && window?.windowScene?.activationState == .foregroundActive
            && UIApplication.shared.applicationState == .active
    }

    init(state: ButterflyVisitState) {
        self.state = state
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        state.surface = self
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillDeactivate), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    required init(coder: NSCoder) { fatalError("ButterflySurfaceView is created programmatically") }
    deinit { NotificationCenter.default.removeObserver(self) }

    /// The display link holds the view, so it has to be let go explicitly.
    func tearDown() {
        link?.invalidate()
        link = nil
        clearLayers()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneSuppressed = window?.windowScene?.activationState != .foregroundActive
        appSuppressed = UIApplication.shared.applicationState != .active
        refreshActivity()
    }

    // MARK: Pacing

    func refreshActivity() {
        let running = canRender && state.surface === self && !state.isIdle && strength > 0
        if state.isIdle { clearLayers() }
        guard running else {
            link?.isPaused = true
            lastTime = nil
            return
        }
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
            linkRate = 0
        }
        pace()
        link?.isPaused = false
    }

    /// Full rate while wings beat, half while they glide or rest.
    private func pace() {
        let rate = max((state.scene?.demand ?? 30) / max(intervalScale, 1), 15)
        guard rate != linkRate else { return }
        linkRate = rate
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate), preferred: Float(rate))
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard canRender, state.surface === self else { return refreshActivity() }
        let now = link.targetTimestamp, dt = now - (lastTime ?? now)
        lastTime = now
        guard state.advance(dt, now: now) else { return refreshActivity() }
        draw()
        pace()
    }

    // MARK: Drawing

    private func draw() {
        // Never wait for the GPU on the main thread; drop the frame instead.
        guard let scene = state.scene, inFlight.wait(timeout: .now()) == .success else { return }
        guard let command = scene.assets.queue.makeCommandBuffer() else { inFlight.signal(); return }
        command.label = "Butterflies"
        frameCount += 1
        let scale = max(Double(traitCollection.displayScale), 1)
        var drawables: [CAMetalDrawable] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        autoreleasepool {
            do { try scene.prepare(command, scale: scale) } catch {
                logger.error("Butterfly wings failed: \(String(describing: error), privacy: .public)")
            }
            let tiles = scene.tiles(scale: scale)
            for id in layers.keys where !tiles.contains(where: { $0.id == id }) {
                layers.removeValue(forKey: id)?.layer.removeFromSuperlayer()
            }
            for tile in tiles {
                // The stem sways slowly enough for half the frames.
                if tile.id == ButterflyScene.flowerID, layers[tile.id] != nil, scene.isFlowerSlow, frameCount % 2 == 1, linkRate > 45 { continue }
                let entry = layers[tile.id] ?? addLayer(for: tile.id)
                let size = CGSize(width: (tile.frame.width * scale).rounded(), height: (tile.frame.height * scale).rounded())
                if entry.layer.drawableSize != size { entry.layer.drawableSize = size }
                guard let drawable = entry.layer.nextDrawable(), let encoder = entry.target.encoder(command, into: drawable.texture) else { continue }
                entry.layer.contentsScale = scale
                entry.layer.frame = tile.frame
                entry.layer.zPosition = tile.depth
                scene.draw(tile, into: encoder, scale: scale)
                encoder.endEncoding()
                drawables.append(drawable)
            }
        }
        let inFlight = inFlight, logger = logger
        command.addCompletedHandler { completed in
            inFlight.signal()
            if let error = completed.error {
                logger.error("Butterfly GPU frame failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        command.commit()
        // Picture and position have to land together, or a moving layer shivers.
        if !drawables.isEmpty {
            command.waitUntilScheduled()
            for drawable in drawables { drawable.present() }
        }
        CATransaction.commit()
    }

    private func addLayer(for id: Int) -> TileLayer {
        let tile = TileLayer(), layer = tile.layer
        layer.name = id == ButterflyScene.flowerID ? "Flower" : "Butterfly"
        layer.device = state.scene?.assets.device
        layer.pixelFormat = ButterflyAssets.colorFormat // The shaders encode sRGB themselves.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.presentsWithTransaction = true
        self.layer.addSublayer(layer)
        layers[id] = tile
        return tile
    }

    private func clearLayers() {
        for tile in layers.values { tile.layer.removeFromSuperlayer() }
        layers = [:]
    }

    // MARK: Activity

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

struct ButterflySurface: UIViewRepresentable {
    let state: ButterflyVisitState
    let strength: Double
    let intervalScale: Double

    func makeUIView(context: Context) -> ButterflySurfaceView {
        let view = ButterflySurfaceView(state: state)
        update(view)
        return view
    }
    func updateUIView(_ view: ButterflySurfaceView, context: Context) { update(view) }
    static func dismantleUIView(_ view: ButterflySurfaceView, coordinator: ()) { view.tearDown() }

    private func update(_ view: ButterflySurfaceView) {
        view.strength = strength
        view.intervalScale = intervalScale
        view.refreshActivity()
    }
}
