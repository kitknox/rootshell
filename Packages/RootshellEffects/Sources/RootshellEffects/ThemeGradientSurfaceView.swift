//
//  ThemeGradientSurfaceView.swift
//  rootshell
//
//  Presents the Theme Gradient, as the terminal effect or the window backdrop,
//  from its own Metal layer at a low frame rate and resolution.
//

import SwiftUI
import MetalKit
import UIKit
import os

struct ThemeGradientView: View {
    @ObservedObject var effect: ThemeGradientEffect

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.terminalEffectBottomInset) private var bottomInset
    @Environment(\.terminalEffectRetainsState) private var inKeyboard

    var body: some View {
        ThemeGradientSurface(state: ThemeGradientSurfaceState(
            palette: effect.palette,
            intensity: effect.intensity,
            speed: effect.speed,
            drift: effect.drift && !reduceMotion,
            reduceMotion: reduceMotion,
            isBackdrop: effect.isBackdrop,
            inKeyboard: inKeyboard,
            bottomInset: effect.isBackdrop ? 0 : bottomInset,
            powerScale: EffectEnvironment.intervalScale()))
            .allowsHitTesting(false)
    }
}

struct ThemeGradientSurfaceState {
    var palette: ThemeGradientPalette
    var intensity: Double
    var speed: Double
    var drift: Bool
    var reduceMotion: Bool
    var isBackdrop: Bool
    /// The scene's state means nothing here; see `terminalEffectRetainsState`.
    var inKeyboard: Bool
    var bottomInset: CGFloat
    var powerScale: Double

    var isVisible: Bool { isBackdrop || intensity > 0 }
}

private struct ThemeGradientSurface: UIViewRepresentable {
    let state: ThemeGradientSurfaceState

    func makeUIView(context: Context) -> ThemeGradientMTKView {
        ThemeGradientMTKView(state: state)
    }

    func updateUIView(_ view: ThemeGradientMTKView, context: Context) {
        view.update(state)
    }

    static func dismantleUIView(_ view: ThemeGradientMTKView, coordinator: ()) {
        view.isPaused = true
        view.delegate = nil
    }
}

/// Draws a still frame in any foreground scene; animates only in the active
/// one, so unfocused windows and an inactive app cost nothing.
@MainActor
final class ThemeGradientMTKView: MTKView, MTKViewDelegate {
    private var state: ThemeGradientSurfaceState
    private var scene: ThemeGradientScene?
    // Starting from the uptime, a rebuilt view carries on where the last one was.
    private var motion = ThemeGradientMotion(phase: CACurrentMediaTime())
    private var fade = ThemeGradientColorFade()
    private var fraction = EffectSceneFraction()
    /// Drift was just switched; cleared by the frame that reaches the new state.
    private var settling = false
    private var sceneSuppressed = false
    private var appSuppressed = false
    private var redrawPending = false

    private var canDraw: Bool {
        guard scene != nil, state.isVisible, bounds.width > 0, bounds.height > 0, let window,
              UIApplication.shared.applicationState != .background else { return false }
        let activation = window.windowScene?.activationState
        return state.inKeyboard || activation == .foregroundActive || activation == .foregroundInactive
    }

    private var canAnimate: Bool {
        canDraw && !appSuppressed && !EffectEnvironment.isScrolling()
            && (state.inKeyboard || (!sceneSuppressed && window?.windowScene?.activationState == .foregroundActive))
            && UIApplication.shared.applicationState == .active
    }

