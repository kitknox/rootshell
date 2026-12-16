//
//  TerminalInputController.swift
//  rootshell
//
//  Owns per-terminal keyboard/input state on behalf of TerminalView.
//

import UIKit
import GhosttyKit

@MainActor
final class TerminalInputController {
    /// Key repeat manager for physical and command-routed keys.
    let keyRepeatManager = TerminalKeyRepeatManager(timing: { .hardware })

    /// Mod-tap interceptor for dual-function keys (for example Caps Lock = Esc/Ctrl).
    let modTapInterceptor = Ghostty.ModTapInterceptor()

    /// Active virtual modifier supplied by a held mod-tap key.
    var virtualModTapModifier: ModTapModifier?

    /// Tracks user's intended Caps Lock state when Caps Lock is configured as a mod-tap key with tap=none.
    var userWantsCapsLock = false

    /// Cached key commands, rebuilt when keybinds or mod-tap source keys change.
    var cachedKeyCommands: [UIKeyCommand]?
    private var cachedCommandRemap = false
    private var cachedSwap = false
    private var cachedEditKeys: Set<KeyCode> = []
    private var cachedEditCompletions: Set<KeyTrigger> = []
    private var cachedRemappedCommands: [UIKeyCommand]?
    private var cachedRepeatEnabled = true

    #if targetEnvironment(macCatalyst)
    /// Signature of mod-tap source keys used for the cached keyCommands array.
    var cachedModTapKeyCommandSignature: String?
    #endif

    /// Prevents duplicate Option-key text handling when UIKit also calls insertText.
    var didHandleOptionKey = false

    /// Prevents duplicate session-picker digit handling when UIKit also calls insertText.
    var didHandleSessionPickerKey = false

    /// Physical Option-key side tracking for Option-as-Alt and AltGr normalization.
    var heldOptionSide: Ghostty.HeldOptionSide = .none

    /// UIKit's logical modifier identities, including system remaps. Used to
    /// preserve a second modifier key when mod-tap substitutes the first.
    var heldModifierKeys: Set<UIKeyboardHIDUsage> = []

    /// GCKeyboard bindings that send raw control bytes have no Ghostty key
    /// press to release. Track them separately for repeat and focus cleanup.
    var controlCharacterPresses: [UIKeyboardHIDUsage: UInt8] = [:]

    /// Physical Control-key side tracking for AltGr normalization and right-Control reporting.
    var heldControlSide: Ghostty.HeldControlSide = .none

    /// Press-time modifiers for special keys routed through Ghostty, so release events match.
    var specialKeyPressModifiers: [UIKeyboardHIDUsage: UIKeyModifierFlags] = [:]

    /// Keys whose UIKeyCommand press was consumed by a one-shot overlay action
    /// (session picker select, manual reconnect, AI agent toggle, tmux detach).
    /// Repeat invocations of the held key are swallowed until release so they
    /// don't leak into whatever gained focus after the action.
    var keysConsumedByOverlayAction: Set<UIKeyboardHIDUsage> = []

    /// Hardware modifiers currently held, tracked for mouse event modifier state.
    var heldHardwareModifiers: Ghostty.Input.Mods = .none

    /// Whether GCKeyboard modifier snapshots can currently be trusted.
    var isGCKeyboardModifierStateTrusted = true

    /// UIKit can deliver one physical press of the Cmd+Period system-cancel
    /// chord through both a UIKeyCommand and pressesBegan within milliseconds
    /// (the same twin-delivery behavior ShortcutCaptureUIView dedups).
    /// Time-based so a delivery whose release never reaches pressesEnded
    /// (UIKeyCommand-only rail) cannot wedge the latch.
    private var lastSystemCancelDeliveryTime: CFTimeInterval = 0
    private static let systemCancelDuplicateWindow: CFTimeInterval = 0.05

    /// True for the first delivery of a physical chord press; twins are rejected.
    func consumeSystemCancelChordDelivery() -> Bool {
        let now = CACurrentMediaTime()
        guard now - lastSystemCancelDeliveryTime > Self.systemCancelDuplicateWindow else { return false }
        lastSystemCancelDeliveryTime = now
        return true
    }

