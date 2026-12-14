//
//  KeyRepeatTiming+Settings.swift
//  rootshell
//
//  The key repeat timing the user chose in Settings → Key Repeat, read when a
//  key goes down.
//

import Foundation

nonisolated extension KeyRepeatTiming {
    /// Hardware keys typed into the terminal.
    static var hardware: KeyRepeatTiming {
        let store = SettingsStore.shared
        return hardware(enabled: store.value(Settings.Keyboard.keyRepeat),
                        delayMilliseconds: store.value(Settings.Keyboard.keyRepeatDelay),
                        intervalMilliseconds: store.value(Settings.Keyboard.keyRepeatInterval))
    }

    static var listNavigation: KeyRepeatTiming { hardware.listNavigation }

    /// An on-screen key whose own timing is `delay` and `interval`.
    static func onScreen(delay: TimeInterval, interval: TimeInterval) -> KeyRepeatTiming {
        let store = SettingsStore.shared
        return onScreen(delay: delay, interval: interval,
                        enabled: store.value(Settings.Keyboard.touchKeyRepeat),
                        delayScale: store.value(Settings.Keyboard.touchKeyRepeatDelayScale),
                        speed: store.value(Settings.Keyboard.touchKeyRepeatSpeed))
    }

    /// Toolbar keys and the arrow pad.
    static var toolbarKey: KeyRepeatTiming { onScreen(delay: 0.225, interval: 0.1) }
    /// The toolbar's arrow joystick, which first has to tell a hold from a flick.
    static var toolbarJoystick: KeyRepeatTiming { onScreen(delay: 0.5, interval: 0.1) }
    /// The Terminal Keyboard's delete key; `delay` is its hold time for this touch.
    static func touchKeyboardDelete(delay: TimeInterval) -> KeyRepeatTiming { onScreen(delay: delay, interval: 0.045) }
    /// The Terminal Keyboard's navigation and drawer keys.
    static var touchKeyboardKey: KeyRepeatTiming { onScreen(delay: 0.35, interval: 0.055) }
    /// The Terminal Keyboard's arrow joysticks.
    static var touchKeyboardJoystick: KeyRepeatTiming { onScreen(delay: 0.32, interval: 0.055) }
}
