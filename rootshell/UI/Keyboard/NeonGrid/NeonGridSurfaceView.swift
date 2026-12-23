//
//  NeonGridSurfaceView.swift
//  rootshell
//
//  Shows a NeonGridScene behind the keys. It draws once per layout, then only
//  while typing keeps the world moving; a keyboard at rest costs nothing.
//

#if !os(visionOS) && !targetEnvironment(macCatalyst)
import Metal
import os
import QuartzCore
import UIKit

final class NeonGridSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private final class ClockTarget: NSObject {
        weak var owner: NeonGridSurfaceView?
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(link)
        }
    }

    private static let logger = Logger(subsystem: "com.rootshell", category: "NeonGrid")

    /// Whether typing may move the world; the still picture is drawn either way.
    var allowsMotion: () -> Bool = { false }

    private let scene: NeonGridScene
    private let clock = ClockTarget()
    private let inFlight = DispatchSemaphore(value: 2)
    private(set) var plan: NeonGridPlan?
    private var motion = NeonGridMotion()
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?
    /// The picture on screen is missing or out of date.
    private var isStale = false

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    init(gpu: NeonGridGPU) {
        scene = NeonGridScene(gpu: gpu)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        clock.owner = self
        metalLayer.device = gpu.device
        metalLayer.pixelFormat = NeonGridGPU.colorFormat // The shader encodes for the display itself.
        metalLayer.colorspace = TerminalTouchRetroArtwork.neonSpace
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Draws the new layout in the caller's transaction, so keys and world land together.
    func show(_ plan: NeonGridPlan) {
        guard plan != self.plan || isStale else { return }
        if let old = self.plan, old.size == plan.size, old.bands == plan.bands {
            // Another page of keys: the ones that were down are gone, but the world rolls on.
            if old.keys != plan.keys { motion.releaseAll() }
        } else {
            motion.stop()
            stopClock()
        }
        self.plan = plan
        let size = CGSize(width: (plan.size.width * plan.scale).rounded(), height: (plan.size.height * plan.scale).rounded())
        guard size.width >= 2, size.height >= 2 else { return }
        metalLayer.contentsScale = plan.scale
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        isStale = true
        draw(withLayout: true)
    }

    func strike(_ press: NeonGridMotion.Press) {
        motion.press(press)
        startClock()
    }

    func lift(_ id: Int) {
        motion.release(id)
        startClock()
    }

    func liftAll() {
        motion.releaseAll()
        startClock()
    }

    /// Settles at once, for when the keyboard can no longer be seen moving.
    func halt() {
        stopClock()
        guard motion.isMoving || !motion.presses.isEmpty else { return }
        motion.stop()
        isStale = true
        draw()
    }

    private func startClock() {
        guard link == nil, motion.isMoving else { return }
        guard allowsMotion() else { return halt() }
        lastTick = nil
        let link = CADisplayLink(target: clock, selector: #selector(ClockTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopClock() {
        link?.invalidate()
        link = nil
        lastTick = nil
    }

    private func tick(_ link: CADisplayLink) {
        guard allowsMotion() else { return halt() }
        motion.advance(link.timestamp - (lastTick ?? link.timestamp - link.duration))
        lastTick = link.timestamp
        isStale = true
        draw()
        if !motion.isMoving, !isStale { stopClock() }
    }

    private func draw(withLayout: Bool = false) {
        // iOS refuses GPU work in the background; `show` runs again on return.
        guard let plan, window != nil, UIApplication.shared.applicationState != .background else { return }
        // Typing must never wait for the GPU, so a busy frame is dropped. A new layout can wait a moment.
        guard inFlight.wait(timeout: withLayout ? .now() + .milliseconds(40) : .now()) == .success else { return }
        guard let command = scene.gpu.queue.makeCommandBuffer() else { inFlight.signal(); return }
        command.label = "Neon Grid"
        metalLayer.presentsWithTransaction = withLayout
        var drawable: CAMetalDrawable?
        autoreleasepool {
            do {
                try scene.prepare(plan, in: command)
                if let next = metalLayer.nextDrawable() {
                    try scene.draw(motion, into: next.texture, with: command)
                    drawable = next
                }
            } catch {
                Self.logger.error("Neon Grid unavailable: \(String(describing: error), privacy: .public)")
            }
        }
        command.addCompletedHandler { [inFlight, weak self] done in
            inFlight.signal()
            guard let error = done.error else { return }
            Self.logger.error("Neon Grid frame failed: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor [weak self] in self?.scene.invalidate(); self?.isStale = true }
        }
        if let drawable, !withLayout { command.present(drawable) }
        command.commit()
        guard let drawable else { return }
        isStale = false
        if withLayout {
            command.waitUntilScheduled()
            drawable.present()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopClock()
            motion.stop()
            isStale = true
        } else if isStale {
            draw(withLayout: true)
        }
    }
}
#endif
