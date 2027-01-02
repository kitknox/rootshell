//
//  ReturnWindow.swift
//  rootshell
//
//  ⌘Tab back to the app returns to the window last used. With windows on
//  several displays, macOS picks one on the display of the app being left.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

#if targetEnvironment(macCatalyst)
import CoreGraphics
import QuartzCore

@MainActor
enum ReturnWindow {
    private static weak var last: NSObject?
    private static var resignedAt: CFTimeInterval = 0
    private static var observers: [NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        observe("NSApplicationWillResignActiveNotification") { application in
            last = application.value(forKey: "keyWindow") as? NSObject
            resignedAt = CACurrentMediaTime()
        }
        observe("NSApplicationDidBecomeActiveNotification", perform: restore)
    }

    private static func observe(_ name: String, perform: @escaping @MainActor (NSObject) -> Void) {
        observers.append(NotificationCenter.default.addObserver(
            forName: Notification.Name(name), object: nil, queue: nil
        ) { notification in
            guard let application = notification.object as? NSObject else { return }
            MainActor.assumeIsolated { perform(application) }
        })
    }

    private static func restore(_ application: NSObject) {
        guard let window = last else { return }
        last = nil

        // Only correct the cross-display choice. Leave an explicit same-screen
        // selection or an activation without a key window alone.
        guard let current = application.value(forKey: "keyWindow") as? NSObject, current !== window,
              let previousScreen = window.value(forKey: "screen") as? NSObject,
              let currentScreen = current.value(forKey: "screen") as? NSObject,
              !previousScreen.isEqual(currentScreen),
              window.value(forKey: "visible") as? Bool == true,
              window.value(forKey: "onActiveSpace") as? Bool == true,
              likelyAppSwitch else { return }
        _ = window.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
    }

    private static var likelyAppSwitch: Bool {
        func age(_ type: CGEventType) -> CFTimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
        }
        return ReturnWindowPolicy.matchesAppSwitch(
            inactiveFor: CACurrentMediaTime() - resignedAt,
            commandIsDown: CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand),
            mouseButtonAge: min(age(.leftMouseDown), age(.leftMouseUp),
                                age(.rightMouseDown), age(.rightMouseUp),
                                age(.otherMouseDown), age(.otherMouseUp)),
            keyDownAge: age(.keyDown),
            modifierAge: age(.flagsChanged)
        )
    }
}
#endif

/// Quartz exposes event ages without identifying the keys. A likely ⌘Tab has
/// a key press while inactive followed by a recent modifier release. A later
/// press (e.g. Return in App Exposé) or a click takes precedence. Ignore key-up
/// because a quick switch can release Tab after ⌘.
nonisolated enum ReturnWindowPolicy {
    static func matchesAppSwitch(
        inactiveFor: TimeInterval,
        commandIsDown: Bool,
        mouseButtonAge: TimeInterval,
        keyDownAge: TimeInterval,
        modifierAge: TimeInterval
    ) -> Bool {
        !commandIsDown
            && (0...0.5).contains(modifierAge)
            && modifierAge < keyDownAge
            && keyDownAge < inactiveFor
            && keyDownAge < mouseButtonAge
    }
}
