//
//  KeyRepeatTiming.swift
//  rootshell
//
//  How long a held key waits before it repeats, and how fast it repeats.
//  This file is the arithmetic alone; the values the user chose are read in
//  KeyRepeatTiming+Settings.swift.
//

import Foundation

nonisolated struct KeyRepeatTiming: Equatable, Sendable {
    var isEnabled = true
    var delay: TimeInterval
    var interval: TimeInterval

    /// Repeats per second.
    var rate: Double { 1 / interval }

    /// Hardware keys before anyone changes them.
    static let defaultHardware = KeyRepeatTiming(delay: 0.225, interval: 0.03)

    /// AppKit reports seconds. Treat an effectively infinite wait on either
    /// axis as Off before scheduling even the first tick.
    static func system(delay: TimeInterval, interval: TimeInterval) -> KeyRepeatTiming? {
        guard delay.isFinite, interval.isFinite, delay > 0, interval > 0 else { return nil }
        guard delay < 60, interval < 60 else {
            var off = defaultHardware
            off.isEnabled = false
            return off
        }
        return KeyRepeatTiming(delay: delay, interval: interval)
    }

    static func hardware(enabled: Bool, delayMilliseconds: Int, intervalMilliseconds: Int) -> KeyRepeatTiming {
        KeyRepeatTiming(isEnabled: enabled,
                        delay: Double(min(max(delayMilliseconds, 50), 5000)) / 1000,
                        interval: Double(min(max(intervalMilliseconds, 5), 2000)) / 1000)
    }

    /// Arrow keys stepping through a list start a little later and run slower
    /// than typing, so a held arrow can still stop on a row.
    var listNavigation: KeyRepeatTiming {
        KeyRepeatTiming(isEnabled: isEnabled, delay: delay + 0.05, interval: interval * 1.5)
    }

    /// On-screen keys each keep their own timing; the settings scale all of them together.
    static func onScreen(delay: TimeInterval, interval: TimeInterval,
                         enabled: Bool, delayScale: Double, speed: Double) -> KeyRepeatTiming {
        KeyRepeatTiming(isEnabled: enabled,
                        delay: delay * min(max(delayScale, 0.25), 4),
                        interval: interval / min(max(speed, 0.25), 4))
    }
}
