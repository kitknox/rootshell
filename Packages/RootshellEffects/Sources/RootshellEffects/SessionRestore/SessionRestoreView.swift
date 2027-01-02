import Metal
import QuartzCore
import Synchronization
import UIKit
import os

/// One pane of a tab that came back, in the view's coordinates.
public struct SessionRestorePane {
    public var frame: CGRect
    /// The pane's cursor cell, if it can be seen.
    public var cursor: CGRect?
    /// The layer whose `contents` is the pane's live picture.
    public var picture: CALayer?
    /// False while a terminal has yet to draw its first frame.
    public var hasDrawn: Bool

    public init(frame: CGRect, cursor: CGRect? = nil, picture: CALayer? = nil, hasDrawn: Bool = true) {
        self.hasDrawn = hasDrawn
        self.frame = frame
        self.cursor = cursor
        self.picture = picture
    }
}

/// Keeps a window company while its sessions return, then sets its panes down
/// where they belong. It only ever covers a terminal for the landing.
public final class SessionRestoreView: UIView {
    /// Whether the scene is on screen, for text that would repeat it.
    public var onPresentingChange: ((Bool) -> Void)?
    public var palette = SessionRestorePalette(background: .zero, lights: []) {
        didSet {
            guard palette != oldValue else { return }
            stage?.shared.withLock { [palette] in $0.palette = palette }
        }
    }

    /// A quick return shows nothing at all.
    private static let patience: Duration = .milliseconds(450)
    private static let fade: CFTimeInterval = 0.16
    /// How long a tab on display may take to attach and draw its panes.
    private static let grace: CFTimeInterval = 0.5

    private nonisolated let drawProhibited: @Sendable () -> Bool
    /// Hides the finished tab under the slabs that are about to become it.
    private let cover = CALayer()
    /// Resizing a Metal layer marks its parent for layout; this one absorbs that.
    private let holder = CALayer()
    /// Made for each showing, so its drawables go when it does.
    private var metal: CAMetalLayer?
    private var stage: SessionRestoreStage?
    private var waiting: Task<Void, Never>?
    private var isLeaving = false

    private var pictures: PaneFocusPictureSource?
    private var panes: (() -> [SessionRestorePane])?
    private var readyAt: CFTimeInterval?
    private var landedAt: CFTimeInterval?
    private var link: CADisplayLink?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    public init(drawProhibited: @escaping @Sendable () -> Bool) {
        self.drawProhibited = drawProhibited
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isOpaque = false
        for layer in [cover, holder] { layer.actions = PaneFocusPicturePlayer.still }
        cover.isHidden = true
        layer.addSublayer(cover)
        layer.addSublayer(holder)
        for (name, paused) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appMoved(toBackground: paused) }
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

    public var isActive: Bool { (waiting != nil || stage != nil) && !isLeaving }

    // MARK: - Cues

