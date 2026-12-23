// JellyfishRenderer.swift
// rootshell

import Metal
import os
import QuartzCore
import Synchronization
import UIKit

/// What the main thread tells the renderer.
nonisolated struct JellyfishSurfaceState: Sendable {
    var look = JellyfishLook()
    var bounds = CGSize.zero
    var scale: CGFloat = 2
    /// Points at the bottom covered by the keyboard; everyone swims above it.
    var bottomInset: CGFloat = 0
    var frameRate = 30.0
    var calm = false
    var lowPower = false
    /// The view's scene and the app are foreground-active.
    var active = false
    var field: TextAvoidanceField?
    var arrivals: [Jellyfish] = []
    /// A new one empties the water; departures from the old one are ignored.
    var generation = 0
}

/// Presents a JellyfishScene from the effect render thread, on a layer only as
/// big as the animals. The system then recomposites that part of the terminal
/// instead of all of it, and an empty sea costs nothing.
nonisolated final class JellyfishRenderer: NSObject, @unchecked Sendable {
    /// The layer moves in whole steps of this many points, which are whole pixels at any scale.
    private static let grain: CGFloat = 8
    /// Room to swim before the layer has to follow.
    private static let slack: CGFloat = 36
    private static let maximumPixels = 8192.0

    private let device: MTLDevice
    private let onDeparture: @Sendable (_ count: Int, _ generation: Int) -> Void
    private let onFailure: @Sendable () -> Void
    private let layer = CAMetalLayer()
    private let thread = EffectRenderThread.shared
    private let state = Mutex(JellyfishSurfaceState())
    private let inFlight = DispatchSemaphore(value: JellyfishScene.framesInFlight)
    private let logger = Logger(subsystem: "com.rootshell", category: "JellyfishRenderer")

    // Render thread only
    private var scene: JellyfishScene?
    private var link: CADisplayLink?
    private var linkRate = 0.0
    private var lastTick: CFTimeInterval?
    private var fraction = EffectSceneFraction()
    private var generation = 0
    private var region = CGRect.null
    private var scale: CGFloat = 0

    /// Pipelines are built on the render thread, so opening a terminal never
    /// waits for them. Both callbacks arrive there too.
    @MainActor init(device: MTLDevice, host: CALayer, onDeparture: @escaping @Sendable (Int, Int) -> Void,
                    onFailure: @escaping @Sendable () -> Void) {
        self.device = device
        self.onDeparture = onDeparture
        self.onFailure = onFailure
        super.init()
        layer.name = "Jellyfish"
        layer.device = device
        layer.pixelFormat = .bgra8Unorm // The shader encodes sRGB exactly once.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        layer.isHidden = true
        layer.anchorPoint = .zero
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "hidden": NSNull(), "contentsScale": NSNull()]
        host.addSublayer(layer)
        thread.perform { [self] in attach() }
    }

    // MARK: Main thread

    /// The next frame picks the change up; `waking` also starts a resting renderer.
    func post(waking: Bool = true, _ change: (inout JellyfishSurfaceState) -> Void) {
        state.withLock { change(&$0) }
        if waking { thread.perform { [self] in refreshActivity() } }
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
            scene = try JellyfishScene(assets: .shared(device: device))
        } catch {
            logger.error("Jellyfish unavailable: \(String(describing: error), privacy: .public)")
            onFailure()
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.isPaused = true
        link.add(to: thread.runLoop, forMode: .default)
        self.link = link
        refreshActivity()
    }

    private func refreshActivity() {
        guard let link, let scene else { return }
        let (rate, visible, wanted) = state.withLock { state in
            (state.frameRate, state.look.opacity > 0, state.active && state.look.opacity > 0 && state.bounds.width >= 1
                && (!scene.isEmpty || !state.arrivals.isEmpty))
        }
        if rate != linkRate {
            linkRate = rate
            link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate), preferred: Float(rate))
        }
        let emptied = state.withLock { $0.generation != generation }
        if emptied { empty() }
        if !visible { hide() }
        if link.isPaused == wanted {
            // Time stands still while nothing is drawn.
            lastTick = nil
            link.isPaused = !wanted
        }
    }

    private func empty() {
        generation = state.withLock { $0.generation }
        scene?.removeAll()
        hide()
    }

    /// Visits are minutes apart, so nothing Retina-sized is kept between them.
    private func hide() {
        guard !region.isNull else { return }
        region = .null
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.isHidden = true
        layer.drawableSize = CGSize(width: 1, height: 1)
        CATransaction.commit()
        CATransaction.flush()
        scene?.releaseTextures()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scene else { return }
        let posted = state.withLock { state in
            // Arrivals wait for a frame that will really be drawn.
            defer { if state.active { state.arrivals = [] } }
            return state
        }
        if posted.generation != generation { empty() }
        guard posted.active else { return refreshActivity() }
        scene.look = posted.look
        scene.add(posted.arrivals)
        scene.setCalm(posted.calm)
        let now = link.targetTimestamp, dt = lastTick.map { now - $0 } ?? 1 / max(posted.frameRate, 1)
        lastTick = now
        fraction.retarget(EffectSceneFraction.visible(height: posted.bounds.height, bottomInset: posted.bottomInset), at: now, animated: !posted.calm)
        let water = CGSize(width: posted.bounds.width, height: posted.bounds.height * fraction.value(at: now))
        let left = scene.advance(dt: dt, size: water, field: posted.field, lowPower: posted.lowPower)
        if let area = scene.area(in: posted.bounds) {
            autoreleasepool { draw(area, posted) }
        } else {
            hide()
        }
        if left > 0 { onDeparture(left, generation) }
        if scene.isEmpty { refreshActivity() }
    }

    /// Keeps the current layer while it still fits, neither spilling nor wasteful.
    private func fittedRegion(_ area: CGRect, in size: CGSize) -> CGRect {
        let view = CGRect(origin: .zero, size: size), slack = Self.slack, grain = Self.grain
        let current = region.intersection(view)
        if !region.isNull, current.insetBy(dx: -1, dy: -1).contains(area),
           current.width - area.width < slack * 5, current.height - area.height < slack * 5 { return region }
        let wanted = area.insetBy(dx: -slack, dy: -slack).intersection(view)
        let x = (wanted.minX / grain).rounded(.down) * grain, y = (wanted.minY / grain).rounded(.down) * grain
        return CGRect(x: x, y: y, width: ((wanted.maxX - x) / grain).rounded(.up) * grain, height: ((wanted.maxY - y) / grain).rounded(.up) * grain)
    }

    private func draw(_ area: CGRect, _ posted: JellyfishSurfaceState) {
        guard let scene else { return }
        // Drop the frame rather than queue behind the GPU.
        guard inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }

        let next = fittedRegion(area, in: posted.bounds), moved = next != region || posted.scale != scale
        let fit = min(1, Self.maximumPixels / Double(max(next.width, next.height) * posted.scale))
        if moved {
            // The layer and its picture change together.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.presentsWithTransaction = true
            layer.isHidden = false
            layer.contentsScale = posted.scale
            layer.frame = next
            layer.drawableSize = CGSize(width: (next.width * posted.scale * fit).rounded(), height: (next.height * posted.scale * fit).rounded())
            region = next
            scale = posted.scale
        }
        defer {
            if moved {
                CATransaction.commit()
                CATransaction.flush()
                layer.presentsWithTransaction = false
            }
        }
        guard let drawable = layer.nextDrawable(), let command = scene.assets.queue.makeCommandBuffer() else { return }
        command.label = "Jellyfish frame"
        do {
            try scene.encode(into: drawable.texture, region: next, size: posted.bounds, command: command)
        } catch {
            logger.error("Jellyfish frame failed: \(String(describing: error), privacy: .public)")
            link?.isPaused = true
            onFailure()
            return
        }
        command.addCompletedHandler { [inFlight, logger] completed in
            inFlight.signal()
            if let error = completed.error {
                logger.error("Jellyfish GPU frame failed: \(error.localizedDescription, privacy: .public)")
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
