//
//  AppCommands.swift
//  rootshell
//
//  SwiftUI Commands for menu bar integration on macOS Catalyst and iPadOS 26+
//  These provide menu visibility while UIKeyCommands handle actual input priority
//
//  Commands try the responder chain first, then explicitly target UIApplication
//  when menu tracking leaves that chain unavailable (iPadOS 27).
//

import SwiftUI
import UIKit
import Combine

// MARK: - Keyboard Shortcut State

private struct CanChoosePaneToZoomKey: FocusedValueKey {
    typealias Value = Bool
}

private struct CanChoosePaneToSwapKey: FocusedValueKey {
    typealias Value = Bool
}

private struct HoldsFloatingPanesKey: FocusedValueKey {
    typealias Value = Bool
}

private struct MinimizesFloatingPanesKey: FocusedValueKey {
    typealias Value = Bool
}

private struct OpensFloatingPanesKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    @Entry var canToggleSplitZoom: Bool?
    @Entry var canFloatOrDockPane: Bool?

    var canChoosePaneToSwap: Bool? {
        get { self[CanChoosePaneToSwapKey.self] }
        set { self[CanChoosePaneToSwapKey.self] = newValue }
    }
    var canChoosePaneToZoom: Bool? {
        get { self[CanChoosePaneToZoomKey.self] }
        set { self[CanChoosePaneToZoomKey.self] = newValue }
    }
    /// The selected tab's window can hold floating panes (Rex, tmux 3.8, local tabs).
    var holdsFloatingPanes: Bool? {
        get { self[HoldsFloatingPanesKey.self] }
        set { self[HoldsFloatingPanesKey.self] = newValue }
    }
    /// ...and can minimize them.
    var minimizesFloatingPanes: Bool? {
        get { self[MinimizesFloatingPanesKey.self] }
        set { self[MinimizesFloatingPanesKey.self] = newValue }
    }
    /// ...and can open a new one there: a tab of remote screens alone has
    /// no shell to copy.
    var opensFloatingPanes: Bool? {
        get { self[OpensFloatingPanesKey.self] }
        set { self[OpensFloatingPanesKey.self] = newValue }
    }
}

/// Observable object that provides current keyboard shortcuts for menu display
/// This is separate from KeybindManager to avoid the iPadOS 26 issue with
/// @ObservedObject in CommandGroup(replacing:)
@MainActor
final class MenuShortcutState: ObservableObject {
    static let shared = MenuShortcutState()

    @Published var shortcuts: [KeybindAction: KeyboardShortcut] = [:]
    /// Nested count so overlapping capture views don't restore the menu rail
    /// while another is still recording.
    private var recordingCaptureCount = 0

    /// Whether a capture view is recording. The Catalyst menu items built in
    /// CatalystAppDelegate.buildMenu(with:) drop their key equivalents too.
    var isRecordingCapture: Bool { recordingCaptureCount > 0 }

    private struct WeakPane { weak var view: UIView? }
    private var remoteShortcutPanes: [ObjectIdentifier: WeakPane] = [:]

    /// Whether the key window's remote-screen pane takes rootshell's menu
    /// shortcuts. Only the capture toggle keeps its key equivalent.
    private(set) var forwardsShortcutsToRemoteScreen = false

