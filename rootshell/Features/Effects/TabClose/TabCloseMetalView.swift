import MetalKit
import os

/// Own the transient textures for exactly one close. Only device-wide immutable
/// resources (programs and the photon orbit lookup) survive view teardown.
final class TabCloseMetalView: MTKView {
    var onFinish: (() -> Void)?
    var successorFrame: (() -> CGImage?)?

    private let effect: TabCloseEffect
    private let gpu: TabCloseGPU
    private let renderer: any TabCloseSceneRenderer
    private let source: MTLTexture
    private let seed: Float
    private var backdrop: MTLTexture?
    private var lastFrame: CFTimeInterval?
    private var elapsed: CFTimeInterval = 0
    private var unavailableSince: CFTimeInterval?

    private func finish() {
        isPaused = true
        onFinish?()
    }

    init?(effect: TabCloseEffect, source image: CGImage) {
        guard effect != .off, let gpu = TabCloseGPU.shared, let source = gpu.texture(from: image) else { return nil }
        let seed = Float.random(in: 0..<1024)
        switch effect {
        case .glass:
            guard let renderer = TabCloseGlassRenderer(gpu: gpu, width: image.width, height: image.height, seed: seed)
            else { return nil }
            self.renderer = renderer
        case .blackHole:
            guard let renderer = TabCloseHoleRenderer(gpu: gpu, width: image.width, height: image.height, seed: seed)
            else { return nil }
            self.renderer = renderer
        case .off:
            return nil
        }
        self.gpu = gpu
        self.source = source
        self.seed = seed
        self.effect = effect
        super.init(frame: .zero, device: gpu.device)
        backgroundColor = .clear
        isOpaque = false
        layer.isOpaque = false
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        preferredFramesPerSecond = 60
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let window else { return }
        let now = CACurrentMediaTime()
        guard !renderer.isFinished, !Ghostty.isSecureDrawProhibitedAtomic,
              window.windowScene?.activationState == .foregroundActive else {
            finish()
            return
        }
        // A delayed drawable must not skip the landing, hold or final light pulse.
        let nextElapsed = elapsed + min(1.0/15, now - (lastFrame ?? now))
        let progress = nextElapsed / effect.secondsPerMotionUnit
        // The selection changes after the close callback returns. Capture the
        // revealed tab once, before the fractured surface leaves its frame.
        if progress < 0.22, let successorFrame, let image = successorFrame() {
            self.successorFrame = nil
            backdrop = gpu.texture(from: image)
        }
        guard drawableSize.width > 0, drawableSize.height > 0,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let command = gpu.queue.makeCommandBuffer() else {
            let since = unavailableSince ?? now
            unavailableSince = since
            if now - since > 0.5 { finish() }
            return
        }
        unavailableSince = nil
        let uniforms = SIMD4(Float(drawableSize.width), Float(drawableSize.height), Float(progress), seed)
        guard renderer.draw(command: command, target: pass, uniforms: uniforms, source: source, backdrop: backdrop) else {
            finish()
            return
        }
        lastFrame = now
        elapsed = nextElapsed
        command.present(drawable)
        command.commit()
    }
}
