// EffectRenderThread.swift
// rootshell

import Foundation
import QuartzCore

/// One run-loop thread for Metal effects, so their frames never wait on the
/// main thread or delay its scroll and touch callbacks.
public nonisolated final class EffectRenderThread: Thread, @unchecked Sendable {
    public static let shared: EffectRenderThread = {
        let thread = EffectRenderThread()
        thread.start()
        thread.ready.wait()
        return thread
    }()

    private let ready = DispatchSemaphore(value: 0)
    /// Set before `ready` signals, then only used to schedule work on this thread.
    public private(set) var runLoop: RunLoop!
    private var cfRunLoop: CFRunLoop!

    override init() {
        super.init()
        name = "Effect render"
        qualityOfService = .userInteractive
    }

    public override func main() {
        runLoop = RunLoop.current
        cfRunLoop = CFRunLoopGetCurrent()
        // A port keeps the loop alive while nothing else is scheduled.
        runLoop.add(NSMachPort(), forMode: .default)
        ready.signal()
        while true { _ = runLoop.run(mode: .default, before: .distantFuture) }
    }

    public func perform(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(cfRunLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(cfRunLoop)
    }

    /// Shows drawables in one transaction with a change to their layers. Call it
    /// here once their command buffer is scheduled; `then` runs here afterwards.
    ///
    /// Apart from `drawableSize`, layer properties are only set on the main thread.
    /// Setting one here commits a transaction here, and a commit lays out the whole
    /// window: UIKit's pending views in it would be laid out off the main thread.
    func present(_ drawables: [any CAMetalDrawable], on layers: [CAMetalLayer],
                 change: @escaping @MainActor () -> Void, then: @escaping @Sendable () -> Void) {
        nonisolated(unsafe) let drawables = drawables, layers = layers
        DispatchQueue.main.async { [self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in layers { layer.presentsWithTransaction = true }
            change()
            for drawable in drawables { drawable.present() }
            CATransaction.commit()
            // The change has to be out before an ordinary present can overtake it.
            CATransaction.flush()
            for layer in layers { layer.presentsWithTransaction = false }
            perform(then)
        }
    }
}