    /// Whether a menu bar exists to carry app shortcuts. Both menu rails dispatch
    /// through UIApplication notifications rather than the responder chain, so a
    /// menu item still fires while an overlay owns first responder — and a second
    /// SwiftUI `.keyboardShortcut` for the same chord blanks the item's glyph.
    /// Overlay shortcut catchers are installed only where this is false; before
    /// iPadOS 26 the ⌘-hold HUD is the surface and there is no menu to break.
    nonisolated static var menuRailOwnsShortcuts: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #elseif os(visionOS)
        return false
        #else
        if #available(iOS 26.0, *) { return true }
        return false
        #endif
    }

    private var cancellables = Set<AnyCancellable>()

    private init() {
        // The menu is built with the App body; KeybindManager must not load before unlock.
        LaunchReadiness.shared.whenReady { [weak self] in
            guard let self else { return }
            rebuildShortcuts()
            NotificationCenter.default.publisher(for: .settingsDidChange)
                .filter { ($0.userInfo?[SettingsChange.userInfoKeys] as? [String])?.contains(Settings.Keyboard.swapCommandOption.name) == true }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    for owner in terminalResponders.values {
                        (owner.view as? Ghostty.TerminalView)?.resetKeyboardInteractionState(sendSyntheticKeyReleases: true)
                    }
                    refreshTerminalModifiers()
                }
                .store(in: &cancellables)
            KeySequenceTracker.shared.editCompletionsDidChange
                .sink { [weak self] in self?.refreshTerminalModifiers() }
                .store(in: &cancellables)
            KeybindManager.shared.keybindsDidChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    self?.rebuildShortcuts()
                    if self?.swapsCommandOption == true { UIMenuSystem.main.setNeedsRebuild() }
                }
                .store(in: &cancellables)
        }
        // Block observers: the async notifications sequence over-released
        // UIWindow key notifications here and crashed.
        for name in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    #if targetEnvironment(macCatalyst)
                    self?.refreshRemoteScreenForwarding()
                    #endif
                    self?.refreshFocusedSceneShortcuts()
                }
            }
        }
    }

    enum PaneShortcutPolicy {
        case standard
        /// A focused web page: terminal-only chords (scrolling, clear, copy
        /// and paste) go to the page instead of the menu.
        case releaseTerminalOnly
    }

    // Menu equivalents match both Command keys. Let the focused terminal
    // resolve the physical side before dispatching the logical shortcut.
    private var terminalResponders: [ObjectIdentifier: WeakPane] = [:]
    private(set) var releasesCommandShortcuts = false
    private(set) var swapsCommandOption = false
    private var commandHasHoldRule = false
    private(set) var editSequenceCompletions = Set<KeyTrigger>()

    // Only the commands UIKit actually supplied and we replaced can
    // own the swapped shortcut. Some menu configurations omit Edit.
    var swappedEditKeys: Set<KeyCode> = []
    #if targetEnvironment(macCatalyst)
    // The terminal offers these stock actions on the unchanged side only.
    var releasedStockCommands: [UIKeyCommand] = []
    #endif

    func setTerminalResponder(_ view: UIView, active: Bool) {
        terminalResponders[ObjectIdentifier(view)] = active ? WeakPane(view: view) : nil
        refreshTerminalModifiers()
    }

    func refreshTerminalModifiers() {
        terminalResponders = terminalResponders.filter { $0.value.view != nil }
        let focused = !terminalResponders.isEmpty && hasFocusedOwner(terminalResponders)
        let swap = focused && ModTapManager.shared.swapsCommandOption
        let hasHoldRule = focused && ModTapManager.shared.remapsCommand
        let completions = terminalResponders.values.compactMap { owner -> Set<KeyTrigger>? in
            guard let view = owner.view else { return nil }
            let edits = KeySequenceTracker.shared.editCompletions(for: view)
            guard !edits.isEmpty, hasFocusedOwner([ObjectIdentifier(view): owner]) else { return nil }
            return edits
        }.first ?? []
        if completions != editSequenceCompletions {
            editSequenceCompletions = completions
            UIMenuSystem.main.setNeedsRebuild()
        }
        guard hasHoldRule != commandHasHoldRule || swap != swapsCommandOption else { return }
        commandHasHoldRule = hasHoldRule
        releasesCommandShortcuts = swap || hasHoldRule
        swapsCommandOption = swap
        swappedEditKeys.removeAll()
        rebuildShortcuts()
        UIMenuSystem.main.setNeedsRebuild()
    }

    private var terminalReleasingPanes: [ObjectIdentifier: WeakPane] = [:]
    private(set) var releasesTerminalChords = false
    #if os(iOS) && !targetEnvironment(macCatalyst)
    private(set) var releasesSystemCloseShortcut = false
    #endif

    static let terminalOnlyActions: Set<KeybindAction> = [
        .scroll_page_up, .scroll_page_down, .scroll_to_top, .scroll_to_bottom, .clear_screen, .reset_terminal,
        .select_all, .copy_to_clipboard, .paste_from_clipboard, .toggle_compose, .toggle_mouse_capture,
        .cycle_input_source,
    ]

    func setPaneShortcutPolicy(_ policy: PaneShortcutPolicy, for pane: UIView) {
        terminalReleasingPanes[ObjectIdentifier(pane)] = policy == .releaseTerminalOnly ? WeakPane(view: pane) : nil
        refreshTerminalChordRelease()
    }

    private func refreshTerminalChordRelease() {
        terminalReleasingPanes = terminalReleasingPanes.filter { $0.value.view != nil }
        let releases = hasFocusedOwner(terminalReleasingPanes)
        guard releases != releasesTerminalChords else { return }
        releasesTerminalChords = releases
        rebuildShortcuts()
    }

    /// Focused in-app file editors, one per window at most. Weak, so a torn-down editor never pins one.
    private var saveChordOwners: [ObjectIdentifier: WeakPane] = [:]

    /// Whether the key window's focused editor takes ⌘S from the menu: the keystroke
    /// saves the file, and a click on the menu item still does what the item says.
    private(set) var releasesSaveChord = false

    func setSaveChordOwner(_ view: UIView, active: Bool) {
        saveChordOwners[ObjectIdentifier(view)] = active ? WeakPane(view: view) : nil
        refreshSaveChordRelease()
    }

    /// Whether a menu item on this chord gives it up to the focused editor's Save.
    func reservesForEditorSave(input: String, modifiers: UIKeyModifierFlags) -> Bool {
        releasesSaveChord && Self.isSaveChord(input: input, modifiers: modifiers)
    }

    /// ⌘S: the in-app file editor's Save.
    nonisolated static let saveChordInput = "s"
    nonisolated static let saveChordModifiers: UIKeyModifierFlags = .command

    nonisolated static func isSaveChord(input: String, modifiers: UIKeyModifierFlags) -> Bool {
        input == saveChordInput && modifiers == saveChordModifiers
    }

    func refreshFocusedSceneShortcuts() {
        refreshTerminalModifiers()
        refreshSaveChordRelease()
        refreshTerminalChordRelease()
    }

    /// iPadOS keeps a key window per scene. Follow the same scene as command routing.
    private func hasFocusedOwner(_ owners: [ObjectIdentifier: WeakPane]) -> Bool {
        let activeScene = WindowFocusRegistry.shared.activeSceneSessionId()
        return owners.values.contains { owner in
            guard let window = owner.view?.window else { return false }
            guard let activeScene else { return window.isKeyWindow }
            return window.windowScene?.session.persistentIdentifier == activeScene
        }
    }

    private func refreshSaveChordRelease() {
        saveChordOwners = saveChordOwners.filter { $0.value.view != nil }
        let releases = hasFocusedOwner(saveChordOwners)
        guard releases != releasesSaveChord else { return }
        releasesSaveChord = releases
        rebuildShortcuts()
        #if targetEnvironment(macCatalyst)
        // The pre-26 menus carry a fixed ⌘S on Open Connections.
        UIMenuSystem.main.setNeedsRebuild()
        #endif
    }

    /// Mac menu key equivalents win over the remote-screen responder, so a
    /// pane forwarding shortcuts to the remote reports it here.
    func setRemoteScreenPane(_ pane: UIView, forwardsShortcuts forwards: Bool) {
        remoteShortcutPanes[ObjectIdentifier(pane)] = forwards ? WeakPane(view: pane) : nil
        refreshRemoteScreenForwarding()
    }

    private func refreshRemoteScreenForwarding() {
        remoteShortcutPanes = remoteShortcutPanes.filter { $0.value.view != nil }
        let forwards = remoteShortcutPanes.values.contains { $0.view?.window?.isKeyWindow == true }
        guard forwards != forwardsShortcutsToRemoteScreen else { return }
        forwardsShortcutsToRemoteScreen = forwards
        #if targetEnvironment(macCatalyst)
        setWindowTabShortcuts(released: forwards)
        if forwards { installMinimizeKeyMonitor() }
        #endif
        rebuildShortcuts()
    }

    #if targetEnvironment(macCatalyst)
    private var restoresWindowTabbing = false
    private var minimizeKeyMonitor: AnyObject?

    /// Command-M minimizes the window even with the menu shortcut removed,
    /// but a window that cannot minimize lets the key through. AppKit's key
    /// monitor runs before the shortcut is handled, so minimizing is off
    /// only for that one key press.
    private func installMinimizeKeyMonitor() {
        guard minimizeKeyMonitor == nil,
              let eventClass = NSClassFromString("NSEvent"),
              let metaclass = object_getClass(eventClass) else { return }
        let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
        guard let implementation = class_getMethodImplementation(metaclass, selector) else { return }
        typealias Handler = @convention(block) (NSObject) -> NSObject?
        typealias AddMonitor = @convention(c) (AnyClass, Selector, UInt64, Handler) -> AnyObject?
        let handler: Handler = { event in
            MainActor.assumeIsolated {
                MenuShortcutState.shared.keyDownWillDispatch(
                    characters: event.value(forKey: "charactersIgnoringModifiers") as? String,
                    modifierFlags: event.value(forKey: "modifierFlags") as? UInt ?? 0)
            }
            return event
        }
        // Key-down events.
        minimizeKeyMonitor = unsafeBitCast(implementation, to: AddMonitor.self)(
            eventClass, selector, 1 << 10, handler)
    }

    private func keyDownWillDispatch(characters: String?, modifierFlags: UInt) {
        // Shift, Control, Option, Command; only Command set.
        let miniaturizable: UInt = 1 << 2
        guard forwardsShortcutsToRemoteScreen, characters == "m",
              modifierFlags & 0x1E0000 == 1 << 20,
              let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.value(forKey: "sharedApplication") as? NSObject,
              let window = app.value(forKey: "keyWindow") as? NSObject,
              let mask = window.value(forKey: "styleMask") as? UInt,
              mask & miniaturizable != 0 else { return }
        window.setValue(mask & ~miniaturizable, forKey: "styleMask")
        DispatchQueue.main.async {
            guard let mask = window.value(forKey: "styleMask") as? UInt else { return }
            window.setValue(mask | miniaturizable, forKey: "styleMask")
        }
    }

    /// AppKit adds its tab items (Show Next Tab on Control-Tab, Show All
    /// Tabs on Shift-Command-Backslash) outside the menu builder.
    private func setWindowTabShortcuts(released: Bool) {
        guard let windowClass = NSClassFromString("NSWindow") as? NSObject.Type else { return }
        let key = "allowsAutomaticWindowTabbing"
        if released {
            guard windowClass.value(forKey: key) as? Bool == true else { return }
            restoresWindowTabbing = true
            windowClass.setValue(false, forKey: key)
        } else if restoresWindowTabbing {
            restoresWindowTabbing = false
            windowClass.setValue(true, forKey: key)
        }
    }
    #endif

    /// Drop menu key equivalents while a shortcut is being recorded so the
    /// capture view's `keyCommands` see the physical chord. Otherwise the menu
    /// rail steals registered shortcuts (⌘T, ⌘N, …) and they never reach the
    /// editor. ⌘. stays on its dedicated Send Escape item — that reserved
    /// chord never arrives as a key event on Catalyst.
    func beginRecordingCapture() {
        recordingCaptureCount += 1
        if recordingCaptureCount == 1 {
            rebuildShortcuts()
        }
    }

    func endRecordingCapture() {
        guard recordingCaptureCount > 0 else { return }
        recordingCaptureCount -= 1
        if recordingCaptureCount == 0 {
            rebuildShortcuts()
        }
    }

    private func rebuildShortcuts() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) {
            // File > Close is a UIKit command. Release its fixed ⌘W while
            // a browser is focused if another binding needs that chord.
            let trigger = KeyTrigger(key: .w, modifiers: .command)
            let release = isRecordingCapture || releasesCommandShortcuts || (releasesTerminalChords &&
                (KeybindManager.shared.action(for: trigger) != .close_tab ||
                 KeybindManager.shared.isSequencePrefix(trigger)))
            if release != releasesSystemCloseShortcut {
                releasesSystemCloseShortcut = release
                UIMenuSystem.main.setNeedsRebuild()
            }
        }
        #endif
        guard recordingCaptureCount == 0 else {
            shortcuts = [:]
            return
        }

        var newShortcuts: [KeybindAction: KeyboardShortcut] = [:]

        for binding in KeybindManager.shared.activeBindings {
            // Multi-key sequences (e.g. ctrl+a > t) cannot be represented as
            // menu shortcuts; publishing just the leader chord would fire the
            // action on a bare ctrl+a, hijacking the sequence's first key.
            // KeybindCommandGenerator applies the same exclusion; sequences
            // are handled exclusively by KeySequenceTracker.
            guard !binding.sequence.isSequence,
                  let firstTrigger = binding.sequence.first,
                  let keyEquivalent = firstTrigger.swiftUIKeyEquivalent else {
                continue
            }
            if commandHasHoldRule, firstTrigger.modifiers.contains(.command) { continue }
            // The responder owns these repeatable chords. A menu equivalent
            // would take them before the repeatable UIKeyCommand on Mac.
            if swapsCommandOption, firstTrigger.modifiers.contains(.command),
               binding.action == .previous_tab || binding.action == .next_tab { continue }
            if forwardsShortcutsToRemoteScreen, binding.action != .toggle_mouse_capture {
                continue
            }
            if reservesForEditorSave(input: firstTrigger.uiKeyInput, modifiers: firstTrigger.uiModifierFlags) {
                continue
            }
            if releasesTerminalChords, Self.terminalOnlyActions.contains(binding.action) {
                continue
            }

            #if targetEnvironment(macCatalyst)
            // The fixed "Send Escape" menu item is the sole owner of ⌘. on
            // Catalyst (the reserved chord only arrives via the menu rail);
            // its handler dispatches a cmd+period binding itself. Publishing
            // the shortcut here too would create a duplicate key equivalent.
            if firstTrigger == .commandPeriod { continue }
            #endif

            let physical = swapsCommandOption ? CommandOptionSwap.trigger(firstTrigger) : firstTrigger
            if swapsCommandOption && physical == .commandPeriod { continue }
            let modifiers = physical.swiftUIEventModifiers
            newShortcuts[binding.action] = KeyboardShortcut(keyEquivalent, modifiers: modifiers)
        }

        shortcuts = newShortcuts
    }
}

