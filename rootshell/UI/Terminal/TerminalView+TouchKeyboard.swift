#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit

extension Ghostty.TerminalView: TerminalTouchKeyboardHost {
    var touchKeyboardThemeColors: ThemeManager.ThemeInfo.ThemeColors? {
        let (name, _) = ThemeOverrideManager.shared.resolveTheme(tabId: containingTabID, windowId: windowId)
        return ThemeManager.shared.themeInfo(for: name)?.colors
    }

    func touchKeyboardAppearanceDidChange() {
        // UIKit reads keyboardAppearance from the responder, independently of the
        // keys' traits. Wait until trait delivery and activation have finished.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isFirstResponder,
                  self.keyboardAccessoryController?.touchKeyboard?.host === self,
                  self.keyboardAppearance != self.resolvedKeyboardAppearance else { return }
            self.reloadInputViews()
        }
    }

    var touchKeyboardCanSend: Bool {
        isFirstResponder && window != nil && !aiAgentOverlayActive && !showComposeOverlay
            && keyboardAccessoryController?.blocksOnscreenKeys != true
    }

    var touchKeyboardHeldModifiers: KeyModifiers { keyboardAccessoryController?.glassBarHeldModifiers ?? [] }

    func touchKeyboardConsumeHeldModifiers() { keyboardAccessoryController?.consumeGlassBarModifiers() }

    /// Force ASCII Keyboard asks Apple's keyboard for ASCII; this one answers with a Latin layout.
    var touchKeyboardTakesLatinOnly: Bool { SettingsStore.shared.value(Settings.Keyboard.forceASCIIKeyboard) }

    func prepareTouchKeyboardSwitch() {
        // Resolve the current input method before replacing its input view.
        commitKoreanCompositionIfNeeded(external: true)
        if markedTextString != nil { unmarkText() }
        endDictationSession()
        invalidateWritingAssistance(resetDocument: true)
        resetDoubleSpaceTracking()
    }

    func touchKeyboardInsert(_ text: String) {
        guard touchKeyboardCanSend else { return }
        touchKeyboardInputDepth += 1
        defer { touchKeyboardInputDepth -= 1 }
        insertText(text)
    }

    func touchKeyboardConsumeShortcut(_ key: String, modifiers: KeyModifiers) -> Bool {
        guard touchKeyboardCanSend, KeySequenceTracker.shared.isAwaitingSecondKey else { return false }
        resetDoubleSpaceTracking()
        return handleSoftwareKeyShortcut(key, modifiers: modifiers)
    }

    func touchKeyboardSend(_ key: String, modifiers: KeyModifiers, shifted: Character?) {
        guard touchKeyboardCanSend else { return }
        let held = touchKeyboardHeldModifiers
        defer { if !held.isEmpty { keyboardAccessoryController?.consumeGlassBarModifiers() } }
        touchKeyboardSendExactly(key, modifiers: modifiers.union(held), shifted: shifted)
    }

    func touchKeyboardSendExactly(_ key: String, modifiers: KeyModifiers, shifted: Character?) {
        guard touchKeyboardCanSend else { return }
        KeyMacroRunner.shared.cancel(on: self)
        // Special keys bypass insertText, but still interrupt consecutive spaces.
        resetDoubleSpaceTracking()
        // A shortcut wins before the named keys below reach the encoder.
        if handleSoftwareKeyShortcut(key, modifiers: modifiers) { return }
        if key == "\u{7f}", modifiers.isEmpty {
            touchKeyboardInputDepth += 1
            defer { touchKeyboardInputDepth -= 1 }
            deleteBackward()
            return
        }
        invalidateWritingAssistance()
        let functionNumber = Self.softwareFunctionKeyNumber(key)
        if let usage = Self.softwareKeyHIDUsageMap[key] ?? functionNumber.flatMap({ Self.softwareFunctionKeyUsage($0) }) {
            let flags = modifiers.uiKeyModifierFlags
            NotificationCenter.default.post(name: .ghosttyDidReceiveInput, object: self)
            if sendKeyViaGhostty(keyCode: usage, action: .press, modifiers: flags) {
                _ = sendKeyViaGhostty(keyCode: usage, action: .release, modifiers: flags)
                if key == "\r" { invalidateWritingAssistance(resetDocument: true) }
                return
            }
        }
        if let index = functionNumber {
            let fallback = ["\u{1b}OP", "\u{1b}OQ", "\u{1b}OR", "\u{1b}OS", "\u{1b}[15~", "\u{1b}[17~",
                            "\u{1b}[18~", "\u{1b}[19~", "\u{1b}[20~", "\u{1b}[21~", "\u{1b}[23~", "\u{1b}[24~"]
            keyPressed(fallback[index - 1], modifiers: modifiers)
        } else {
            // This path also preserves local-shell Ctrl-C and Escape overlays.
            keyPressed(key, modifiers: modifiers, shifted: shifted)
        }
    }

    var touchKeyboardSuggestionContext: TerminalTouchKeyboardModel.SuggestionContext? {
        guard keyboardAccessoryController?.usesTouchKeyboard == true,
              refreshWritingAssistanceTraits(), activeKeyboardModifiers.isEmpty else { return nil }
        return TerminalTouchKeyboardModel.SuggestionContext(
            document: correctionContext.document, eligibleCount: correctionContext.eligibleUTF16Count,
            generation: correctionContext.generation, documentGeneration: correctionContext.documentGeneration)
    }

    var touchKeyboardPredictionContext: TerminalTouchKeyboardModel.PredictionSnapshot? {
        guard touchKeyboardCanSend, keyboardAccessoryController?.usesTouchKeyboard == true,
              markedTextString == nil, !koreanCompositionModel.hasActiveComposition,
              correctionContext.dictation == nil, activeKeyboardModifiers.isEmpty,
              virtualModTapModifier == nil, heldHardwareModifiers == .none else { return nil }
        return touchPredictionContext.snapshot
    }

    func touchKeyboardAccept(_ text: String, context: TerminalTouchKeyboardModel.SuggestionContext) {
        guard touchKeyboardCanSend, touchKeyboardSuggestionContext == context else { return }
        _ = applyWritingAssistanceReplacement(context.range, text: text + " ", generation: context.generation)
    }

    func touchKeyboardAbbreviation(among abbreviations: Set<String>) -> TerminalTouchKeyboardModel.SuggestionContext? {
        guard keyboardAccessoryController?.usesTouchKeyboard == true,
              refreshWritingAssistanceTraits(), activeKeyboardModifiers.isEmpty,
              let word = KeyMacro.abbreviation(endingIn: correctionContext.document, among: abbreviations) else { return nil }
        return TerminalTouchKeyboardModel.SuggestionContext(
            document: correctionContext.document, abbreviation: word, eligibleCount: correctionContext.eligibleUTF16Count,
            generation: correctionContext.generation, documentGeneration: correctionContext.documentGeneration)
    }

    func touchKeyboardErase(_ context: TerminalTouchKeyboardModel.SuggestionContext) -> Bool {
        guard touchKeyboardCanSend, touchKeyboardAbbreviation(among: [context.word]) == context else { return false }
        return applyWritingAssistanceReplacement(context.range, text: "", generation: context.generation)
    }

    func touchKeyboardInvalidateSuggestions() { invalidateWritingAssistance() }
}

// TerminalKeyboardAccessoryHost
extension Ghostty.TerminalView {
    var keyboardTouchKeyboardHost: TerminalTouchKeyboardHost? { self }
    var keyboardTabID: UUID? { containingTabID }
    var keyboardExpectsFocus: Bool { isFirstResponder || isLogicallyFocused }
    var keyboardLostFocusOutsideWindow: Bool { lostFocusOutsideWindow }
    func keyboardPrepareTouchKeyboardSwitch() { prepareTouchKeyboardSwitch() }
}

#endif
