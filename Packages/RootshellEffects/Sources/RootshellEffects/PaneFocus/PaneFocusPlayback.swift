import Metal
import QuartzCore
import Synchronization

/// Decides, at the moment of submission, whether a frame may still go to the GPU.
nonisolated final class PaneFocusGate: Sendable {
    private let cancelled = Mutex(false)
    private let drawProhibited: @Sendable () -> Bool

    init(drawProhibited: @escaping @Sendable () -> Bool) { self.drawProhibited = drawProhibited }

    var isCancelled: Bool { cancelled.withLock { $0 } }
    var isClosed: Bool { isCancelled || drawProhibited() }

    /// Waits out a submission in progress; none begins after this returns.
    func cancel() { cancelled.withLock { $0 = true } }

    /// Runs `work` unless the gate has closed. False when it did not run.
    func submit(_ work: () -> Void) -> Bool {
        cancelled.withLock { cancelled in
            guard !cancelled, !drawProhibited() else { return false }
            work()
            return true
        }
    }
}

/// Runs one Metal layer on the effect render thread until its timeline ends.
/// `render` belongs to that thread; `onEnd` arrives on the main actor.
nonisolated final class PaneFocusPlayback: NSObject, @unchecked Sendable {
    typealias Render = (MTLCommandBuffer, MTLTexture, Float) -> Bool

    private static let framesInFlight = 2
    /// A stalled layer gives up here, so nothing is left covering a terminal.
    private static let patience: CFTimeInterval = 0.4

    private let layer: CAMetalLayer
    private let queue: MTLCommandQueue
    private let duration: Float
    private let frameRate: Float
    private let render: Render
    private let gate: PaneFocusGate
    private let onEnd: @MainActor @Sendable () -> Void
    private let inFlight = DispatchSemaphore(value: framesInFlight)

    // Render thread only
    private var link: CADisplayLink?
    private var clock: CFTimeInterval = 0
    private var lastFrame: CFTimeInterval?
    private var lastSubmitted: CFTimeInterval?

    init(layer: CAMetalLayer, queue: MTLCommandQueue, duration: Float, frameRate: Float,
         drawProhibited: @escaping @Sendable () -> Bool, render: @escaping Render,
         onEnd: @escaping @MainActor @Sendable () -> Void) {
        self.layer = layer
        self.queue = queue
        self.duration = duration
        self.frameRate = frameRate
        gate = PaneFocusGate(drawProhibited: drawProhibited)
        self.render = render
        self.onEnd = onEnd
    }

    func start() {
        let thread = EffectRenderThread.shared
        thread.perform { [self] in
            guard !gate.isCancelled else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: min(30, frameRate), maximum: frameRate, preferred: frameRate)
            link.add(to: thread.runLoop, forMode: .default)
            self.link = link
        }
    }

    /// Nothing is submitted once this returns, not even a frame being drawn now.
    func cancel() { gate.cancel() }

    /// Draws the first frame inside the caller's transaction, so the layer
    /// appears together with whatever else that transaction changes.
    func presentFirstFrame() -> Bool {
        layer.presentsWithTransaction = true
        guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
              render(command, drawable.texture, 0) else { return false }
        return gate.submit {
            command.commit()
            command.waitUntilScheduled()
            drawable.present()
        }
    }

    private func end(notify: Bool) {
        link?.invalidate()
        link = nil
        if notify { Task { @MainActor [onEnd] in onEnd() } }
    }

    @objc private func tick(_ link: CADisplayLink) {
        if gate.isCancelled { return end(notify: false) }
        let now = link.targetTimestamp
        guard Float(clock) < duration, !gate.isClosed,
              now - (lastSubmitted ?? now) < Self.patience else { return end(notify: true) }
        if lastSubmitted == nil { lastSubmitted = now }
        // Drop the frame rather than queue behind the GPU: other effects share this thread.
        guard inFlight.wait(timeout: .now()) == .success else { return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }
        // A late frame resumes the motion instead of skipping past it.
        let next = clock + min(1.0 / 20, max(0, now - (lastFrame ?? now)))
        autoreleasepool {
            guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
                  render(command, drawable.texture, Float(next)) else { return }
            // The device can lock while the frame is drawn, so ask again here.
            submitted = gate.submit {
                command.addCompletedHandler { [inFlight] _ in inFlight.signal() }
                command.present(drawable)
                command.commit()
            }
            guard submitted else { return }
            clock = next
            lastFrame = now
            lastSubmitted = now
        }
    }
}
