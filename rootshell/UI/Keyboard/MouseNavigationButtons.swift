//
//  MouseNavigationButtons.swift
//  rootshell
//
//  The back and forward buttons of a mouse act as ⌘[ and ⌘]. UIKit never
//  reports these buttons on a Mac, so an AppKit event monitor swaps each click
//  for the keystroke. Menus, browser panes, custom shortcuts and a Rex or
//  rootplex server's bindings then see it as typed.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if targetEnvironment(macCatalyst)
import UIKit

@MainActor
enum MouseNavigationButtons {
    private static var monitor: AnyObject?

    static func install() {
        guard monitor == nil,
              let eventClass = NSClassFromString("NSEvent"),
              let metaclass = object_getClass(eventClass) else { return }
        let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let implementation = class_getMethodImplementation(metaclass, selector) else { return }
        typealias Handler = @convention(block) (NSObject) -> NSObject?
        typealias AddMonitor = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
        let handler: Handler = { event in
            MainActor.assumeIsolated { keystroke(for: event) ?? event }
        }
        // NSEventTypeOtherMouseDown is 25.
        monitor = unsafeBitCast(implementation, to: AddMonitor.self)(eventClass, selector, 1 << 25, handler)
    }

    /// Nil leaves the click alone: another button, a modifier held, or a
    /// remote screen that takes the shortcuts.
    private static func keystroke(for event: NSObject) -> NSObject? {
        // NSEvent counts left, right and middle as 0 to 2, then back and forward.
        guard let button = event.value(forKey: "buttonNumber") as? Int, button == 3 || button == 4 else { return nil }
        let flags = UIKeyModifierFlags(rawValue: event.value(forKey: "modifierFlags") as? Int ?? 0)
        guard flags.isDisjoint(with: [.command, .control, .alternate, .shift]),
              !MenuShortcutState.shared.forwardsShortcutsToRemoteScreen,
              let press = keyEvent(for: button, isDown: true),
              let release = keyEvent(for: button, isDown: false),
              let app = (NSClassFromString("NSApplication") as? NSObject.Type)?
                .value(forKey: "sharedApplication") as? NSObject else { return nil }
        // Release the key at once, or holding the button repeats the shortcut.
        let selector = NSSelectorFromString("postEvent:atStart:")
        typealias Post = @convention(c) (NSObject, Selector, NSObject, Bool) -> Void
        unsafeBitCast(app.method(for: selector), to: Post.self)(app, selector, release, true)
        return press
    }

    private static func keyEvent(for button: Int, isDown: Bool) -> NSObject? {
        // kVK_ANSI_LeftBracket and kVK_ANSI_RightBracket. UIKit ignores a key
        // event that has no CGEvent behind it.
        guard let key = CGEvent(keyboardEventSource: nil, virtualKey: button == 3 ? 33 : 30, keyDown: isDown),
              let eventClass = NSClassFromString("NSEvent"),
              let metaclass = object_getClass(eventClass) else { return nil }
        // AppKit drops a key release that has Command on it, and UIKit would
        // then repeat the shortcut forever.
        key.flags = isDown ? .maskCommand : []
        // The character wins over the key's position on other layouts.
        var character = Array((button == 3 ? "[" : "]").utf16)
        key.keyboardSetUnicodeString(stringLength: character.count, unicodeString: &character)
        let selector = NSSelectorFromString("eventWithCGEvent:")
        guard let implementation = class_getMethodImplementation(metaclass, selector) else { return nil }
        typealias Convert = @convention(c) (AnyClass, Selector, CGEvent) -> NSObject?
        return unsafeBitCast(implementation, to: Convert.self)(eventClass, selector, key)
    }
}
#endif