    /// Something is on its way back. Appears only once that takes a moment.
    public func wait() {
        if isLeaving { stop() }
        if landedAt == nil { forgetPanes() }
        guard waiting == nil, stage == nil else { return }
        let program = SessionRestoreStage.program
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            guard let pipeline = await program.value, !Task.isCancelled, let self else { return }
            self.waiting = nil
            self.present(pipeline)
        }
    }

    public func wake() { stage?.send(.wake) }

    public func gather(_ panes: [SessionRestorePane]) {
        let slots = panes.compactMap(slot)
        if !slots.isEmpty { stage?.send(.gather(slots)) }
    }

    /// The tab is on screen underneath. `panes` is asked again every frame: a
    /// placeholder gets its panes after it is shown, and a keyboard can resize
    /// them on the way down.
    public func land(on panes: @escaping () -> [SessionRestorePane]) {
        guard self.panes == nil else { return }
        guard let stage, window != nil, !drawProhibited() else { return stop() }
        self.panes = panes
        readyAt = CACurrentMediaTime()
        cover.backgroundColor = UIColor(
            red: CGFloat(palette.background.x), green: CGFloat(palette.background.y),
            blue: CGFloat(palette.background.z), alpha: 1).cgColor
        cover.frame = bounds
        cover.isHidden = false
        stage.send(.wake)
        let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        step()
    }

    private func forgetPanes() {
        link?.invalidate()
        link = nil
        panes = nil
        readyAt = nil
        cover.isHidden = true
    }

    /// Nothing to land on: a prompt, an error or another tab takes over.
    public func leave() {
        guard landedAt == nil, !isLeaving else { return }
        guard stage != nil else { return stop() }
        link?.invalidate()
        link = nil
        isLeaving = true
        onPresentingChange?(false)
        UIView.animate(withDuration: 0.22) { self.alpha = 0 } completion: { _ in
            if self.isLeaving { self.stop() }
        }
    }

    public func stop() {
        waiting?.cancel()
        waiting = nil
        forgetPanes()
        let wasPresenting = stage != nil && !isLeaving
        stage?.cancel()
        stage = nil
        pictures = nil
        landedAt = nil
        isLeaving = false
        metal?.removeFromSuperlayer()
        metal = nil
        layer.removeAllAnimations()
        alpha = 1
        if wasPresenting { onPresentingChange?(false) }
    }

    // MARK: - Running

    private func present(_ pipeline: MTLRenderPipelineState) {
        guard window != nil, bounds.width >= 80, bounds.height >= 80, !drawProhibited(),
              let renderer = SessionRestoreRenderer(pipeline: pipeline), let queue = pipeline.device.makeCommandQueue() else { return }
        let metal = CAMetalLayer()
        metal.actions = PaneFocusPicturePlayer.still
        metal.device = pipeline.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        metal.isOpaque = false
        holder.addSublayer(metal)
        self.metal = metal
        let stage = SessionRestoreStage(
            layer: metal, queue: queue, renderer: renderer, aspect: Float(bounds.width / bounds.height),
            palette: palette, drawProhibited: drawProhibited)
        self.stage = stage
        layoutStage()
        if UIApplication.shared.applicationState == .background { stage.shared.withLock { $0.isPaused = true } }
        stage.start()
        onPresentingChange?(true)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layoutStage()
    }

    private func layoutStage() {
        guard let stage, let metal, bounds.width >= 1, bounds.height >= 1 else { return }
        // Glass in motion gains nothing from a third pixel per point.
        let scale = min(traitCollection.displayScale, 2, (3_200_000 / (bounds.width * bounds.height)).squareRoot())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        holder.frame = bounds
        metal.frame = bounds
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        CATransaction.commit()
        let aspect = Float(bounds.width / bounds.height)
        stage.shared.withLock { $0.aspect = aspect }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }

    private func appMoved(toBackground: Bool) {
        // A landing seen only after coming back would just be in the way.
        if toBackground, landedAt != nil { return stop() }
        stage?.shared.withLock { $0.isPaused = toBackground }
    }

    fileprivate func step() {
        guard let panes, let readyAt, let stage else { return stop() }
        guard let landedAt else {
            let now = panes(), slots = now.compactMap(slot)
            let isComplete = !slots.isEmpty && now.allSatisfy(\.hasDrawn)
            // Terminals reach past this view, under the home indicator.
            cover.frame = now.reduce(bounds) { $0.union($1.frame) }
            guard isComplete || CACurrentMediaTime() - readyAt > Self.grace else { return }
            guard !slots.isEmpty, let device = metal?.device else { return leave() }
            let start = CACurrentMediaTime()
            self.landedAt = start
            pictures = PaneFocusPictureSource(device: device)
            share(now)
            return stage.send(.land(slots, at: start))
        }
        let elapsed = CACurrentMediaTime() - landedAt, fadeStart = CFTimeInterval(SessionRestoreMotion.landing) - 0.05
        guard elapsed < fadeStart + Self.fade, !drawProhibited() else { return stop() }
        let now = panes(), slots = now.compactMap(slot)
        guard !slots.isEmpty else { return stop() }
        share(now)
        stage.send(.land(slots, at: landedAt))
        alpha = 1 - max(0, elapsed - fadeStart) / Self.fade
    }

    private func share(_ panes: [SessionRestorePane]) {
        guard let stage, let pictures else { return }
        var shown: [Int: SessionRestoreRenderer.Picture] = [:]
        for (i, pane) in panes.filter({ slot($0) != nil }).enumerated() {
            guard let layer = pane.picture, !layer.isHidden, let frame = pictures.frame(from: layer.contents) else { continue }
            var sits = layer.convert(layer.bounds, to: self.layer)
            if layer.contentsGravity != .resize, layer.contentsScale > 0 {
                sits.size = CGSize(width: CGFloat(frame.texture.width) / layer.contentsScale,
                                   height: CGFloat(frame.texture.height) / layer.contentsScale)
            }
            let size = pane.frame.size
            shown[i] = .init(texture: frame.texture, isLinear: frame.isExtended, place: SIMD4(
                Float((sits.minX - pane.frame.minX) / size.width), Float((sits.minY - pane.frame.minY) / size.height),
                Float(sits.width / size.width), Float(sits.height / size.height)))
        }
        stage.shared.withLock { [shown] in $0.pictures = shown }
    }

    private func slot(_ pane: SessionRestorePane) -> SessionRestoreSlot? {
        let frame = pane.frame
        guard bounds.width >= 1, bounds.height >= 1, frame.width >= 8, frame.height >= 8 else { return nil }
        func fraction(_ x: CGFloat, _ y: CGFloat, of size: CGSize) -> SIMD2<Float> {
            SIMD2(Float(x / size.width), Float(y / size.height))
        }
        let cursor = pane.cursor.map { cell in
            SIMD4(lowHalf: fraction(cell.midX - frame.minX, cell.midY - frame.minY, of: frame.size),
                  highHalf: fraction(cell.width, cell.height, of: frame.size))
        }
        return SessionRestoreSlot(
            center: fraction(frame.midX - bounds.minX, frame.midY - bounds.minY, of: bounds.size),
            size: fraction(frame.width, frame.height, of: bounds.size), cursor: cursor)
    }

    /// Breaks the display link's strong reference to the view.
    private final class Tick: NSObject {
        weak var view: SessionRestoreView?
        init(_ view: SessionRestoreView) { self.view = view }
        @objc func tick(_ link: CADisplayLink) {
            if let view { view.step() } else { link.invalidate() }
        }
    }
}