    func invalidateKeyCommandCache() {
        cachedKeyCommands = nil
        cachedRemappedCommands = nil
        #if targetEnvironment(macCatalyst)
        cachedModTapKeyCommandSignature = nil
        #endif
    }

    func keyCommands(
        editCompletions: Set<KeyTrigger>,
        hasMarkedText: Bool,
        commandRemapActive: Bool,
        isPhysicalControlDownForSystemShortcutArbitration: Bool
    ) -> [UIKeyCommand]? {
        let remapsCommand = ModTapManager.shared.remapsCommand
        let swap = ModTapManager.shared.swapsCommandOption
        let editKeys = swap ? MenuShortcutState.shared.swappedEditKeys : []
        if remapsCommand != cachedCommandRemap || swap != cachedSwap || cachedEditKeys != editKeys
            || cachedEditCompletions != editCompletions {
            cachedEditCompletions = editCompletions
            cachedEditKeys = editKeys
            invalidateKeyCommandCache()
            cachedSwap = swap
            cachedCommandRemap = remapsCommand
        }
        // Some keyboards deliver commands with no GCKeyboard button. Off
        // must disable UIKit repeat at the source for those keyboards too.
        if #available(iOS 26.0, *) {
            let enabled = SettingsStore.shared.value(Settings.Keyboard.keyRepeat)
            if enabled != cachedRepeatEnabled {
                invalidateKeyCommandCache()
                cachedRepeatEnabled = enabled
            }
        }
        #if targetEnvironment(macCatalyst)
        let currentModTapSignature = ModTapManager.shared.activeRulesByKey.keys
            .map { String($0.rawValue) }
            .sorted()
            .joined(separator: ",")
        if let cached = commandRemapActive ? cachedRemappedCommands : cachedKeyCommands,
           cachedModTapKeyCommandSignature == currentModTapSignature {
            return Self.filterForIME(cached, hasMarkedText: hasMarkedText)
        }
        #else
        // iPadOS checks a focused responder's keyCommands before delivering
        // hardware key presses. While physical Control is down, keep the terminal
        // out of that shortcut-arbitration path so system Control+Space input
        // source switching is not delayed by terminal command matching.
        if isPhysicalControlDownForSystemShortcutArbitration && !commandRemapActive {
            return nil
        }

        if let cached = commandRemapActive ? cachedRemappedCommands : cachedKeyCommands {
            return Self.filterForIME(cached, hasMarkedText: hasMarkedText)
        }
        #endif

        var commands: [UIKeyCommand] = []

        // On Mac Catalyst, Ctrl+A-Z must be registered as UIKeyCommands
        // because pressesBegan doesn't reliably receive these key events.
        // UIKeyCommand also properly routes through the responder chain for multi-window.
        // On iOS/visionOS, these are handled directly in pressesBegan via KeybindManager.
        #if targetEnvironment(macCatalyst)
        for char in "abcdefghijklmnopqrstuvwxyz" {
            let command = UIKeyCommand(
                input: String(char),
                modifierFlags: .control,
                action: #selector(Ghostty.TerminalView.handleControlKey(_:))
            )
            command.wantsPriorityOverSystemBehavior = true
            command.allowKeyRepeat()
            commands.append(command)
        }
        // Ctrl+symbol/digit combinations that produce standard terminal control codes.
        for char in " 2345678-/\\[]`" {
            let command = UIKeyCommand(
                input: String(char),
                modifierFlags: .control,
                action: #selector(Ghostty.TerminalView.handleControlKey(_:))
            )
            command.wantsPriorityOverSystemBehavior = true
            command.allowKeyRepeat()
            commands.append(command)
        }
        // Ctrl+Shift+key variants: register for letters and symbols so they
        // don't fall through to the system responder chain.
        for char in " abcdefghijklmnopqrstuvwxyz2345678-/\\[]`" {
            let command = UIKeyCommand(
                input: String(char),
                modifierFlags: [.control, .shift],
                action: #selector(Ghostty.TerminalView.handleControlKey(_:))
            )
            command.wantsPriorityOverSystemBehavior = true
            command.allowKeyRepeat()
            commands.append(command)
        }