// MARK: - Main Commands Structure

struct AppCommands: Commands {
    @ObservedObject var shortcutState = MenuShortcutState.shared

    private var shouldBuildCommands: Bool {
        #if targetEnvironment(macCatalyst)
        // Catalyst 27 asks for commands before settings are ready. Once ready,
        // MenuShortcutState publishes even an empty table and triggers a rebuild.
        if #available(macCatalyst 27.0, *) {
            return LaunchReadiness.shared.isReady
        }
        #endif
        return true
    }

    var body: some Commands {
        #if os(visionOS)
        // visionOS has no menu rail, and SwiftUI's command availability
        // branching is unavailable there. Shortcuts use the responder chain.
        EmptyCommands()
        #else
        // All of these are 26+ only. Before that CatalystAppDelegate.buildMenu(with:)
        // builds every menu via UIMenuBuilder, and running both sources put duplicate
        // commands in File/Edit/View — UIKit then refuses to display a menu that
        // repeats an action, so the legacy insertions were silently dropped.
        if #available(macCatalyst 26.0, iOS 26.0, *), shouldBuildCommands {
            FileCommands(shortcutState: shortcutState)
            EditCommands(shortcutState: shortcutState)
            AppViewCommands(shortcutState: shortcutState)
            TerminalCommands(shortcutState: shortcutState)
            ShellCommands(shortcutState: shortcutState)
            WindowCommands(shortcutState: shortcutState)
        }
        #endif
    }
}

