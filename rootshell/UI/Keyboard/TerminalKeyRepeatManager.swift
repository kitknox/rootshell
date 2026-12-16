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
    private var modifiers: UIKeyModifierFlags = []
    private static let chordFlags: UIKeyModifierFlags = [.shift, .alternate, .control, .command]
    private var commandHeld: (() -> Bool)?
    private var sawPhysicalDown = false
    private let isPressed: (UIKeyboardHIDUsage) -> Bool?
    /// Read as each repeat is armed, so a changed setting takes effect at the next press.
    private let timing: () -> KeyRepeatTiming
    private(set) var timer: Timer?

    // UIPress.timestamp can change as the press moves through its phases.
    private var beganAt: TimeInterval = 0
    private var lastCommandTick: TimeInterval = 0

    // A physical tap can finish before UIKit delivers its key-down. Keep
    // just the most recent release observation per key, in UIKit's uptime
    // clock. The callback may itself be delayed relative to a newer press.
    private nonisolated static let lastRelease = OSAllocatedUnfairLock(initialState: [Int: TimeInterval]())

    nonisolated static func notePhysicalRelease(_ code: GCKeyCode) {
        let now = ProcessInfo.processInfo.systemUptime
        lastRelease.withLock { $0[code.rawValue] = now }
    }

    // A one-shot command can change first responder. Remember it across
    // terminals until the physical key is released, even on pre-26 UIKit.
    private static var oneShotReleases: [UIKeyboardHIDUsage: TimeInterval] = [:]

    static func clearOneShots() { oneShotReleases.removeAll() }

    func acceptOneShot(_ usage: UIKeyboardHIDUsage) -> Bool {
        #if targetEnvironment(macCatalyst)
        if MacTerminalRepeat.isRepeat { return false }
        #endif
        let release = Self.lastRelease.withLock { $0[usage.rawValue] ?? 0 }
        // A missing GC button is not evidence of release. On keyboards
        // without GC reporting, rely on UIKit's release instead.
        if isPressed(usage) == false {
            Self.oneShotReleases.removeValue(forKey: usage)
            return true
        }
        guard Self.oneShotReleases[usage] != release else { return false }
        Self.oneShotReleases[usage] = release
        return true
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
        guard currentPress === press, keyCode != nil else {
            Self.logger.notice("Skipped key repeat because the press ended or was superseded during input handling")
            return
        }
        guard timer == nil else { return }
        #if targetEnvironment(macCatalyst)
        // A handled UIPress already has a timer, even at the system rate.
        if let key = MacTerminalRepeat.currentKey() { MacTerminalRepeat.claim(key, for: self) }
        #endif
        arm(action)
    }

    /// Commands have no UIPress. Only take over when we can verify a hold
    /// independently of UIKit delivering pressesEnded. Return false to drop
    /// a second UIKit delivery while the timer owns the key (also in Off).
    func acceptCommand(_ usage: UIKeyboardHIDUsage?, modifiers flags: UIKeyModifierFlags = [],
                       nativeHold: (() -> Bool)? = nil, requiresPhysicalDown: Bool = false,
                       action: @escaping () -> Void) -> Bool {
        if requiresPhysicalDown, nativeHold == nil {
            // Software deletes can arrive while an idle keyboard is paired.
            guard let usage, isPressed(usage) == true else { return true }
        }
        let chord = flags.intersection(Self.chordFlags)
        if keyCode == usage, let commandHeld, commandHeld() {
            // Only a release after a confirmed tick distinguishes a new tap
            // from a late GC callback belonging to the previous press.
            let newTap = usage.map { key in
                let released = Self.lastRelease.withLock { $0[Int(key.rawValue)] ?? 0 }
                return lastCommandTick > 0 && released >= lastCommandTick
            } ?? false
            if !newTap && (modifiers == chord || timer == nil) { return false }
        }
        stop()
        if let nativeHold {
            commandHeld = nativeHold
        } else {
            guard let usage, isPressed(usage) != nil else { return true }
            // GC's down can lag a command. A held button wins over a
            // queued release when the timer polls, as it does for UIPress.
            commandHeld = { [isPressed] in isPressed(usage) == true }
        }
        modifiers = chord
        keyCode = usage
        arm(action)
        return true
    }

    /// Only command and native text deliveries can be resolved again.
    /// A consumed UIPress has no guaranteed redelivery, so keep repeating
    /// its original action. Off keeps suppressing until key-up.
    func modifiersChanged(_ flags: UIKeyModifierFlags, from original: UIKeyModifierFlags? = nil) {
        guard commandHeld != nil, timer != nil else { return }
        if (original ?? modifiers).intersection(Self.chordFlags) != flags.intersection(Self.chordFlags) {
            stop()
        }
    }

    private func arm(_ action: @escaping () -> Void) {
        let timing = self.timing()
        guard timing.isEnabled else { return }
        if let keyCode { sawPhysicalDown = sawPhysicalDown || isPressed(keyCode) == true }
        schedule(after: timing.delay, repeats: false) { [weak self] in
            guard let self else { return }
            // Install the interval first so a release inside action can cancel it.
            self.schedule(after: timing.interval, repeats: true, action: action)
            action()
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
        if let commandHeld {
            guard commandHeld() else { return false }
            lastCommandTick = ProcessInfo.processInfo.systemUptime
            return true
        }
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

    /// Cancellation can arrive after focus moved or without a key. Drop
    /// untracked holds, but preserve unrelated physically confirmed holds.
    func cancelOneShots(for presses: Set<UIPress>) {
        for press in presses {
            if let key = press.key { Self.oneShotReleases.removeValue(forKey: key.keyCode) }
        }
        Self.oneShotReleases = Self.oneShotReleases.filter { isPressed($0.key) == true }
    }

    func stopIfMatches(_ press: UIPress) {
        if let usage = press.key?.keyCode {
            Self.oneShotReleases.removeValue(forKey: usage)
            // UIKit can omit the printable key-up during Command holds.
            // A released source also ends the chord on untracked keyboards.
            switch usage {
            case .keyboardLeftGUI, .keyboardRightGUI, .keyboardLeftAlt, .keyboardRightAlt:
                Self.oneShotReleases = Self.oneShotReleases.filter { isPressed($0.key) == true }
            default: break
            }
        }
        // The same UIPress can arrive without a key on release.
        if currentPress === press || (keyCode != nil && press.key?.keyCode == keyCode) {
            stop()
        }
    }

    func stop() {
        #if targetEnvironment(macCatalyst)
        MacTerminalRepeat.release(self)
        #endif
        modifiers = []
        commandHeld = nil
        timer?.invalidate()
        timer = nil
        beganAt = 0
        lastCommandTick = 0
        sawPhysicalDown = false
        currentPress = nil
        keyCode = nil
    }
}

#if targetEnvironment(macCatalyst)
/// Observe only this application's events. A terminal claims a native key
/// after resolving it to repeatable input. All other events pass through.
@MainActor
enum MacTerminalRepeat {
    private static weak var owner: TerminalKeyRepeatManager?
    private static var code: UInt?
    private static var nativeFlags: UIKeyModifierFlags = []
    private static var monitor: AnyObject?

    private static func install() {
        guard monitor == nil, let eventClass = NSClassFromString("NSEvent"),
              let method = class_getClassMethod(eventClass, selector) else { return }
        let implementation = method_getImplementation(method)
        typealias Handler = @convention(block) (NSObject) -> NSObject?
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
        let handler: Handler = { event in
            MainActor.assumeIsolated {
                guard let owner, let key = event.value(forKey: "keyCode") as? UInt else { return event }
                let type = event.value(forKey: "type") as? Int
                if type == 12 {
                    // NSEvent and UIKeyModifierFlags share the device-independent bits.
                    if let flags = event.value(forKey: "modifierFlags") as? Int {
                        owner.modifiersChanged(UIKeyModifierFlags(rawValue: flags), from: nativeFlags)
                    }
                } else if type == 11 {
                    if code == key { owner.stop() }
                } else if event.value(forKey: "isARepeat") as? Bool == true {
                    if code == key { return nil }
                } else {
                    owner.stop()
                }
                return event
            }
        }
        monitor = unsafeBitCast(implementation, to: Add.self)(
            eventClass, selector, (1 << 10) | (1 << 11) | (1 << 12), handler)
    }

    private static let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")

    static var isRepeat: Bool {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let event = app.value(forKey: "currentEvent") as? NSObject,
              event.value(forKey: "type") as? Int == 10 else { return false }
        return event.value(forKey: "isARepeat") as? Bool == true
    }

    static func currentKey(text: String? = nil) -> UInt? {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let event = app.value(forKey: "currentEvent") as? NSObject,
              event.value(forKey: "type") as? Int == 10,
              let flags = event.value(forKey: "modifierFlags") as? Int,
              let key = event.value(forKey: "keyCode") as? UInt else { return nil }
        if let text {
            if text == "\u{7f}" {
                guard key == 51 else { return nil } // kVK_Delete
            } else if event.value(forKey: "characters") as? String != text {
                return nil
            }
        }
        // After a modifier transition, the next native delivery may itself
        // be a repeat. Only an already claimed chord is filtered above.
        nativeFlags = UIKeyModifierFlags(rawValue: flags)
        install()
        return monitor == nil ? nil : key
    }

    // An event can reach the responder after a quick tap has already
    // finished. For local keys also poll Quartz between queued events.
    static func holdCheck(_ key: UInt) -> () -> Bool {
        let code = CGKeyCode(key)
        let local = CGEventSource.keyState(.combinedSessionState, key: code)
        return { !local || CGEventSource.keyState(.combinedSessionState, key: code) }
    }

    static func claim(_ key: UInt, for manager: TerminalKeyRepeatManager) {
        owner = manager
        code = key
    }

    static func release(_ manager: TerminalKeyRepeatManager) {
        if owner === manager {
            owner = nil
            code = nil
        }
    }
}
#endif
