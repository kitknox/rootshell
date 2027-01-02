import Metal
import QuartzCore
import Synchronization
import UIKit
import os

/// The app icon, bouncing off the screen for as long as sessions take to
/// return, or on show in Settings. Sizes itself to the middle of its bounds
/// and lets touches through.
public final class SessionRestoreView: UIView {
    /// Whether the icon is on screen, for text that would repeat it.
    public var onPresentingChange: ((Bool) -> Void)?
    /// Used from the next time it appears.
    public var icon = SessionRestoreIcon.blue
    /// On a light theme it casts a shadow; on a dark one it also sheds light.
    public var isLight = false {
        didSet { stage?.shared.withLock { [isLight] in $0.isLight = isLight } }
    }

    /// The icon takes two fifths of this at rest, or nearly three on show, and more as it leaps.
    private static let largestSide: CGFloat = 500

    private let isShowcase: Bool
    private nonisolated let drawProhibited: @Sendable () -> Bool
    /// Resizing a Metal layer marks its parent for layout; this one absorbs that.
    private let holder = CALayer()
    /// Made for each showing, so its drawables go when it does.
    private var metal: CAMetalLayer?
    private var stage: SessionRestoreStage?
    private var waiting: Task<Void, Never>?
    /// Wanted on screen, which may have to wait for a window or a size.
    private var ready: (pipeline: MTLRenderPipelineState, icon: SessionRestoreIcon)?
    private var isLeaving = false
    private var shown: SessionRestoreIcon?
    /// Another icon takes its place once it has left.
    private var isReplaced = false
    private var isOnShow = false
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    public init(isShowcase: Bool = false, drawProhibited: @escaping @Sendable () -> Bool) {
        self.isShowcase = isShowcase
        self.drawProhibited = drawProhibited
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isOpaque = false
        holder.actions = PaneFocusPicturePlayer.still
        layer.addSublayer(holder)
        // On show it also holds still under the system's alert about a new icon.
        let names = isShowcase
            ? [(UIApplication.willResignActiveNotification, true), (UIApplication.didBecomeActiveNotification, false)]
            : [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)]
        for (name, paused) in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(paused) }
            })
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        waiting?.cancel()
        stage?.cancel()
    }

    /// Puts an icon on show, after seeing off the one before it.
    public func show(_ icon: SessionRestoreIcon) {
        isOnShow = true
        guard icon != self.icon || (stage == nil && waiting == nil && ready == nil) else { return }
        self.icon = icon
        if stage != nil, shown != icon {
            isReplaced = true
            leave()
        } else {
            isReplaced = false
            if stage == nil { cancelWait() }
            wait()
        }
    }

    public func poke() { stage?.shared.withLock { $0.pokes += 1 } }

    /// Something is on its way back.
    public func wait() {
        if let stage {
            guard isLeaving else { return }
            isLeaving = false
            stage.shared.withLock { $0.isLeaving = false }
            onPresentingChange?(true)
            return
        }
        guard waiting == nil, ready == nil else { return }
        let icon = icon, program = SessionRestoreStage.program(for: icon.design)
        waiting = Task { [weak self] in
            guard let pipeline = await program.value, !Task.isCancelled, let self else { return }
            self.waiting = nil
            self.ready = (pipeline, icon)
            self.presentIfReady()
        }
    }

    private func cancelWait() {
        waiting?.cancel()
        waiting = nil
        ready = nil
    }

    /// Bounces out, over whatever came back.
    public func leave() {
        cancelWait()
        guard let stage, !isLeaving else { return }
        isLeaving = true
        stage.shared.withLock { $0.isLeaving = true }
        onPresentingChange?(false)
    }

    public func stop() {
        cancelWait()
        let wasPresenting = stage != nil && !isLeaving
        stage?.cancel()
        stage = nil
        shown = nil
        isLeaving = false
        isReplaced = false
        metal?.removeFromSuperlayer()
        metal = nil
        if wasPresenting { onPresentingChange?(false) }
    }

    private func presentIfReady() {
        guard let (pipeline, icon) = ready, window != nil, side >= 80, !drawProhibited(),
              let queue = pipeline.device.makeCommandQueue() else { return }
        ready = nil
        let metal = CAMetalLayer()
        metal.actions = PaneFocusPicturePlayer.still
        metal.device = pipeline.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metal.framebufferOnly = true
        metal.isOpaque = false
        holder.addSublayer(metal)
        self.metal = metal
        let stage = SessionRestoreStage(
            layer: metal, queue: queue, renderer: SessionRestoreRenderer(pipeline: pipeline), icon: icon, isLight: isLight,
            motion: SessionRestoreMotion(isShowcase ? .showcase : .waiting), drawProhibited: drawProhibited
        ) { [weak self] stage in
            // It may have been called back in the meantime.
            guard let self, self.stage === stage, self.isLeaving else { return }
            let isReplaced = self.isReplaced
            self.stop()
            if isReplaced { self.wait() }
        }
        self.stage = stage
        shown = icon
        layoutStage()
        let state = UIApplication.shared.applicationState
        if isShowcase ? state != .active : state == .background { stage.shared.withLock { $0.isPaused = true } }
        stage.start()
        onPresentingChange?(true)
    }

    private var side: CGFloat { min(bounds.width, bounds.height, Self.largestSide) }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutStage()
        presentIfReady()
    }

    private func layoutStage() {
        guard let metal, side >= 1 else { return }
        let scale = traitCollection.displayScale, pixels = (side * scale).rounded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.frame = CGRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        metal.frame = holder.bounds
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: pixels, height: pixels)
        CATransaction.commit()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
        } else if isOnShow {
            // A list takes its rows off screen and brings them back.
            wait()
        }
    }

    private func setPaused(_ paused: Bool) {
        // A goodbye seen only after coming back would be for nothing.
        if paused, isLeaving, !isReplaced { return stop() }
        stage?.shared.withLock { $0.isPaused = paused }
        if !paused { presentIfReady() }
    }
}