// MARK: - File Commands

struct FileCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState

    var body: some Commands {
        // Rootshell is not document-based, and macOS's default Save As/Duplicate
        // item owns Cmd+Shift+S. Removing it lets tmux Sessions display and own
        // the user-configurable default shortcut in the Tabs menu.
        CommandGroup(replacing: .saveItem) {
            EmptyView()
        }

        // Replace system "New" items with our custom file commands
        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuCreateLocalShell(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .new_local_shell, shortcuts: shortcutState.shortcuts))

            Button("Open Connections") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuNewTab(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .new_tab, shortcuts: shortcutState.shortcuts))

            Button("New Window") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuNewWindow(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .new_window, shortcuts: shortcutState.shortcuts))

            Button("New Browser Tab") {
                UIApplication.shared.sendMenuAction(#selector(UIApplication.menuNewBrowserTab(_:)), from: nil)
            }
            .modifier(DynamicShortcut(action: .new_browser, shortcuts: shortcutState.shortcuts))

            Button("New Private Browser Tab") {
                UIApplication.shared.sendMenuAction(#selector(UIApplication.menuNewPrivateBrowserTab(_:)), from: nil)
            }
            .modifier(DynamicShortcut(action: .new_private_browser, shortcuts: shortcutState.shortcuts))

            Button("New Floating Browser") {
                UIApplication.shared.sendMenuAction(#selector(UIApplication.menuNewFloatingBrowser(_:)), from: nil)
            }
            .modifier(DynamicShortcut(action: .new_floating_browser, shortcuts: shortcutState.shortcuts))

            Button("Duplicate Focused Tab") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuDuplicateTabWithSSH(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .duplicate_ssh_tab, shortcuts: shortcutState.shortcuts))

            Button("Open in Folder…") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuOpenInFolder(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .open_in_folder, shortcuts: shortcutState.shortcuts))

            Button("File Manager") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleFileManager(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_file_manager, shortcuts: shortcutState.shortcuts))

            #if !CHINA_BUILD && (!targetEnvironment(macCatalyst) || STANDALONE)
            Button("HTTP Capture") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleHTTPCapture(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_http_capture, shortcuts: shortcutState.shortcuts))
            #endif

            Button("Agent Inbox") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleAgentInbox(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_agent_inbox, shortcuts: shortcutState.shortcuts))

            Button("Git Diff") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleGitDiff(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_git_diff, shortcuts: shortcutState.shortcuts))

            Button("Image Gallery") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleImageGallery(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_image_gallery, shortcuts: shortcutState.shortcuts))
        }
    }
}

