//
//  ReturnWindow.swift
//  rootshell
//
//  ⌘Tab back to the app returns to the window last used. With windows on
//  several displays, macOS picks one on the display of the app being left.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if targetEnvironment(macCatalyst)
import UIKit

@MainActor
enum ReturnWindow {
    private static weak var last: NSObject?
    private static var observers: [NSObjectProtocol] = []

    static func install() {
        guard observers.isEmpty else { return }
        observe("NSApplicationWillResignActiveNotification") { last = $0.value(forKey: "keyWindow") as? NSObject }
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
        guard let window = last, window !== application.value(forKey: "keyWindow") as? NSObject,
              cameFromKeyboard,
              window.value(forKey: "visible") as? Bool == true,
              // Never switch Spaces.
              window.value(forKey: "onActiveSpace") as? Bool == true else { return }
        _ = window.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
    }

    /// ⌘Tab ends with the release of ⌘. A click, in Mission Control or on a
    /// window or the Dock, chose its own window.
    private static var cameFromKeyboard: Bool {
        func age(_ type: CGEventType) -> CFTimeInterval {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
        }
        let modifier = age(.flagsChanged)
        return modifier < age(.leftMouseDown) && modifier < age(.leftMouseUp)
    }
}
#endif
