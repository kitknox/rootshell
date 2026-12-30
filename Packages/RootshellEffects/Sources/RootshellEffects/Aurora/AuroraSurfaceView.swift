// AuroraSurfaceView.swift
// rootshell

import Metal
import os
import QuartzCore
import SwiftUI
import Synchronization
import UIKit

/// What the main thread tells the renderer.
nonisolated struct AuroraSurfaceState: Sendable {
    var look = AuroraLook()
    var bounds = CGSize.zero
    /// Points at the bottom covered by the keyboard; the sky fits above it.
    var bottomInset: CGFloat = 0
    var frameRate = 30.0
    /// The view's scene and the app are foreground-active.
    var active = false
}

/// Presents an AuroraScene from the effect render thread. The layer ends where
/// the light does, so the system leaves the lower part of the terminal alone.
nonisolated final class AuroraRenderer: NSObject, @unchecked Sendable {
    private let device: MTLDevice
    private let layer = CAMetalLayer()
    private let thread = EffectRenderThread.shared
    private let state = Mutex(AuroraSurfaceState())
    private let inFlight = DispatchSemaphore(value: AuroraScene.framesInFlight)
    private let logger = Logger(subsystem: "com.rootshell", category: "AuroraRenderer")

    // Render thread only
    private var scene: AuroraScene?
    private var link: CADisplayLink?
    private var linkRate = 0.0
    private var lastTick: CFTimeInterval?
    private var fraction = EffectSceneFraction()
    private var region = CGSize.zero

    /// Pipelines are built on the render thread, so opening a terminal never waits for them.
    @MainActor init(device: MTLDevice, host: CALayer) {
        self.device = device
        super.init()
        layer.name = "Aurora"
        layer.device = device
        layer.pixelFormat = .bgra8Unorm // The colors are sRGB values already.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.isHidden = true
        layer.anchorPoint = .zero
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "hidden": NSNull()]
        // Resizing a layer marks its parent for layout. A parent of its own keeps
        // the view from being laid out on the render thread.
        let stage = CALayer()
        stage.addSublayer(layer)
        host.addSublayer(stage)
        thread.perform { [self] in attach() }
    }

    // MARK: Main thread

    func post(_ change: (inout AuroraSurfaceState) -> Void) {
        state.withLock { change(&$0) }
        thread.perform { [self] in refreshActivity() }
    }

    func stop() {
        thread.perform { [self] in
            link?.invalidate(); link = nil
            scene = nil
        }
    }

    // MARK: Render thread

    private func attach() {
        do {
            // Starting from the uptime gives every launch its own sky, and a rebuilt view the one it had.
            scene = AuroraScene(assets: try .shared(device: device), time: CACurrentMediaTime())
        } catch {
            logger.error("Aurora unavailable: \(String(describing: error), privacy: .public)")
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.isPaused = true
        link.add(to: thread.runLoop, forMode: .default)
        self.link = link
        refreshActivity()
    }

    private func refreshActivity() {
        guard let link else { return }
        let posted = state.withLock { $0 }
        if posted.frameRate != linkRate {
            linkRate = posted.frameRate
            let rate = Float(linkRate)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        }
        let wanted = posted.active && posted.look.intensity > 0 && posted.bounds.width >= 1 && posted.bounds.height >= 1
        if link.isPaused == wanted {
            // Time stands still while nothing is drawn.
            lastTick = nil
            link.isPaused = !wanted
        }
        if posted.look.intensity <= 0, region != .zero {
            region = .zero
            CATransaction.begin()
            layer.isHidden = true
            CATransaction.commit()
            CATransaction.flush()
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scene else { return }
        let posted = state.withLock { $0 }
        guard posted.active else { return }
        let now = link.targetTimestamp
        scene.look = posted.look
        scene.advance(dt: lastTick.map { now - $0 } ?? 0)
        lastTick = now
        fraction.retarget(EffectSceneFraction.visible(height: posted.bounds.height, bottomInset: posted.bottomInset), at: now, animated: true)
        autoreleasepool { draw(scene, bounds: posted.bounds, at: now) }
    }

    private func draw(_ scene: AuroraScene, bounds: CGSize, at now: CFTimeInterval) {
        // Drop the frame rather than queue behind the GPU.
        guard inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }

        // While the keyboard moves, the layer keeps the larger of its two sizes.
        let share = fraction.value(at: now)
        let covered = bounds.height * AuroraScene.coverage * max(share, fraction.target)
        let next = CGSize(width: bounds.width, height: covered.rounded(.up)), moved = next != region
        if moved {
            // The layer and its picture change together.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.presentsWithTransaction = true
            layer.isHidden = false
            layer.frame = CGRect(origin: .zero, size: next)
            layer.drawableSize = AuroraScene.pixels(for: next)
            region = next
        }
        defer {
            if moved {
                CATransaction.commit()
                CATransaction.flush()
                layer.presentsWithTransaction = false
            }
        }
        guard let drawable = layer.nextDrawable(), let command = scene.assets.queue.makeCommandBuffer() else { return }
        command.label = "Aurora frame"
        do {
            try scene.encode(into: drawable.texture, size: next, sky: bounds.height * share, command: command)
        } catch {
            logger.error("Aurora frame failed: \(String(describing: error), privacy: .public)")
            link?.isPaused = true
            return
        }
        command.addCompletedHandler { [inFlight, logger] completed in
            inFlight.signal()
            if let error = completed.error {
                logger.error("Aurora GPU frame failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        submitted = true
        if moved {
            command.commit()
            command.waitUntilScheduled()
            drawable.present()
        } else {
            command.present(drawable)
            command.commit()
        }
    }
}

struct AuroraSurface: UIViewRepresentable {
    let look: AuroraLook
    let frameRate: Double
    let bottomInset: CGFloat

    func makeUIView(context: Context) -> AuroraSurfaceView {
        let view = AuroraSurfaceView()
        updateUIView(view, context: context)
        return view
    }
    func updateUIView(_ view: AuroraSurfaceView, context: Context) {
        view.update(look: look, frameRate: frameRate, bottomInset: bottomInset)
    }
    static func dismantleUIView(_ view: AuroraSurfaceView, coordinator: ()) { view.tearDown() }
}

/// Hosts the renderer's layer and reports layout and activity to it. It
/// watches its own scene, so another window can't pause it.
final class AuroraSurfaceView: UIView {
    private var renderer: AuroraRenderer?
    private var sceneSuppressed = false
    private var appSuppressed = false

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        renderer = AuroraRenderer(device: device, host: layer)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillDeactivate), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    required init(coder: NSCoder) { fatalError("AuroraSurfaceView is created programmatically") }
    deinit { NotificationCenter.default.removeObserver(self) }

    func update(look: AuroraLook, frameRate: Double, bottomInset: CGFloat) {
        renderer?.post {
            $0.look = look
            $0.frameRate = frameRate
            $0.bottomInset = bottomInset
        }
    }

    func tearDown() {
        renderer?.stop()
        renderer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneSuppressed = window?.windowScene?.activationState != .foregroundActive
        appSuppressed = UIApplication.shared.applicationState != .active
        refreshActivity()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        renderer?.post { $0.bounds = size }
    }

    private func refreshActivity() {
        let active = window != nil && !sceneSuppressed && !appSuppressed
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