// MARK: - Dynamic Shortcut Modifier

/// View modifier that applies a keyboard shortcut from the current binding state
struct DynamicShortcut: ViewModifier {
    let action: KeybindAction
    let shortcuts: [KeybindAction: KeyboardShortcut]

    func body(content: Content) -> some View {
        if let shortcut = shortcuts[action] {
            content.keyboardShortcut(shortcut)
        } else {
            content
        }
    }
}

// Note: On Mac Catalyst, Close Tab is the Close menu item that
// CatalystAppDelegate.buildMenu(with:) installs. Its key equivalent follows
// the close_tab keybind, because AppKit dispatches menu key equivalents
// before any responder UIKeyCommand.

// MARK: - Edit Commands

struct EditCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState

    var body: some Commands {
        // System provides Copy/Paste/Select All via .pasteboard - don't duplicate them
        // Add Clear Screen and Find after system pasteboard items
        CommandGroup(after: .pasteboard) {
            Button("Clear Screen") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuClearScreen(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .clear_screen, shortcuts: shortcutState.shortcuts))

            Divider()

            Button("Find") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.findInTerminal(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .start_search, shortcuts: shortcutState.shortcuts))
        }
    }
}

// MARK: - View Commands (injected into system View menu)

struct AppViewCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState

    var body: some Commands {
        // Inject view/appearance items into the system View menu after toolbar items
        CommandGroup(after: .toolbar) {
            // Font size section
            Button("Increase Font Size") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.increaseFontSize(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .increase_font_size, shortcuts: shortcutState.shortcuts))

            Button("Decrease Font Size") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.decreaseFontSize(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .decrease_font_size, shortcuts: shortcutState.shortcuts))

            Button("Reset Font Size") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.resetFontSizeToDefault(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .reset_font_size, shortcuts: shortcutState.shortcuts))

            Divider()

            // View toggles
            Button("Toggle Top Tab Bar") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleTabBar(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_tab_bar, shortcuts: shortcutState.shortcuts))

            Button("Toggle Group Mode") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleGroupMode(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_group_mode, shortcuts: shortcutState.shortcuts))

            Button("Toggle Background Effect") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleBackgroundEffect(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_background_effect, shortcuts: shortcutState.shortcuts))

            Button("Toggle Theme Picker") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleThemePicker(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_theme_picker, shortcuts: shortcutState.shortcuts))

            Button("Clipboard Manager") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleClipboardManager(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_clipboard_manager, shortcuts: shortcutState.shortcuts))

            Button("Brightness Boost") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuBrightnessBoost(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .brightness_boost, shortcuts: shortcutState.shortcuts))

            // Checked menu item: the toggle binds straight to the global
            // manager (redaction is app-wide, not per-window) so the
            // checkmark tracks state from any entry point.
            Toggle("Auto-Redact", isOn: Binding(
                get: { RedactionManager.shared.isEnabled },
                set: { _ in RedactionManager.shared.toggle() }
            ))
            .modifier(DynamicShortcut(action: .toggle_auto_redact, shortcuts: shortcutState.shortcuts))

            Divider()

            Button("Switch Keyboard Language") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuCycleInputSource(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .cycle_input_source, shortcuts: shortcutState.shortcuts))

            #if targetEnvironment(macCatalyst)
            Button("Toggle Transparency") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleTransparency(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_transparency, shortcuts: shortcutState.shortcuts))

            Button("Toggle Title Bar") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleTitleBar(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_titlebar, shortcuts: shortcutState.shortcuts))
            #endif

            #if !targetEnvironment(macCatalyst)
            // iPad only — macOS system provides "Enter Full Screen" in View menu
            Button("Toggle Full Screen") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleFullScreen(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_full_screen, shortcuts: shortcutState.shortcuts))
            #endif
        }
    }
}

