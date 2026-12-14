import MetalKit
import UIKit
import os

/// Own the transient textures for exactly one close. Only the device-wide
/// compiled programs survive view teardown. Frames come from a private
/// display-link thread, so presenting a sheet or rebuilding SwiftUI on the
/// main thread cannot stall the animation.
public final class TabCloseMetalView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }

    public var onFinish: (() -> Void)?
    /// Supplies the revealed tab for effects that bend it. Polled until it succeeds.
    public var successorFrame: (() -> CGImage?)? {
        didSet { updateSuccessorPolling() }
    }

    private let gpu: TabCloseGPU
    private let playback: TabClosePlayback
    private var started = false
    private var ended = false
    private var successorLink: CADisplayLink?
    private var deactivation: NSObjectProtocol?

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    public static func warm(_ effect: TabCloseEffect) {
        TabCloseGPU.shared?.warm(effect)
    }

    public init?(effect: TabCloseEffect, source image: CGImage, drawProhibited: @escaping @Sendable () -> Bool) {
        guard effect != .off, let gpu = TabCloseGPU.shared, let source = gpu.texture(from: image) else { return nil }
        let seed = Float.random(in: 0..<1024)
        let renderer: any TabCloseSceneRenderer
        switch effect {
        case .glass:
            guard let glass = TabCloseGlassRenderer(gpu: gpu, width: image.width, height: image.height, seed: seed)
            else { return nil }
            renderer = glass
        case .blackHole:
            guard let hole = TabCloseHoleRenderer(gpu: gpu) else { return nil }
            renderer = hole
        case .slime:
            guard let slime = TabCloseSlimeRenderer(gpu: gpu) else { return nil }
            renderer = slime
        case .crt:
            guard let crt = TabCloseCRTRenderer(gpu: gpu) else { return nil }
            renderer = crt
        case .off:
            return nil
        }
        self.gpu = gpu
        self.playback = TabClosePlayback(renderer: renderer, queue: gpu.queue, source: source, seed: seed, drawProhibited: drawProhibited)
        super.init(frame: .zero)
        let layer = metalLayer
        layer.device = gpu.device
        if effect == .crt {
            // The collapsed beam and the spot are brighter than SDR white where the panel allows.
            layer.pixelFormat = .rgba16Float
            layer.colorspace = CGColorSpace(name: CGColorSpace.extendedSRGB)
            layer.wantsExtendedDynamicRangeContent = true
        } else {
            layer.pixelFormat = .bgra8Unorm
        }
        layer.framebufferOnly = true
        layer.isOpaque = false
        playback.layer = layer
        playback.onEnd = { [weak self] in
            Task { @MainActor [weak self] in self?.finish() }
        }
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        playback.cancel()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        startIfReady()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if let deactivation { NotificationCenter.default.removeObserver(deactivation) }
        deactivation = nil
        guard let scene = window?.windowScene else { return stop() }
        deactivation = NotificationCenter.default.addObserver(
            forName: UIScene.willDeactivateNotification, object: scene, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        setNeedsLayout()
    }

    /// Stops rendering at once. The last presented frame stays until removal.
    public func stop() {
        ended = true
        playback.cancel()
        successorLink?.invalidate()
        successorLink = nil
        if let deactivation { NotificationCenter.default.removeObserver(deactivation) }
        deactivation = nil
    }

    private func startIfReady() {
        guard !started, !ended, let scene = window?.windowScene, scene.activationState == .foregroundActive,
              bounds.width >= 1, bounds.height >= 1 else { return }
        started = true
        playback.start(headroom: Float(edrHeadroom))
        updateSuccessorPolling()
    }

    /// Potential, not current: current collapses at full brightness and ramps
    /// only once EDR content is on screen.
    private var edrHeadroom: CGFloat {
        #if os(visionOS)
        1
        #else
        window?.windowScene?.screen.potentialEDRHeadroom ?? 1
        #endif
    }

    private func finish() {
        guard !ended else { return }
        stop()
        onFinish?()
    }

    private func updateSuccessorPolling() {
        guard started, successorFrame != nil, successorLink == nil else { return }
        let link = CADisplayLink(target: SuccessorPoll(self), selector: #selector(SuccessorPoll.tick(_:)))
        link.add(to: .main, forMode: .common)
        successorLink = link
    }

    /// The selection changes after the close callback returns. Capture the
    /// revealed tab once, before the outgoing frame thins enough to show it.
    fileprivate func pollSuccessor() {
        guard let successorFrame, playback.elapsed < 0.4 else {
            successorLink?.invalidate()
            successorLink = nil
            return
        }
        guard let image = successorFrame(), let texture = gpu.texture(from: image) else { return }
        self.successorFrame = nil
        successorLink?.invalidate()
        successorLink = nil
        playback.setBackdrop(texture)
    }

    /// Breaks the display link's strong reference to the view.
    private final class SuccessorPoll: NSObject {
        weak var view: TabCloseMetalView?
        init(_ view: TabCloseMetalView) { self.view = view }
        @objc func tick(_ link: CADisplayLink) { view?.pollSuccessor() }
    }
}

/// Everything the render thread touches. The renderer and clock belong to that
/// thread; the backdrop, elapsed time and cancel flag cross under a lock.
private nonisolated final class TabClosePlayback: NSObject, @unchecked Sendable {
    var layer: CAMetalLayer?
    var onEnd: (@Sendable () -> Void)?

    private let renderer: any TabCloseSceneRenderer
    private let queue: MTLCommandQueue
    private let source: MTLTexture
    private let seed: Float
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var clock: CFTimeInterval = 0
    private var unavailableSince: CFTimeInterval?

    private struct Shared {
        var backdrop: MTLTexture?
        var cancelled = false
        var elapsed: CFTimeInterval = 0
    }

    private let drawProhibited: @Sendable () -> Bool

    init(renderer: any TabCloseSceneRenderer, queue: MTLCommandQueue, source: MTLTexture, seed: Float, drawProhibited: @escaping @Sendable () -> Bool) {
        self.drawProhibited = drawProhibited
        self.renderer = renderer
        self.queue = queue
        self.source = source
        self.seed = seed
    }

    var elapsed: CFTimeInterval { shared.withLock { $0.elapsed } }

    func setBackdrop(_ texture: MTLTexture) {
        shared.withLock { $0.backdrop = texture }
    }

    func cancel() {
        shared.withLock { $0.cancelled = true }
    }

    func start(headroom: Float) {
        let thread = Thread { [self] in
            renderer.prepare(headroom: headroom)
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .current, forMode: .default)
            self.link = link
            CFRunLoopRun()
        }
        thread.name = "Tab close effect"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func end(notify: Bool) {
        link?.invalidate()
        link = nil
        CFRunLoopStop(CFRunLoopGetCurrent())
        if notify { onEnd?() }
    }

    @objc private func step(_ link: CADisplayLink) {
        let (cancelled, backdrop) = shared.withLock { ($0.cancelled, $0.backdrop) }
        if cancelled { return end(notify: false) }
        guard !renderer.isFinished, !drawProhibited(), let layer else { return end(notify: true) }
        let now = CACurrentMediaTime()
        // A delayed drawable must not skip the release or the final light pulse.
        let next = clock + min(1.0/15, now - (lastFrame ?? now))
        guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer() else {
            let since = unavailableSince ?? now
            unavailableSince = since
            if now - since > 0.5 { end(notify: true) }
            return
        }
        unavailableSince = nil
        let target = MTLRenderPassDescriptor()
        target.colorAttachments[0].texture = drawable.texture
        target.colorAttachments[0].loadAction = .clear
        target.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        target.colorAttachments[0].storeAction = .store
        let uniforms = SIMD4(Float(drawable.texture.width), Float(drawable.texture.height), Float(next), seed)
        guard renderer.draw(command: command, target: target, uniforms: uniforms, source: source, backdrop: backdrop)
        else { return end(notify: true) }
        lastFrame = now
        clock = next
        shared.withLock { $0.elapsed = next }
        command.present(drawable)
        command.commit()
    }
}