    init(state: ThemeGradientSurfaceState) {
        self.state = state
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm
        isOpaque = false
        backgroundColor = .clear
        framebufferOnly = true
        autoResizeDrawable = false
        enableSetNeedsDisplay = false
        isPaused = true
        isUserInteractionEnabled = false
        if let layer = layer as? CAMetalLayer {
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.magnificationFilter = .linear
        }
        do {
            scene = try device.map { try ThemeGradientScene(device: $0) }
        } catch {
            Logger(subsystem: "com.rootshell", category: "ThemeGradient")
                .error("Theme Gradient unavailable: \(String(describing: error), privacy: .public)")
        }
        delegate = self

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillEnterForeground(_:)), name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillDeactivate), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(terminalScrollActivityChanged), name: EffectEnvironment.scrollActivityChanged, object: nil)
        update(state)
    }
    required init(coder: NSCoder) { fatalError("ThemeGradientMTKView is created programmatically") }
    deinit { NotificationCenter.default.removeObserver(self) }

    func update(_ state: ThemeGradientSurfaceState) {
        // The still gradient eases into the drift and back, unless motion is unwelcome.
        let turned = state.drift != self.state.drift && !state.reduceMotion
        self.state = state
        isHidden = !state.isVisible
        if turned { settling = true }
        if state.reduceMotion { settling = false }
        refreshActivity(redraw: true)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneSuppressed = window?.windowScene?.activationState != .foregroundActive
        appSuppressed = UIApplication.shared.applicationState != .active
        refreshActivity(redraw: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width > 0, bounds.height > 0 {
            let pixels = ThemeGradientScene.pixels(for: bounds.size)
            if drawableSize != pixels { drawableSize = pixels }
        }
        refreshActivity(redraw: true)
    }

    /// A running loop picks up changes on its next frame; a paused one draws once.
    private func refreshActivity(redraw: Bool) {
        isPaused = !((state.drift || settling) && canAnimate)
        if isPaused { motion.hold() }
        guard redraw, isPaused, !redrawPending else { return }
        redrawPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.redrawPending = false
            if self.isPaused, self.canDraw { self.draw() }
        }
    }

    // MARK: Frame

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let scene, canDraw, drawableSize.width > 0 else { return }
        let now = CACurrentMediaTime()
        let running = !isPaused && canAnimate
        motion.advance(to: now, speed: state.speed, drift: state.drift, running: running, eases: settling || state.drift)
        let colors = fade.colors(for: state.palette, at: now, animated: running)
        fraction.retarget(EffectSceneFraction.visible(height: bounds.height, bottomInset: state.bottomInset),
                          at: now, animated: running)
        settling = settling && motion.isSettling

        // Transitions get a smoother rate, then drop back
        let transitions = settling || fade.isRunning || fraction.isAnimating(at: now)
        let rate = transitions ? ThemeGradientScene.transitionFrameRate : ThemeGradientScene.driftFrameRate(speed: state.speed)
        let framesPerSecond = max(1, Int((transitions ? rate : rate / max(state.powerScale, 1)).rounded()))
        if preferredFramesPerSecond != framesPerSecond { preferredFramesPerSecond = framesPerSecond }

        autoreleasepool {
            guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let command = scene.queue.makeCommandBuffer() else { return }
            scene.encode(ThemeGradientFrame(size: bounds.size, sceneHeight: bounds.height * fraction.value(at: now),
                                            pose: motion.pose, colors: colors, isLight: state.palette.isLight,
                                            intensity: state.intensity, isBackdrop: state.isBackdrop),
                         pass: pass, pixelWidth: drawable.texture.width, command: command)
            command.present(drawable)
            command.commit()
        }
        if running, !state.drift, !settling { refreshActivity(redraw: false) }
    }

    // MARK: Activity

    @objc private func sceneWillDeactivate(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        sceneSuppressed = true
        refreshActivity(redraw: false)
    }
    @objc private func sceneDidActivate(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        sceneSuppressed = false
        refreshActivity(redraw: true)
    }
    @objc private func sceneWillEnterForeground(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        // Changes made while in the background were never drawn
        refreshActivity(redraw: true)
    }
    @objc private func appWillDeactivate() {
        appSuppressed = true
        refreshActivity(redraw: false)
    }
    @objc private func appDidActivate() {
        appSuppressed = false
        refreshActivity(redraw: true)
    }
    @objc private func terminalScrollActivityChanged() {
        refreshActivity(redraw: false)
    }
}