// MARK: - Terminal Commands

struct TerminalCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState
    @FocusedValue(\.canToggleSplitZoom) private var canToggleSplitZoom
    @FocusedValue(\.canFloatOrDockPane) private var canFloatOrDockPane
    @FocusedValue(\.canChoosePaneToZoom) private var canChoosePaneToZoom
    @FocusedValue(\.canChoosePaneToSwap) private var canChoosePaneToSwap
    @FocusedValue(\.holdsFloatingPanes) private var holdsFloatingPanes
    @FocusedValue(\.minimizesFloatingPanes) private var minimizesFloatingPanes
    @FocusedValue(\.opensFloatingPanes) private var opensFloatingPanes

    var body: some Commands {
        CommandMenu("Terminal") {
            // Split creation
            Button("Split Right") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSplitRight(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .split_right, shortcuts: shortcutState.shortcuts))

            Button("Split Down") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSplitDown(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .split_down, shortcuts: shortcutState.shortcuts))

            Divider()

            // Focus Split submenu
            Menu("Focus Split") {
                Button("Left") {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuNavigateSplitLeft(_:)),
                        from: nil
                    )
                }
                .modifier(DynamicShortcut(action: .navigate_split_left, shortcuts: shortcutState.shortcuts))

                Button("Right") {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuNavigateSplitRight(_:)),
                        from: nil
                    )
                }
                .modifier(DynamicShortcut(action: .navigate_split_right, shortcuts: shortcutState.shortcuts))

                Button("Up") {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuNavigateSplitUp(_:)),
                        from: nil
                    )
                }
                .modifier(DynamicShortcut(action: .navigate_split_up, shortcuts: shortcutState.shortcuts))

                Button("Down") {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuNavigateSplitDown(_:)),
                        from: nil
                    )
                }
                .modifier(DynamicShortcut(action: .navigate_split_down, shortcuts: shortcutState.shortcuts))
            }

            Divider()

            // Split management
            Button("Toggle Split Zoom") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleSplitZoom(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_split_zoom, shortcuts: shortcutState.shortcuts))
            .disabled(canToggleSplitZoom == false)

            Button("Equalize Splits") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuEqualizeSplits(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .equalize_splits, shortcuts: shortcutState.shortcuts))

            Button("Choose Pane to Zoom") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuChoosePaneToZoom(_:)), from: nil
                )
            }
            .modifier(DynamicShortcut(action: .choose_pane_to_zoom, shortcuts: shortcutState.shortcuts))
            .disabled(canChoosePaneToZoom != true)

            Button("Choose Pane to Swap") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuChoosePaneToSwap(_:)), from: nil
                )
            }
            .modifier(DynamicShortcut(action: .choose_pane_to_swap, shortcuts: shortcutState.shortcuts))
            .disabled(canChoosePaneToSwap != true)

            Menu("Floating Panes") {
                Button("New Floating Pane") {
                    UIApplication.shared.sendMenuAction(#selector(Ghostty.TerminalView.menuNewFloatingPane(_:)))
                }
                .modifier(DynamicShortcut(action: .new_floating_pane, shortcuts: shortcutState.shortcuts))
                .disabled(opensFloatingPanes != true)
                Button("Float or Dock Pane") {
                    UIApplication.shared.sendMenuAction(#selector(Ghostty.TerminalView.menuFloatPane(_:)))
                }
                .modifier(DynamicShortcut(action: .toggle_floating_pane, shortcuts: shortcutState.shortcuts))
                .disabled(canFloatOrDockPane != true)
                Button("Minimize or Show Floating Pane") {
                    UIApplication.shared.sendMenuAction(#selector(Ghostty.TerminalView.menuToggleFloatingPaneMinimized(_:)))
                }
                .modifier(DynamicShortcut(action: .toggle_floating_pane_minimized, shortcuts: shortcutState.shortcuts))
                .disabled(minimizesFloatingPanes != true)
                Button("Minimize or Show All Floating Panes") {
                    UIApplication.shared.sendMenuAction(#selector(Ghostty.TerminalView.menuToggleAllFloatingPanesMinimized(_:)))
                }
                .modifier(DynamicShortcut(action: .toggle_all_floating_panes_minimized, shortcuts: shortcutState.shortcuts))
                .disabled(minimizesFloatingPanes != true)
                Button("Show Minimized Floating Panes") {
                    UIApplication.shared.sendMenuAction(#selector(Ghostty.TerminalView.menuShowFloatingPanes(_:)))
                }
                .disabled(minimizesFloatingPanes != true)
            }
            .disabled(holdsFloatingPanes != true)

            Divider()

            // Scroll commands
            Button("Scroll Page Up") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuScrollPageUp(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .scroll_page_up, shortcuts: shortcutState.shortcuts))

            Button("Scroll Page Down") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuScrollPageDown(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .scroll_page_down, shortcuts: shortcutState.shortcuts))

            Button("Scroll to Top") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuScrollToTop(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .scroll_to_top, shortcuts: shortcutState.shortcuts))

            Button("Scroll to Bottom") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuScrollToBottom(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .scroll_to_bottom, shortcuts: shortcutState.shortcuts))

            Divider()

            Button("Toggle Compose") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleCompose(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_compose, shortcuts: shortcutState.shortcuts))

            Button("Toggle Mouse Capture") {
                if !UIApplication.shared.sendAction(
                    NSSelectorFromString("toggleVNCKeyboardCapture:"),
                    to: nil, from: nil, for: nil
                ) {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuToggleMouseCapture(_:)),
                        from: nil
                    )
                }
            }
            .modifier(DynamicShortcut(action: .toggle_mouse_capture, shortcuts: shortcutState.shortcuts))

            #if targetEnvironment(macCatalyst)
            Divider()

            // Cmd+Period never reaches responder UIKeyCommands or press events
            // on Catalyst — a menu key equivalent (like Xcode's ⌘. Stop item)
            // is the one rail that receives AND consumes the reserved chord.
            // Fixed shortcut: MenuShortcutState excludes cmd+period so this
            // item stays its sole owner; the handler dispatches a cmd+period
            // keybind first and falls back to sending Escape.
            Button("Send Escape") {
                UIApplication.shared.sendAction(
                    #selector(Ghostty.TerminalView.menuSystemCancel(_:)),
                    to: nil, from: nil, for: nil
                )
            }
            .keyboardShortcut(".", modifiers: .command)
            #endif
        }
    }
}

