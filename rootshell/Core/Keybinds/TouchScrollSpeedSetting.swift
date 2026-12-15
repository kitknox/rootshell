//
//  TouchScrollSpeedSetting.swift
//  rootshell
//
//  Gain for touch scrolls sent to the terminal as wheel events: Scroll Mode,
//  two-finger scroll, and the trackpad cursor's scroll strip (#846).
//

import CoreGraphics
import Foundation

enum TouchScrollSpeedSetting {
    static let range: ClosedRange<Double> = 0.25...3
    static let step = 0.25

    /// Finger speeds (points per second) where acceleration starts and tops out.
    private static let accelerationOnset: CGFloat = 300
    private static let accelerationFull: CGFloat = 2400
    private static let accelerationCap: CGFloat = 4

    /// Multiplier for a finger moving this fast. Acceleration ramps on a curve,
    /// so slow, deliberate scrolls stay at the base speed.
    nonisolated static func gain(forFingerSpeed speed: CGFloat) -> CGFloat {
        let store = SettingsStore.shared
        let stored = store.value(Settings.Gestures.touchScrollSpeed)
        let base = CGFloat(min(max(stored, range.lowerBound), range.upperBound))
        guard store.value(Settings.Gestures.touchScrollAcceleration) else { return base }
        let t = min(max((speed - accelerationOnset) / (accelerationFull - accelerationOnset), 0), 1)
        return base * (1 + (accelerationCap - 1) * t * t)
    }

    nonisolated static var stripScrollsNaturally: Bool {
        SettingsStore.shared.value(Settings.Gestures.trackpadCursorScrollStripNatural)
    }
}