/// Runs the scene on the effect render thread, so launch work on the main
/// thread never makes it stutter.
nonisolated final class SessionRestoreStage: NSObject, @unchecked Sendable {
    enum Cue {
        case wake
        case gather([SessionRestoreSlot])
        case land([SessionRestoreSlot], at: CFTimeInterval)
    }
    struct Shared: @unchecked Sendable {
        var cues: [Cue] = []
        var pictures: [Int: SessionRestoreRenderer.Picture] = [:]
        var palette: SessionRestorePalette
        var aspect: Float
        var isPaused = false
    }

    /// Compiled once, away from the main thread, the first time something waits.
    static let program = Task<MTLRenderPipelineState?, Never>.detached(priority: .userInitiated) {
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        do {
            return try SessionRestoreRenderer.makePipeline(device: device, library: library)
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "rootshell", category: "SessionRestore")
                .error("Session restore pipeline failed: \(error.localizedDescription)")
            return nil
        }
    }

    let shared: OSAllocatedUnfairLock<Shared>
    private let layer: CAMetalLayer
    private let queue: MTLCommandQueue
    private let renderer: SessionRestoreRenderer
    private let gate: PaneFocusGate
    private let inFlight = DispatchSemaphore(value: 2)

    // Render thread only
    private let motion: SessionRestoreMotion
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var landedAt: CFTimeInterval?
    private var frameRate: Float = 0

    init(layer: CAMetalLayer, queue: MTLCommandQueue, renderer: SessionRestoreRenderer, aspect: Float,
         palette: SessionRestorePalette, drawProhibited: @escaping @Sendable () -> Bool) {
        self.layer = layer
        self.queue = queue
        self.renderer = renderer
        shared = OSAllocatedUnfairLock(initialState: Shared(palette: palette, aspect: aspect))
        motion = SessionRestoreMotion(aspect: aspect)
        gate = PaneFocusGate(drawProhibited: drawProhibited)
    }

    func start() {
        let thread = EffectRenderThread.shared
        thread.perform { [self] in
            guard !gate.isCancelled else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            self.link = link
            setFrameRate(60)
            link.add(to: thread.runLoop, forMode: .default)
        }
    }

    func send(_ cue: Cue) { shared.withLock { $0.cues.append(cue) } }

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
        let now = link.targetTimestamp
        let state = shared.withLock { state in
            defer { if !state.isPaused { state.cues.removeAll() } }
            return state
        }
        guard !state.isPaused, !gate.isClosed else {
            lastFrame = nil
            return
        }
        guard inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }

        motion.setAspect(state.aspect)
        for cue in state.cues {
            switch cue {
            case .wake: motion.wake()
            case .gather(let slots): motion.gather(into: slots)
            case .land(let slots, let start):
                motion.land(on: slots)
                landedAt = landedAt ?? start
            }
        }
        setFrameRate(landedAt != nil ? 120 : (motion.isDozing ? 30 : 60))
        let elapsed = min(1.0 / 15, max(0, now - (lastFrame ?? now)))
        lastFrame = now
        let slabs = motion.step(Float(elapsed), landed: Float(max(0, now - (landedAt ?? now))))
        autoreleasepool {
            guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
                  renderer.encode(command, target: drawable.texture, motion: motion, slabs: slabs,
                                  palette: state.palette, pictures: state.pictures) else { return }
            // The device can lock while the frame is drawn, so ask again here.
            submitted = gate.submit {
                command.addCompletedHandler { [inFlight] _ in inFlight.signal() }
                command.present(drawable)
                command.commit()
            }
        }
    }
}