// MARK: - Shell Commands

struct ShellCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState

    var body: some Commands {
        CommandMenu("Shell") {
            Button("Browse Hosts") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuBrowseHosts(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .browse_hosts, shortcuts: shortcutState.shortcuts))

            Button("Browse Profiles") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuBrowseProfiles(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .browse_profiles, shortcuts: shortcutState.shortcuts))

            Button("IP Lookup") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleIPLookup(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_ip_lookup, shortcuts: shortcutState.shortcuts))

            #if !CHINA_BUILD
            Divider()

            Button("AI Agent") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleAIAgent(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_ai_agent, shortcuts: shortcutState.shortcuts))

            Button("Voice Agent") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuToggleVoiceAgent(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_voice_agent, shortcuts: shortcutState.shortcuts))

            if DictationSupport.isCompiled {
                Button("Dictation") {
                    UIApplication.shared.sendMenuAction(
                        #selector(Ghostty.TerminalView.menuToggleDictation(_:)),
                        from: nil
                    )
                }
                .modifier(DynamicShortcut(action: .toggle_dictation, shortcuts: shortcutState.shortcuts))
            }
            #endif
        }

        // Handle system Settings menu item (Cmd+,)
        // The system provides "Settings..." automatically, we just need to handle the action
        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                UIApplication.shared.menuOpenSettings(
                    VNCReservedKeyboardShortcut.openSettings.notificationSender
                )
            }
            .modifier(DynamicShortcut(action: .open_settings, shortcuts: shortcutState.shortcuts))

            Button("Quick Settings…") {
                UIApplication.shared.sendMenuAction(
                    #selector(UIApplication.menuToggleQuickSettings(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .toggle_quick_settings, shortcuts: shortcutState.shortcuts))
        }
    }
}

