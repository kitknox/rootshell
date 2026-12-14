import GameController
import os
import UIKit

/// One repeat owner per terminal. UIKit delivers the initial keystroke even
/// when GameController has already seen its release.
@MainActor
final class TerminalKeyRepeatManager {
    private static let logger = Logger(subsystem: "com.rootshell", category: "Keyboard")
    private weak var currentPress: UIPress?
    private var keyCode: UIKeyboardHIDUsage?
    private var sawPhysicalDown = false
    private let isPressed: (UIKeyboardHIDUsage) -> Bool?
    /// Read as each repeat is armed, so a changed setting takes effect at the next press.
    private let timing: () -> KeyRepeatTiming
    private(set) var timer: Timer?

    // UIPress.timestamp can change as the press moves through its phases.
    private var beganAt: TimeInterval = 0

    // A physical tap can finish before UIKit delivers its key-down. Keep
    // just the most recent release observation per key, in UIKit's uptime
    // clock. The callback may itself be delayed relative to a newer press.
    private nonisolated static let lastRelease = OSAllocatedUnfairLock(initialState: [Int: TimeInterval]())

    nonisolated static func notePhysicalRelease(_ code: GCKeyCode) {
        let now = ProcessInfo.processInfo.systemUptime
        lastRelease.withLock { $0[code.rawValue] = now }
    }

    init(isPressed: @escaping (UIKeyboardHIDUsage) -> Bool? = { usage in
        #if os(visionOS)
        return nil
        #else
        let code = GCKeyCode(rawValue: Int(usage.rawValue))
        return GCKeyboard.coalesced?.keyboardInput?.button(forKeyCode: code)?.isPressed
        #endif
    }, timing: @escaping () -> KeyRepeatTiming = { .defaultHardware }) {
        self.isPressed = isPressed
        self.timing = timing
    }

    /// Claim the press before calling delegates. A nested release, cancellation
    /// or newer press must win even if the original handler hasn't returned.
    func begin(_ press: UIPress) {
        stop()
        guard let usage = press.key?.keyCode else { return }
        currentPress = press
        keyCode = usage
        let timestamp = press.timestamp
        beganAt = timestamp > 0 ? timestamp : ProcessInfo.processInfo.systemUptime
        sawPhysicalDown = isPressed(usage) == true
    }

    func start(for press: UIPress, action: @escaping () -> Void) {
        guard currentPress === press, let keyCode else {
            Self.logger.notice("Skipped key repeat because the press ended or was superseded during input handling")
            return
        }
        guard timer == nil else { return }
        let timing = self.timing()
        guard timing.isEnabled else { return }
        sawPhysicalDown = sawPhysicalDown || isPressed(keyCode) == true
        schedule(after: timing.delay, repeats: false) { [weak self] in
            self?.schedule(after: timing.interval, repeats: true, action: action)
        }
    }

    private func schedule(after interval: TimeInterval, repeats: Bool, action: @escaping () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { [weak self] sender in
            MainActor.assumeIsolated {
                guard let self, self.timer === sender else {
                    sender.invalidate()
                    return
                }
                guard self.shouldRepeat() else {
                    self.stop()
                    return
                }
                action()
            }
        }
    }

    private func shouldRepeat() -> Bool {
        guard let currentPress, let keyCode,
              currentPress.phase != .ended, currentPress.phase != .cancelled else { return false }

        // A queued release from a previous tap can arrive after this press
        // began. The currently held button takes precedence over that callback.
        if isPressed(keyCode) == true {
            sawPhysicalDown = true
            return true
        }

        // Remote and remapped presses can have an idle GC button throughout.
        // Only stop on evidence of a release during this press.
        let releasedAt = Self.lastRelease.withLock { $0[Int(keyCode.rawValue)] ?? 0 }
        if sawPhysicalDown || releasedAt >= beganAt {
            Self.logger.notice("Stopped key repeat after physical release or disconnect without a UIKit key-up")
            return false
        }
        return true
    }

    func stopIfMatches(_ press: UIPress) {
        // The same UIPress can arrive without a key on release.
        if currentPress === press || (keyCode != nil && press.key?.keyCode == keyCode) {
            stop()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        beganAt = 0
        sawPhysicalDown = false
        currentPress = nil
        keyCode = nil
    }
}