        // On Mac Catalyst, add mod-tap source key commands for active rules.
        // This captures alphanumeric/symbol source keys that bypass pressesBegan.
        commands.append(contentsOf: generateModTapSourceCommands())
        #endif

        // Add dynamically generated keybind commands from KeybindCommandGenerator.
        // On iOS 26+, SwiftUI Commands handle menu shortcuts, so we only include
        // special key commands and actions not handled by menus.
        if #available(iOS 26, *) {
            let generator = KeybindCommandGenerator.shared
            if swap {
                // Include stock shortcuts too. Edit and Close no longer
                // have native equivalents, and Catalyst doesn't deliver
                // Option-printable presses to the raw key handler.
                commands += generator.commandsForLegacyIOS
            } else if remapsCommand {
                // The menu released its Command equivalents. Keep the normal
                // selectors and repeat policy on the unmodified side. This
                // also preserves the generator's exclusion of system paste.
                commands += generator.commandsForIOS26Plus.filter { !$0.modifierFlags.contains(.command) }
                commands += generator.commandsForLegacyIOS.filter { $0.modifierFlags.contains(.command) }
            } else {
                commands += generator.commandsForIOS26Plus
            }
        } else {
            commands.append(contentsOf: KeybindCommandGenerator.shared.commandsForLegacyIOS)

            #if !targetEnvironment(macCatalyst)
            // iPadOS < 26 snapshots a responder's keyCommands for system-shortcut
            // arbitration before Control is held, so the dynamic `keyCommands -> nil`
            // short-circuit does not remove us from Ctrl+Space arbitration in time.
            // Strip Control-modified commands statically; hardware Control chords
            // are handled in pressesBegan.
            commands.removeAll { $0.modifierFlags.contains(.control) }
            #endif
        }

        // Only intercept the active prefix's edit keys. Idle Command-V
        // must retain UIKit's paste intent even if a sequence ends in it.
        let manager = KeybindManager.shared
        let pendingEditSelector = #selector(Ghostty.TerminalView.handlePendingEditCommand(_:))
        if !editCompletions.isEmpty {
            commands.removeAll { command in
                KeyTrigger(uiKeyCommand: command).map(editCompletions.contains) == true
            }
            for trigger in editCompletions {
                let command = UIKeyCommand(input: trigger.uiKeyInput, modifierFlags: trigger.uiModifierFlags,
                                           action: pendingEditSelector)
                command.wantsPriorityOverSystemBehavior = true
                if #available(iOS 26.0, *) { command.repeatBehavior = .nonRepeatable }
                commands.append(command)
            }
        }

        if commandRemapActive {
            // Only publish the broad capture set while the configured side is
            // down. The other side must leave unbound keys and Edit to UIKit.
            commands.removeAll { command in
                let trigger = KeyTrigger(uiKeyCommand: command)
                if swap && trigger == .optionPeriod { return true }
                return command.modifierFlags.contains(.command) && trigger != .commandPeriod
            }
            for char in Ghostty.TerminalView.charToHIDUsage.keys where char != " " {
                for flags in ModTapState.commandChords {
                    if !swap && flags == .command && char == "." { continue } // System Cancel
                    if !swap && flags == .command {
                        #if targetEnvironment(macCatalyst)
                        if "qhm".contains(char), let key = KeyCode(uiKeyInput: String(char)),
                           KeybindManager.shared.bindingsStartingWith(trigger: KeyTrigger(key: key, modifiers: .command)).isEmpty {
                            continue
                        }
                        #elseif os(iOS)
                        if char == "h" { continue } // Home
                        #endif
                    }
                    let command = UIKeyCommand(input: String(char), modifierFlags: flags,
                        action: #selector(Ghostty.TerminalView.handleModTapCommandChord(_:)))
                    command.wantsPriorityOverSystemBehavior = true
                    // Only resolved terminal output may repeat. Repeating
                    // this selector could run Close Tab again after focus moves.
                    if #available(iOS 26.0, *) { command.repeatBehavior = .nonRepeatable }
                    commands.append(command)
                }
            }
        }

        if swap {
            let bindingSelector = #selector(Ghostty.TerminalView.handleKeybindCommand(_:))
            // Catalyst does not deliver physical Option printables as raw
            // presses. Cover the control actions and second strokes omitted
            // by the normal generator, without duplicating a sequence leader.
            if !commandRemapActive {
                var registered = Set(commands.compactMap { KeyTrigger(uiKeyCommand: $0) })
                let paste = KeyTrigger(key: .v, modifiers: .command)
                if manager.action(for: paste) == .paste_from_clipboard, !manager.isSequencePrefix(paste) {
                    registered.insert(paste)
                }
                for binding in manager.activeBindings where binding.action.isAvailableForVisorDispatch
                    && !binding.action.isBrowserPaneAction {
                    guard binding.action.isControlCharacter || binding.sequence.isSequence else { continue }
                    for trigger in binding.sequence.triggers where trigger.modifiers.contains(.command) || trigger == .optionPeriod {
                        guard trigger != .commandPeriod, registered.insert(trigger).inserted else { continue }
                        commands.append(UIKeyCommand(input: trigger.uiKeyInput, modifierFlags: trigger.uiModifierFlags,
                                                     action: bindingSelector))
                    }
                }
            }
            // Preserve ordinary pressesBegan delivery (and its physical repeat
            // owner) for Meta text, arrows and editing keys. Register only
            // actual bindings on the opposite modifier, never every letter.
            commands = commands.compactMap { command in
                let logical = command.modifierFlags
                guard let input = command.input, let action = command.action else { return command }
                let isCapture = action == #selector(Ghostty.TerminalView.handleModTapCommandChord(_:))
                let physical = CommandOptionSwap.flags(logical, key: isCapture ? nil : KeyCode(uiKeyInput: input))
                if let trigger = KeyTrigger(uiKeyCommand: command) {
                    if action == bindingSelector, trigger.modifiers == .command,
                       !editCompletions.contains(trigger), !manager.isSequencePrefix(trigger), let bound = manager.action(for: trigger),
                       bound == .copy_to_clipboard || bound == .select_all {
                        if editKeys.contains(trigger.key) { return nil }
                        let selector = bound == .copy_to_clipboard ? #selector(Ghostty.TerminalView.copy(_:))
                            : #selector(Ghostty.TerminalView.selectAll(_:))
                        let edit = UIKeyCommand(input: input, modifierFlags: physical, action: selector)
                        edit.wantsPriorityOverSystemBehavior = true
                        if #available(iOS 26.0, *) { edit.repeatBehavior = .nonRepeatable }
                        return edit
                    }
                    if action == bindingSelector, trigger.modifiers.contains(.command),
                       !manager.isSequencePrefix(trigger), let bound = manager.action(for: trigger),
                       bound == .previous_tab || bound == .next_tab {
                        return CommandOptionSwap.tabCommand(trigger, action: action) {
                            manager.keybind(for: $0) != nil || manager.isSequencePrefix($0)
                        }
                    }
                }
                guard physical != logical else { return command }
                if logical.contains(.alternate),
                   action != bindingSelector, action != pendingEditSelector,
                   action != #selector(Ghostty.TerminalView.paste(_:)) { return nil }
                let mapped = UIKeyCommand(input: input, modifierFlags: physical, action: action)
                mapped.wantsPriorityOverSystemBehavior = true
                if #available(iOS 26.0, *) { mapped.repeatBehavior = command.repeatBehavior }
                #if !os(visionOS)
                mapped.discoverabilityTitle = command.discoverabilityTitle
                #endif
                return mapped
            }
            // The generator leaves Command-V to UIKit. Only add Option-V
            // here if the Edit menu does not already own the swapped chord.
            let paste = KeyTrigger(key: .v, modifiers: .command)
            if !commandRemapActive, !editKeys.contains(.v), !editCompletions.contains(paste),
               KeybindManager.shared.action(for: paste) == .paste_from_clipboard,
               !KeybindManager.shared.isSequencePrefix(paste) {
                let command = UIKeyCommand(input: "v", modifierFlags: .alternate,
                                           action: #selector(Ghostty.TerminalView.paste(_:)))
                command.wantsPriorityOverSystemBehavior = true
                if #available(iOS 26.0, *) { command.repeatBehavior = .nonRepeatable }
                commands.append(command)
            }
        }

        if #available(iOS 26.0, *), !cachedRepeatEnabled {
            // The generator shares its command objects across terminals.
            commands = commands.map { command in
                guard command.repeatBehavior == .repeatable,
                      let copy = command.copy() as? UIKeyCommand else { return command }
                copy.repeatBehavior = .nonRepeatable
                return copy
            }
        }
        #if targetEnvironment(macCatalyst)
        if cachedModTapKeyCommandSignature != currentModTapSignature {
            invalidateKeyCommandCache()
            cachedModTapKeyCommandSignature = currentModTapSignature
        }
        #endif
        if commandRemapActive { cachedRemappedCommands = commands }
        else { cachedKeyCommands = commands }
        return Self.filterForIME(commands, hasMarkedText: hasMarkedText)
    }

    /// During IME composition, filter out commands for keys the IME needs
    /// (Return, Escape, Tab, Space, Arrows without CMD/Ctrl modifiers).
    /// UIKeyCommands fire before the text input system, so they must be
    /// removed for the IME to see these keys.
    private static func filterForIME(_ commands: [UIKeyCommand], hasMarkedText: Bool) -> [UIKeyCommand] {
        guard hasMarkedText else { return commands }
        let imeConflictInputs: Set<String> = [
            "\r", UIKeyCommand.inputEscape, "\t", " ",
            UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
            UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow
        ]
        return commands.filter { command in
            guard let input = command.input, imeConflictInputs.contains(input) else { return true }
            // Keep commands with CMD or Ctrl (Cmd+Arrow for split nav, etc.).
            return !command.modifierFlags.intersection([.command, .control]).isEmpty
        }
    }

    #if targetEnvironment(macCatalyst)
    /// Convert a mod-tap source key into UIKeyCommand input, if representable.
    /// Modifier-only source keys are handled via pressesBegan and are not emitted here.
    private func modTapSourceCommandInput(for sourceKey: ModTapSourceKey) -> String? {
        // Escape and Tab use dedicated handler paths to preserve existing behavior.
        guard sourceKey != .escape, sourceKey != .tab else { return nil }
        return sourceKey.keyCode?.uiKeyInput
    }

    /// Generate UIKeyCommands for active mod-tap source keys.
    private func generateModTapSourceCommands() -> [UIKeyCommand] {
        let activeRules = ModTapManager.shared.activeRulesByKey.values
        guard !activeRules.isEmpty else { return [] }

        var commands: [UIKeyCommand] = []
        var seenInputs = Set<String>()

        for rule in activeRules {
            guard let input = modTapSourceCommandInput(for: rule.sourceKey) else { continue }
            guard seenInputs.insert(input).inserted else { continue }

            let command = UIKeyCommand(
                input: input,
                modifierFlags: [],
                action: #selector(Ghostty.TerminalView.handleModTapSourceKey(_:))
            )
            command.wantsPriorityOverSystemBehavior = true
            commands.append(command)
        }

        return commands
    }

    func modTapRule(forCommandInput input: String) -> ModTapRule? {
        for rule in ModTapManager.shared.activeRulesByKey.values {
            guard let ruleInput = modTapSourceCommandInput(for: rule.sourceKey) else { continue }
            if ruleInput == input {
                return rule
            }
        }
        return nil
    }
    #endif
}

extension UIKeyCommand {
    /// Opt in to key repeat while the key is held. On iOS 26 the automatic
    /// repeat behavior resolves modifier combos like Shift+Return to
    /// non-repeatable; earlier systems always repeat, so no fallback is needed.
    func allowKeyRepeat() {
        if #available(iOS 26.0, *) {
            repeatBehavior = .repeatable
        }
    }
}