/// Runs the icon on the effect render thread, so launch work on the main
/// thread never makes it stutter.
nonisolated final class SessionRestoreStage: NSObject, @unchecked Sendable {
    struct Shared: Sendable {
        var isLight: Bool
        var isLeaving = false
        var isPaused = false
        var pokes = 0
    }

    typealias Program = Task<MTLRenderPipelineState?, Never>
    private static let programs = OSAllocatedUnfairLock(initialState: [SessionRestoreIcon.Design: Program]())

    /// Each design is compiled once, away from the main thread, the first time something waits with it.
    static func program(for design: SessionRestoreIcon.Design) -> Program {
        programs.withLock { programs in
            if let program = programs[design] { return program }
            let program = Program.detached(priority: .userInitiated) {
                guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
                do {
                    return try SessionRestoreRenderer.makePipeline(device: device, library: library, design: design)
                } catch {
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "rootshell", category: "SessionRestore")
                        .error("Session restore pipeline failed: \(error.localizedDescription)")
                    return nil
                }
            }
            programs[design] = program
            return program
        }
    }

    let shared: OSAllocatedUnfairLock<Shared>
    private let layer: CAMetalLayer
    private let queue: MTLCommandQueue
    private let renderer: SessionRestoreRenderer
    private let icon: SessionRestoreIcon
    private let gate: PaneFocusGate
    private let inFlight = DispatchSemaphore(value: 2)
    private let onGone: @MainActor (SessionRestoreStage) -> Void

    // Render thread only
    private let motion: SessionRestoreMotion
    private var pokes = 0
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var frameRate: Float = 0
    private var hasReportedGone = false

    init(layer: CAMetalLayer, queue: MTLCommandQueue, renderer: SessionRestoreRenderer, icon: SessionRestoreIcon, isLight: Bool,
         motion: SessionRestoreMotion, drawProhibited: @escaping @Sendable () -> Bool, onGone: @escaping @MainActor (SessionRestoreStage) -> Void) {
        self.layer = layer
        self.queue = queue
        self.renderer = renderer
        self.icon = icon
        self.motion = motion
        self.onGone = onGone
        shared = OSAllocatedUnfairLock(initialState: Shared(isLight: isLight))
        gate = PaneFocusGate(drawProhibited: drawProhibited)
    }

    func start() {
        let thread = EffectRenderThread.shared
        thread.perform { [self] in
            guard !gate.isCancelled else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            setFrameRate(120)
            link.add(to: thread.runLoop, forMode: .default)
        }
    }

    /// Nothing is submitted once this returns.
    func cancel() { gate.cancel() }

    private func setFrameRate(_ rate: Float) {
        guard rate != frameRate else { return }
        frameRate = rate
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, rate), maximum: rate, preferred: rate)
    }

    @objc private func tick(_ link: CADisplayLink) {
        if gate.isCancelled {
            link.invalidate()
            self.link = nil
            return
        }
        let now = link.targetTimestamp, state = shared.withLock { $0 }
        guard !state.isPaused, !gate.isClosed else {
            lastFrame = nil
            return
        }
        guard inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }

        if state.isLeaving { motion.leave() } else { motion.arrive() }
        if state.pokes != pokes {
            pokes = state.pokes
            motion.poke()
        }
        let pose = motion.step(Float(max(0, now - (lastFrame ?? now))))
        lastFrame = now
        setFrameRate(motion.isResting ? 30 : 120)
        if motion.isGone != hasReportedGone {
            hasReportedGone = motion.isGone
            if hasReportedGone { Task { @MainActor [self] in onGone(self) } }
        }
        autoreleasepool {
            guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
                  renderer.encode(command, target: drawable.texture, pose: pose, icon: icon,
                                  field: motion.field, isLight: state.isLight) else { return }
            // The device can lock while the frame is drawn, so ask again here.
            submitted = gate.submit {
                command.addCompletedHandler { [inFlight] _ in inFlight.signal() }
                command.present(drawable)
                command.commit()
            }
        }
    }
}