// MARK: - Window Commands

struct WindowCommands: Commands {
    @ObservedObject var shortcutState: MenuShortcutState

    var body: some Commands {
        // Use "Tabs" menu to avoid conflict with system Window menu
        CommandMenu("Tabs") {
            Button("Toggle Vertical Tab Bar") {
                UIApplication.shared.menuToggleTabSwitcher(
                    VNCReservedKeyboardShortcut.toggleTabSwitcher.notificationSender
                )
            }
            .modifier(DynamicShortcut(action: .toggle_tab_switcher, shortcuts: shortcutState.shortcuts))

            Button("Tab Exposé") {
                // Posts the window-scoped notification directly so it works
                // with no terminal in the responder chain (VNC pane focused).
                UIApplication.shared.menuToggleTabExpose(nil)
            }
            .modifier(DynamicShortcut(action: .toggle_tab_expose, shortcuts: shortcutState.shortcuts))

            Button("Previous Tab") {
                UIApplication.shared.menuPreviousTab(
                    VNCReservedKeyboardShortcut.previousTab.notificationSender
                )
            }
            .modifier(DynamicShortcut(action: .previous_tab, shortcuts: shortcutState.shortcuts))

            Button("Next Tab") {
                UIApplication.shared.menuNextTab(
                    VNCReservedKeyboardShortcut.nextTab.notificationSender
                )
            }
            .modifier(DynamicShortcut(action: .next_tab, shortcuts: shortcutState.shortcuts))

            // ⌘⌥[ / ⌘⌥]: Option composes a different character, so before 26 a
            // prioritized UIKeyCommand owns these (KeybindAction.needsSystemPriority).
            // From 26 the menu owns them, which is what shows the glyph.
            Button("Previous Group") {
                UIApplication.shared.menuPreviousGroup(nil)
            }
            .modifier(DynamicShortcut(action: .previous_group, shortcuts: shortcutState.shortcuts))

            Button("Next Group") {
                UIApplication.shared.menuNextGroup(nil)
            }
            .modifier(DynamicShortcut(action: .next_group, shortcuts: shortcutState.shortcuts))

            Button("tmux Sessions") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuShowTmuxSessions(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .show_tmux_sessions, shortcuts: shortcutState.shortcuts))

            Button("Discover Sessions") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuDiscoverSessions(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .discover_sessions, shortcuts: shortcutState.shortcuts))

            Button("Detach Session") {
                UIApplication.shared.sendAction(
                    #selector(Ghostty.TerminalView.menuDetachSession(_:)),
                    to: nil, from: nil, for: nil
                )
            }
            .modifier(DynamicShortcut(action: .detach_session, shortcuts: shortcutState.shortcuts))

            Button("Detach Other Clients") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuDetachOtherClients(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .detach_other_clients, shortcuts: shortcutState.shortcuts))

            Divider()

            // Tab selection (1-9) - individual buttons for sendAction compatibility
            Button("Tab 1") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab1(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_1, shortcuts: shortcutState.shortcuts))

            Button("Tab 2") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab2(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_2, shortcuts: shortcutState.shortcuts))

            Button("Tab 3") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab3(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_3, shortcuts: shortcutState.shortcuts))

            Button("Tab 4") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab4(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_4, shortcuts: shortcutState.shortcuts))

            Button("Tab 5") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab5(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_5, shortcuts: shortcutState.shortcuts))

            Button("Tab 6") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab6(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_6, shortcuts: shortcutState.shortcuts))

            Button("Tab 7") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab7(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_7, shortcuts: shortcutState.shortcuts))

            Button("Tab 8") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab8(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_8, shortcuts: shortcutState.shortcuts))

            Button("Tab 9") {
                UIApplication.shared.sendMenuAction(
                    #selector(Ghostty.TerminalView.menuSelectTab9(_:)),
                    from: nil
                )
            }
            .modifier(DynamicShortcut(action: .select_tab_9, shortcuts: shortcutState.shortcuts))
        }
    }
}
