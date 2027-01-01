// SolarSurfaceView.swift
// rootshell

import Metal
import os
import QuartzCore
import Synchronization
import UIKit

/// What the main thread tells the renderer; read once per sync on the render thread.
nonisolated struct SolarSurfaceState: Sendable {
    var input: SolarSceneInput?
    var bounds = CGSize.zero
    var scale: CGFloat = 2
    /// The view's scene and the app are foreground-active.
    var active = false
    var redraw = false
}

/// Presents a SolarScene on two stacked layers from the effect render thread.
/// The sky covers most of the screen and barely moves, so it is redrawn a few
/// times a second; only the strip of water runs at full rate, which keeps the
/// system from recompositing the whole terminal for every wave. Rain and snow
/// fall on a third layer, there only while they do.
nonisolated final class SolarRenderer: NSObject, @unchecked Sendable {
    /// Drawable pixels per device pixel come in twelfths, so both layers' rows
    /// line up on whole pixels.
    private static let grain = 12
    private static let pixelBudget = 2_900_000.0
    /// Rows the two layers share, in device px, while one fades into the other.
    private static let overlap = 36

    private nonisolated struct Layout: Equatable {
        var device = SIMD2<Int>.zero      // view size in device px
        var twelfths = 12
        var split: Int?                   // device px where the water's layer starts
        var falls = false                 // rain or snow is on
        var scale: CGFloat = 2
    }
    private nonisolated final class Target {
        let layer = CAMetalLayer()
        let pass = MTLRenderPassDescriptor()
        var size = SIMD2<Int>.zero
    }

    private let device: MTLDevice
    private let onFailure: @Sendable () -> Void
    private let sky = Target()
    private let sea = Target()
    private let fall = Target()
    private let thread = EffectRenderThread.shared
    private let state = Mutex(SolarSurfaceState())
    private let inFlight = DispatchSemaphore(value: 2)
    private let logger = Logger(subsystem: "com.rootshell", category: "SolarRenderer")

    // Render thread only
    private var stars: [SolarStar]
    private var context: SolarGPUContext?
    private var scene: SolarScene?
    private var input: SolarSceneInput?
    private var bounds = CGSize.zero
    private var scale: CGFloat = 2
    private var active = false
    private var link: CADisplayLink?
    private var linkRate = 0.0
    private var stillTimer: Timer?
    private var releaseTimer: Timer?
    private var layout = Layout()
    /// The main thread has yet to show a frame with a new layout.
    private var handingOver = false
    private var fraction = EffectSceneFraction()
    private var lastSky = -Double.infinity
    private var skyWanted = true

    /// Pipelines and meshes are built on the render thread, so opening a
    /// terminal never waits for them. `onFailure` is called there too.
    @MainActor init(device: MTLDevice, host: CALayer, onFailure: @escaping @Sendable () -> Void) {
        self.device = device
        self.onFailure = onFailure
        stars = SolarStarField.records()
        super.init()
        for (target, name) in [(sky, "Solar sky"), (sea, "Solar sea"), (fall, "Solar rain and snow")] {
            let layer = target.layer
            layer.name = name
            layer.device = device
            layer.pixelFormat = .bgra8Unorm // The shaders encode sRGB exactly once.
            layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            layer.isOpaque = false
            layer.framebufferOnly = true
            layer.magnificationFilter = .linear
            layer.anchorPoint = .zero
            layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "hidden": NSNull(), "contentsScale": NSNull()]
            host.addSublayer(layer)
        }
        sea.layer.isHidden = true
        fall.layer.isHidden = true
        thread.perform { [self] in attach() }
    }

    // MARK: Main thread

    func post(_ change: (inout SolarSurfaceState) -> Void) {
        state.withLock { change(&$0) }
        thread.perform { [self] in sync() }
    }

    func stop() {
        thread.perform { [self] in
            link?.invalidate(); link = nil
            stillTimer?.invalidate(); stillTimer = nil
            releaseTimer?.invalidate(); releaseTimer = nil
        }
    }

    // MARK: Render thread

    private func attach() {
        do {
            let context = try SolarGPUContext.shared(device: device, stars: stars)
            self.context = context
            scene = try SolarScene(context: context)
        } catch {
            logger.error("Solar unavailable: \(String(describing: error), privacy: .public)")
            onFailure()
            return
        }
        stars = []
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.isPaused = true
        link.add(to: thread.runLoop, forMode: .default)
        self.link = link
        sync()
    }

    private func sync() {
        let posted = state.withLock { state in
            defer { state.redraw = false }
            return state
        }
        // While the scene follows the keyboard, the display link is already on it.
        let following = scene?.isReframing == true && posted.bounds == bounds && posted.scale == scale
        if posted.input != input || posted.bounds != bounds || posted.scale != scale || posted.redraw { skyWanted = true }
        input = posted.input
        bounds = posted.bounds
        scale = posted.scale
        active = posted.active
        refreshActivity()
        if skyWanted, active, !following { draw(now: CACurrentMediaTime()) }
    }

    /// Picks between the display link, a slow timer for a still picture, and rest.
    private func refreshActivity() {
        guard let link, let scene else { return }
        let running = active && input != nil && bounds.width >= 1
        let demand = scene.demand
        let moving = running && max(demand.sea, demand.sky, demand.fall) >= 1
        if moving {
            let rate = max(demand.sea, demand.sky, demand.fall, 8)
            if rate != linkRate {
                linkRate = rate
                link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(rate), maximum: Float(rate), preferred: Float(rate))
            }
        }
        link.isPaused = !moving
        if running && !moving {
            if stillTimer == nil {
                // Reduced motion: the sky still turns, one picture at a time.
                let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                    self?.skyWanted = true
                    self?.draw(now: CACurrentMediaTime())
                }
                thread.runLoop.add(timer, forMode: .default)
                stillTimer = timer
            }
        } else {
            stillTimer?.invalidate(); stillTimer = nil
        }
        if active {
            releaseTimer?.invalidate(); releaseTimer = nil
        } else if releaseTimer == nil {
            let timer = Timer(timeInterval: 30, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.releaseTimer = nil
                guard !self.active else { return }
                self.scene?.releaseTextures()
            }
            thread.runLoop.add(timer, forMode: .default)
            releaseTimer = timer
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard active else { return }
        draw(now: link.targetTimestamp)
    }

    private func draw(now: Double) {
        autoreleasepool {
            guard let context, let scene, let input, bounds.width >= 1, bounds.height >= 1 else { return }
            // Drop the frame rather than queue behind the main thread or the GPU.
            guard !handingOver, inFlight.wait(timeout: .now()) == .success else { return }
            var submitted = false
            defer { if !submitted { inFlight.signal() } }

            fraction.retarget(EffectSceneFraction.visible(height: bounds.height, bottomInset: input.bottomInset), at: now, animated: !input.reduceMotion)
            let visible = fraction.value(at: now)
            let reframing = fraction.isAnimating(at: now)

            var next = Self.layout(bounds: bounds, scale: scale)
            let height = next.device.y * next.twelfths / Self.grain
            let width = max(next.device.x * next.twelfths / Self.grain, 1)
            scene.isReframing = reframing
            scene.advance(input, now: now, wall: Date(), width: width, height: height,
                          pointScale: Double(scale) * Double(next.twelfths) / Double(Self.grain), visible: visible)
            let demand = scene.demand
            if input.showOcean, !reframing, demand.sea > demand.sky {
                let shared = Double(Self.overlap * next.twelfths / Self.grain)
                let top = Int(scene.jointTop(overlap: shared)) * Self.grain / next.twelfths
                let split = top / Self.grain * Self.grain
                if split > Self.grain, split < next.device.y - Self.overlap * 2 { next.split = split }
            }
            next.falls = scene.isFalling
            let relaid = next != layout
            let holdsWater = next.split == nil && (input.showOcean || reframing)
            let skyDue = skyWanted || relaid || holdsWater || now - lastSky >= 1 / max(demand.sky, 0.01) - 0.5 / max(linkRate, 1)
            guard let command = context.queue.makeCommandBuffer() else { return }
            command.label = "Solar frame"
            // Set every frame, so a resize that failed leaves nothing behind.
            resizeDrawables(next)
            var drawables: [CAMetalDrawable] = [], skyShown = false
            do {
                scene.prepareMaps(command)
                try scene.encodeShared(command, now: now, sky: skyDue)
                let split = next.split.map { $0 * next.twelfths / Self.grain }, shared = Self.overlap * next.twelfths / Self.grain
                if skyDue, let drawable = encode(command, sky, top: 0, layer: split == nil ? .whole : .upper(overlap: shared)) { drawables.append(drawable); skyShown = true }
                if let split, let drawable = encode(command, sea, top: split, layer: .lower(overlap: shared)) { drawables.append(drawable) }
                if next.falls, let drawable = encodeFall(command) { drawables.append(drawable) }
            } catch {
                logger.error("Solar frame failed: \(String(describing: error), privacy: .public)")
            }
            let semaphore = inFlight, logger = logger
            command.addCompletedHandler { completed in
                semaphore.signal()
                if let error = completed.error {
                    logger.error("Solar GPU frame failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            submitted = true
            if relaid {
                command.commit()
                command.waitUntilScheduled()
                // The layers change shape in one transaction with their pictures, all of them or none.
                if drawables.count == rows(next).count(where: { $0.rows != nil }) {
                    layout = next
                    handingOver = true
                    thread.present(drawables, on: [sky.layer, sea.layer, fall.layer]) { [self] in
                        arrange(next)
                    } then: { [self] in
                        handingOver = false
                        // A still picture has no display link to catch up with what changed meanwhile.
                        sync()
                    }
                } else {
                    skyShown = false
                }
            } else {
                for drawable in drawables { command.present(drawable) }
                command.commit()
            }
            if skyShown { lastSky = now; skyWanted = false }
        }
        refreshActivity()
    }

    private static func layout(bounds: CGSize, scale: CGFloat) -> Layout {
        let device = SIMD2(max(Int((bounds.width * scale).rounded(.up)), 1), max(Int((bounds.height * scale).rounded(.up)), 1))
        // Three-times screens gain nothing from the third sample of a sky.
        let fit = min(1, (pixelBudget / Double(device.x * device.y)).squareRoot(), 2 / max(Double(scale), 1), 8_192 / Double(max(device.x, device.y)))
        let twelfths = min(max(Int((fit * Double(grain) + 0.01).rounded(.down)), 2), grain)
        // Rows come in whole grains too; the surplus hangs below the view.
        let rows = (device.y + grain - 1) / grain * grain
        return Layout(device: SIMD2(device.x, rows), twelfths: twelfths, split: nil, scale: scale)
    }

    /// The device rows each layer covers; nil while it is hidden.
    private func rows(_ next: Layout) -> [(target: Target, rows: Range<Int>?)] {
        [(sky, 0..<(next.split.map { $0 + Self.overlap } ?? next.device.y)),
         (sea, next.split.map { $0..<next.device.y }),
         (fall, next.falls ? 0..<next.device.y : nil)]
    }

    private func resizeDrawables(_ next: Layout) {
        for case let (target, rows?) in rows(next) {
            target.layer.drawableSize = CGSize(width: max(next.device.x * next.twelfths / Self.grain, 1),
                                               height: max(rows.count * next.twelfths / Self.grain, 1))
        }
    }

    /// Main thread.
    private func arrange(_ next: Layout) {
        for (target, rows) in rows(next) {
            target.layer.isHidden = rows == nil
            guard let rows else { continue }
            target.layer.contentsScale = next.scale
            target.layer.frame = CGRect(x: 0, y: CGFloat(rows.lowerBound) / next.scale,
                                        width: CGFloat(next.device.x) / next.scale, height: CGFloat(rows.count) / next.scale)
        }
    }

    private func encode(_ command: MTLCommandBuffer, _ target: Target, top: Int, layer: SolarScene.Layer) -> CAMetalDrawable? {
        guard let scene, let drawable = target.layer.nextDrawable() else { return nil }
        let size = SIMD2(drawable.texture.width, drawable.texture.height)
        let pass = target.pass
        if size != target.size {
            func transient(_ format: MTLPixelFormat) -> MTLTexture? {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.x, height: size.y, mipmapped: false)
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = SolarGPUContext.sampleCount
                descriptor.usage = .renderTarget
                descriptor.storageMode = device.supportsFamily(.apple2) ? .memoryless : .private
                return device.makeTexture(descriptor: descriptor)
            }
            guard let color = transient(.bgra8Unorm), let depth = transient(.depth32Float) else { return nil }
            target.size = size
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .multisampleResolve
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.storeAction = .dontCare
        }
        pass.colorAttachments[0].resolveTexture = drawable.texture
        scene.encode(command, pass: pass, width: size.x, height: size.y, top: top, layer: layer)
        pass.colorAttachments[0].resolveTexture = nil
        return drawable
    }

    private func encodeFall(_ command: MTLCommandBuffer) -> CAMetalDrawable? {
        guard let scene, let drawable = fall.layer.nextDrawable() else { return nil }
        let pass = fall.pass
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        scene.encodeFall(command, pass: pass, width: drawable.texture.width, height: drawable.texture.height)
        pass.colorAttachments[0].texture = nil
        return drawable
    }
}

/// Hosts the renderer's layers and reports layout and activity to it. It
/// watches its own scene, so another window can't pause it.
final class SolarSurfaceView: UIView {
    /// The scene's state means nothing here; see `terminalEffectRetainsState`.
    var inKeyboard = false
    private var renderer: SolarRenderer?
    private var input: SolarSceneInput?
    private var sceneSuppressed = false
    private var appSuppressed = false
    private var postedBounds = CGSize(width: -1, height: -1)
    private var postedScale: CGFloat = 0

    private var canRender: Bool {
        window != nil && !isHidden && !appSuppressed
            && (inKeyboard || (!sceneSuppressed && window?.windowScene?.activationState == .foregroundActive))
            && UIApplication.shared.applicationState == .active
    }

    /// `onUnavailable` runs on the main actor when Metal can't start.
    init(onUnavailable: @escaping @MainActor @Sendable () -> Void) {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        let report: @Sendable () -> Void = { Task { @MainActor in onUnavailable() } }
        guard let device = MTLCreateSystemDefaultDevice() else { report(); return }
        renderer = SolarRenderer(device: device, host: layer, onFailure: report)
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: SolarSurfaceView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(appWillDeactivate), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidActivate), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    required init(coder: NSCoder) { fatalError("SolarSurfaceView is created programmatically") }
    deinit { NotificationCenter.default.removeObserver(self) }

    func update(_ input: SolarSceneInput) {
        guard input != self.input else { return }
        self.input = input
        renderer?.post { $0.input = input }
    }

    func tearDown() {
        renderer?.post { $0.active = false }
        renderer?.stop()
        renderer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneSuppressed = window?.windowScene?.activationState != .foregroundActive
        appSuppressed = UIApplication.shared.applicationState != .active
        postSize()
        refreshActivity(redraw: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        postSize()
    }

    private func postSize() {
        let size = bounds.size, scale = max(traitCollection.displayScale, 1)
        // Layout passes during scrolling leave the size alone; only a change redraws.
        guard size != postedBounds || scale != postedScale else { return }
        postedBounds = size
        postedScale = scale
        renderer?.post { $0.bounds = size; $0.scale = scale }
    }

    private func refreshActivity(redraw: Bool) {
        let active = canRender
        renderer?.post {
            $0.active = active
            if redraw { $0.redraw = true }
        }
    }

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
    @objc private func appWillDeactivate() {
        appSuppressed = true
        refreshActivity(redraw: false)
    }
    @objc private func appDidActivate() {
        appSuppressed = false
        refreshActivity(redraw: true)
    }
}
