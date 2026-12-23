// AquariumRenderer.swift
// rootshell

import MetalKit
import QuartzCore
import os

/// One set of GPU assets for every aquarium on screen, built off the main thread.
@MainActor
enum AquariumAssetStore {
    private static weak var cached: AquariumAssets?
    private static var loading: Task<AquariumAssets, Error>?

    static func load(device: MTLDevice, skinWidth: Int) async throws -> AquariumAssets {
        if let cached { return cached }
        let task = loading ?? Task.detached(priority: .userInitiated) { try AquariumAssets(device: device, skinWidth: skinWidth) }
        loading = task
        defer { loading = nil }
        let assets = try await task.value
        cached = assets
        return assets
    }
}

/// Connects an `AquariumScene` to a view. MTKView invokes its delegate on the
/// main-thread display loop; GPU completion handlers touch only the semaphore
/// and logger, never the scene or UI.
@MainActor
final class AquariumRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let queueLimit = DispatchSemaphore(value: AquariumScene.framesInFlight)
    private let logger = Logger(subsystem: "com.rootshell.aquarium", category: "Renderer")
    private var assets: AquariumAssets?
    private var scene: AquariumScene?
    private var loading: Task<Void, Never>?

    private var configuration = AquariumConfiguration()
    private var palette: AquariumPalette?
    private var powerScale: Double = 1
    private var bottomInset: CGFloat = 0
    private var sceneFraction = EffectSceneFraction()

    /// Nothing more to draw while the aquarium is held still.
    var isSettled: Bool { configuration.intensity == 0 || scene?.isSettled == true }

    init(device: MTLDevice) {
        self.device = device
        super.init()
    }
    deinit { loading?.cancel() }

    /// Loads the assets, then starts `view`. Calls `failure` if Metal cannot run the scene.
    func start(_ view: AquariumMTKView, failure: @escaping @MainActor () -> Void) {
        // Phones draw fish smaller, so half the texture detail is already sharp.
        let skinWidth = view.traitCollection.userInterfaceIdiom == .phone ? 512 : 1024
        loading = Task { [weak self, weak view, device, logger] in
            do {
                let assets = try await AquariumAssetStore.load(device: device, skinWidth: skinWidth)
                guard !Task.isCancelled, let self, let view else { return }
                self.assets = assets
                self.scene = try AquariumScene(assets: assets, destination: .current)
                view.refreshActivity(redraw: true)
            } catch {
                logger.error("Aquarium unavailable; using static water: \(String(describing: error), privacy: .public)")
                failure()
            }
        }
    }

    func update(configuration: AquariumConfiguration, palette: AquariumPalette, powerScale: Double,
                reduceMotion: Bool, bottomInset: CGFloat, view: AquariumMTKView) {
        self.configuration = configuration.sanitized()
        self.palette = palette
        self.powerScale = max(powerScale.isFinite ? powerScale : 1, 1)
        self.bottomInset = bottomInset
        view.preferredFramesPerSecond = max(15, Int(Double(effectiveQuality.framesPerSecond) / self.powerScale))
        resize(view)
        view.freezeAnimation = reduceMotion || configuration.paused || configuration.speed == 0 || configuration.intensity == 0
        view.refreshActivity(redraw: true)
    }

    private var effectiveQuality: AquariumConfiguration.Quality {
        powerScale > 1 ? .economical : configuration.quality
    }

    func suspendClock() { scene?.suspendClock() }

    func resize(_ view: MTKView) {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return }
        let scale = min(max(Double(view.traitCollection.displayScale), 1), 2)
        let width = Double(view.bounds.width) * scale
        let height = Double(view.bounds.height) * scale
        let multiplier = min(1, sqrt(effectiveQuality.pixelBudget / max(width * height, 1)), 4096 / max(width, height))
        let size = CGSize(width: max(1, (width * multiplier).rounded(.down)),
                          height: max(1, (height * multiplier).rounded(.down)))
        if view.drawableSize != size { view.drawableSize = size }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // The scene replaces its textures lazily, and submitted command buffers
        // retain the old ones until the GPU has finished using them.
    }

    func draw(in view: MTKView) {
        guard let view = view as? AquariumMTKView, view.canRender, scene != nil,
              view.drawableSize.width >= 1, view.drawableSize.height >= 1 else { return }
        autoreleasepool { drawFrame(view) }
        // A still aquarium stops once its picture is complete.
        if view.freezeAnimation { view.refreshActivity(redraw: false) }
    }

    private func drawFrame(_ view: AquariumMTKView) {
        // Never wait on the GPU on the terminal/UI thread. Drop the effect frame instead.
        guard let assets, let scene, let palette, queueLimit.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { queueLimit.signal() } }
        guard let drawable = view.currentDrawable, let command = assets.queue.makeCommandBuffer() else { return }
        command.label = "Aquarium frame"
        let now = CACurrentMediaTime()
        // The tank rests above the keyboard and carries on beneath it.
        sceneFraction.retarget(EffectSceneFraction.visible(height: view.bounds.height, bottomInset: bottomInset),
                               at: now, animated: !view.freezeAnimation)
        if configuration.intensity > 0 {
            scene.configuration = configuration
            scene.palette = palette
            scene.quality = effectiveQuality
            do {
                try scene.encode(.init(target: drawable.texture, now: now, fraction: Float(sceneFraction.value(at: now)),
                                       paused: view.freezeAnimation), into: command)
            } catch {
                logger.error("Aquarium frame failed: \(String(describing: error), privacy: .public)")
                stop(view)
                return
            }
        } else if let pass = view.currentRenderPassDescriptor {
            command.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
        }
        command.present(drawable)
        command.addCompletedHandler { [queueLimit, logger] completed in
            queueLimit.signal()
            if let error = completed.error {
                logger.error("Aquarium GPU frame failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        submitted = true
        command.commit()
    }

    private func stop(_ view: AquariumMTKView) {
        scene = nil
        view.refreshActivity(redraw: false)
    }

    /// Whether there is a scene to show yet.
    var isReady: Bool { scene != nil }
}
