//
//  SidebarSearchField.swift
//  rootshell
//
//  The vertical tab sidebar's filter field, backed by a real UITextField so
//  keyboard focus and key handling are DETERMINISTIC on both iPad and Mac
//  Catalyst — no timers, no retries, no SwiftUI @FocusState.
//
//  Why not a SwiftUI TextField + @FocusState? Driving @FocusState
//  programmatically to grab first responder is timing-dependent: on iPad it
//  needed a ~300ms delayed Task to land, and on Mac Catalyst it does not
//  reliably install first responder for the panel's embedded hosting
//  controller at all (the keyboard reads as "lost" — typing beeps). Owning the
//  UITextField lets us:
//    * become first responder on real UIKit lifecycle events
//      (`didMoveToWindow` + the SwiftUI update cycle keyed on a request
//      counter), gated only on `window != nil` — never on a clock; and
//    * handle Up/Down/Escape via `pressesBegan` and Return via the delegate,
//      instead of SwiftUI `.onKeyPress` (which only fires while a SwiftUI view
//      owns focus — the fragile part this replaces).
//

import SwiftUI
import UIKit

/// A single-line filter field for the tab sidebar. Renders only the editable
/// field; the magnifying glass / clear-button chrome stays in SwiftUI.
struct SidebarSearchField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var fontSize: CGFloat

    /// Whether the panel is on screen. The overlay keeps this view MOUNTED
    /// off-screen after dismissal, so `window != nil` stays true and is NOT a
    /// sufficient gate — a focus request bumped just before a rapid close would
    /// otherwise re-grab the off-screen field and steal the keyboard back from
    /// the terminal. Checked immediately before `becomeFirstResponder()`.
    var canFocus: Bool

    /// Monotonic focus request. Bump it (from a real event — panel open, row
    /// tap, sheet dismiss) to ask the field to take first responder. The grab
    /// is applied on the next `updateUIView` or `didMoveToWindow` that has a
    /// window AND `canFocus` — deterministically, with no timer. A value of 0
    /// means "do not auto-focus" (e.g. no hardware keyboard, so we never pop the
    /// software keyboard).
    var focusRequestID: Int

    /// Whether Up/Down drive list navigation. Pass false when the list is not
    /// keyboard-navigable (e.g. the clipboard HUD outside keyboard mode) so the
    /// arrows keep their default text-field caret behavior.
    var capturesNavigationKeys: Bool = true
    var selectsAllOnFocus: Bool = false

    var onMoveUpBegan: () -> Void
    var onMoveUpEnded: () -> Void
    var onMoveDownBegan: () -> Void
    var onMoveDownEnded: () -> Void
    /// ← with no text, and → with the caret at the end: where neither has a caret to move.
    /// Nil keeps both as plain caret keys.
    var onMoveLeft: (() -> Void)? = nil
    var onMoveRight: (() -> Void)? = nil
    /// Page, Home and End, and the Terminal menu's scroll commands.
    var onScroll: ((SidebarSearchTextField.Scroll, _ extendsSelection: Bool) -> Void)? = nil
    var onEscape: () -> Void
    var onSubmit: () -> Void

    /// Reports the field's first-responder transitions (begin/end editing) so
    /// the sidebar can show the keyboard-cursor highlight ONLY while the sidebar
    /// actually owns the keyboard. The closure is expected to defer its `@State`
    /// write off the current runloop (resigns can fire mid-update of another view).
    var onFocusChange: (Bool) -> Void

    // Optional command chords, declared as first-responder UIKeyCommands so
    // they win over both ancestor commands and the field's own text-editing
    // behavior. Each command is only registered while its handler is non-nil,
    // so existing call sites are unaffected. Modifier+printable chords must be
    // keyCommands (not `pressesBegan`): on Mac Catalyst those key events never
    // reach `pressesBegan`.
    var onModifiedSubmit: (() -> Void)? = nil   // Cmd+Return
    var onQuickSelect: ((Int) -> Void)? = nil   // Ctrl+1..9 (1-based)
    var onTogglePin: (() -> Void)? = nil        // Ctrl+P
    var onDeleteEntry: (() -> Void)? = nil      // Ctrl+Delete
    var onTab: (() -> Void)? = nil              // Tab (beats UIKit focus movement)
    var onBackTab: (() -> Void)? = nil          // Shift+Tab
    /// Caller-defined chords (e.g. the user's split shortcuts) claimed while
    /// the field is first responder.
    var extraCommands: [SidebarSearchExtraCommand] = []
    /// ⌘A while the field is empty; nil keeps text select-all.
    var onSelectAll: (() -> Void)? = nil
    /// ⌘V / Edit > Paste; returns false to paste as text instead.
    var onPaste: (([NSItemProvider]) -> Bool)? = nil
    /// ⌘C / Edit > Copy with no text selected; returns false to fall back to text copy.
    var onCopy: (() -> Bool)? = nil
    /// While focused, terminal focus recovery yields to this field as it does to a HUD's.
    var claimsKeyboard = false
    /// A sheet covers the field. One with no field of its own leaves first responder
    /// here, so its Return and Esc would act on the list behind it.
    var isCovered = false

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> SidebarSearchTextField {
        let field = SidebarSearchTextField()
        field.delegate = context.coordinator
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.returnKeyType = .search
        field.clearButtonMode = .never
        field.text = text
        // Hug vertically inside the SwiftUI HStack rather than stretching, but
        // stretch horizontally to fill the row (the SwiftUI side asks for
        // maxWidth .infinity).
        field.setContentHuggingPriority(.defaultHigh, for: .vertical)
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textChanged(_:)),
            for: .editingChanged
        )
        // Re-anchor first responder the instant the field is attached to a
        // window, if a focus has been requested while it was off-window.
        field.onWindowAttached = { [weak field] in
            guard let field else { return }
            context.coordinator.applyFocusIfNeeded(field)
        }
        applyHandlers(to: field)
        return field
    }

    func updateUIView(_ field: SidebarSearchTextField, context: Context) {
        context.coordinator.parent = self
        applyHandlers(to: field)
        if field.text != text {
            field.text = text
        }
        let font = UIFont.systemFont(ofSize: fontSize)
        if field.font != font {
            field.font = font
        }
        let labels = context.environment.themeLabels
        if field.placeholder != placeholder || context.coordinator.lastLabels != labels {
            context.coordinator.lastLabels = labels
            if let labels {
                field.textColor = UIColor(labels.primary)
                field.attributedPlaceholder = NSAttributedString(
                    string: placeholder, attributes: [.foregroundColor: UIColor(labels.detail)]
                )
            } else {
                field.textColor = .label
                field.attributedPlaceholder = nil
                field.placeholder = placeholder
            }
        }
        context.coordinator.applyFocusIfNeeded(field)
        context.coordinator.applyCovered(field)
    }

    private func applyHandlers(to field: SidebarSearchTextField) {
        field.capturesNavigationKeys = capturesNavigationKeys
        field.claimsKeyboard = claimsKeyboard
        field.handlers = SidebarSearchTextField.Handlers(
            onMoveUpBegan: onMoveUpBegan,
            onMoveUpEnded: onMoveUpEnded,
            onMoveDownBegan: onMoveDownBegan,
            onMoveDownEnded: onMoveDownEnded,
            onMoveLeft: onMoveLeft,
            onMoveRight: onMoveRight,
            onScroll: onScroll,
            onEscape: onEscape,
            onModifiedSubmit: onModifiedSubmit,
            onQuickSelect: onQuickSelect,
            onTogglePin: onTogglePin,
            onDeleteEntry: onDeleteEntry,
            onTab: onTab,
            onBackTab: onBackTab,
            extraCommands: extraCommands,
            onSelectAll: onSelectAll,
            onPaste: onPaste,
            onCopy: onCopy
        )
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SidebarSearchField
        /// The last focusRequestID we successfully acted on, so a focus is
        /// applied exactly once per bump (idempotent across repeated
        /// `updateUIView`/`didMoveToWindow` calls).
        var lastLabels: ThemeContrast.Labels?
        private var lastAppliedFocusRequestID = 0
        private var focusHopPending = false
        private var gaveUpFocusToCover = false

        init(_ parent: SidebarSearchField) {
            self.parent = parent
        }

        /// `updateUIView` and `didMoveToWindow` can run inside a SwiftUI graph
        /// update, where taking first responder re-enters the graph and can spin
        /// past the scene-update watchdog. The grab runs one main-actor hop later.
        func applyFocusIfNeeded(_ field: SidebarSearchTextField) {
            guard parent.focusRequestID > 0,
                  parent.focusRequestID != lastAppliedFocusRequestID,
                  !focusHopPending else { return }
            focusHopPending = true
            Task { [weak self, weak field] in
                guard let self else { return }
                self.focusHopPending = false
                guard let field else { return }
                self.claimFocus(field)
            }
        }

        /// Gives up the keyboard under a sheet and takes it back after, a hop later
        /// for the same reason as above.
        func applyCovered(_ field: SidebarSearchTextField) {
            guard parent.isCovered ? field.isFirstResponder : gaveUpFocusToCover else { return }
            Task { [weak self, weak field] in
                guard let self, let field else { return }
                if self.parent.isCovered {
                    guard field.isFirstResponder else { return }
                    self.gaveUpFocusToCover = field.resignFirstResponder()
                } else if self.gaveUpFocusToCover {
                    self.gaveUpFocusToCover = false
                    guard self.parent.canFocus, field.window != nil,
                          !Ghostty.isSecureDrawProhibitedAtomic else { return }
                    field.becomeFirstResponder()
                }
            }
        }

        private func claimFocus(_ field: SidebarSearchTextField) {
            let request = parent.focusRequestID
            guard request > 0, request != lastAppliedFocusRequestID else { return }
            // Panel dismissed (or dismissing): the hosting view stays mounted
            // off-screen, so `window != nil` is not enough. Refuse to claim
            // first responder back from the terminal once the panel is hidden.
            // Not recorded as applied, so a later open (which re-presents with a
            // fresh subtree anyway) is unaffected.
            guard parent.canFocus else { return }
            // Not yet in a window: defer to `didMoveToWindow`, which calls back
            // here. We do NOT record the request as applied, so the retry is
            // event-driven, not a poll.
            guard field.window != nil else { return }
            // Presenting a keyboard while the app is inactive/locked draws into
            // the lock snapshot (FrontBoard 0x2BAD45EC). Not recorded as applied,
            // so the request replays on the next update after resume.
            guard !Ghostty.isSecureDrawProhibitedAtomic else { return }
            if field.isFirstResponder {
                if parent.selectsAllOnFocus { field.selectAll(nil) }
                lastAppliedFocusRequestID = request
                return
            }
            if field.becomeFirstResponder() || field.isFirstResponder {
                if parent.selectsAllOnFocus { field.selectAll(nil) }
                lastAppliedFocusRequestID = request
            }
        }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }

        // First-responder transitions. `…DidBeginEditing` fires for user taps
        // AND the programmatic `becomeFirstResponder()` in `applyFocusIfNeeded`;
        // `…DidEndEditing` fires when the terminal takes the keyboard back (the
        // docked case). The SwiftUI side defers its state write off this runloop.
        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onFocusChange(true)
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.onFocusChange(false)
        }
    }
}

/// A chord a panel claims while its field is first responder.
struct SidebarSearchExtraCommand {
    let input: String
    let modifiers: UIKeyModifierFlags
    /// Listed in the iPad hold-⌘ shortcut overlay when non-empty.
    var title: String = ""
    /// The image gallery's menu item may stand in for it; see `menuToggleImageGallery`.
    let isQuickLook: Bool
    let handler: () -> Void

    init(input: String, modifiers: UIKeyModifierFlags, title: String = "", isQuickLook: Bool = false, handler: @escaping () -> Void) {
        self.input = input
        self.modifiers = modifiers
        self.title = title
        self.isQuickLook = isQuickLook
        self.handler = handler
    }
}

/// UITextField that routes list-navigation keys (Up/Down/Escape) to closures
/// while letting everything else — typing, Return — behave normally.
final class SidebarSearchTextField: UITextField, PanelKeyboardClaiming {
    enum Scroll {
        case pageUp, pageDown, top, bottom
    }

    struct Handlers {
        var onMoveUpBegan: () -> Void
        var onMoveUpEnded: () -> Void
        var onMoveDownBegan: () -> Void
        var onMoveDownEnded: () -> Void
        var onMoveLeft: (() -> Void)?
        var onMoveRight: (() -> Void)?
        var onScroll: ((Scroll, Bool) -> Void)?
        var onEscape: () -> Void
        var onModifiedSubmit: (() -> Void)?
        var onQuickSelect: ((Int) -> Void)?
        var onTogglePin: (() -> Void)?
        var onDeleteEntry: (() -> Void)?
        var onTab: (() -> Void)?
        var onBackTab: (() -> Void)?
        var extraCommands: [SidebarSearchExtraCommand] = []
        var onSelectAll: (() -> Void)?
        var onPaste: (([NSItemProvider]) -> Bool)?
        var onCopy: (() -> Bool)?
    }

    var handlers: Handlers?
    var onWindowAttached: (() -> Void)?
    var capturesNavigationKeys = true
    var claimsKeyboard = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onWindowAttached?()
        }
    }

    // Escape is a UIKeyCommand, not a `pressesBegan` case, on purpose: the
    // panel installs its own `.keyboardShortcut(.escape)` (dismiss) on an
    // ANCESTOR, and UIKeyCommands resolve up the responder chain BEFORE
    // `pressesBegan`. Declaring it here — on the first responder — makes the
    // field's two-stage escape (clear filter, then dismiss) win that
    // precedence deterministically instead of being shadowed by the ancestor.
    override var keyCommands: [UIKeyCommand]? {
        guard let handlers else { return nil }
        // IME composition (marked text) owns every key: Return confirms the
        // composition, arrows/digits drive the candidate UI, and Escape
        // cancels it. Claiming any of them here would garble CJK input; once
        // the composition ends the commands come back (UIKit re-queries
        // keyCommands per key event).
        guard markedTextRange == nil else { return nil }
        var commands = [
            UIKeyCommand(
                input: UIKeyCommand.inputEscape,
                modifierFlags: [],
                action: #selector(handleEscapeCommand)
            )
        ]
        if handlers.onModifiedSubmit != nil {
            commands.append(prioritized(UIKeyCommand(
                input: "\r",
                modifierFlags: .command,
                action: #selector(handleModifiedSubmitCommand)
            )))
        }
        if handlers.onQuickSelect != nil {
            for digit in 1...9 {
                commands.append(prioritized(UIKeyCommand(
                    input: "\(digit)",
                    modifierFlags: .control,
                    action: #selector(handleQuickSelectCommand(_:))
                )))
            }
        }
        if handlers.onTogglePin != nil {
            commands.append(prioritized(UIKeyCommand(
                input: "p",
                modifierFlags: .control,
                action: #selector(handleTogglePinCommand)
            )))
        }
        if handlers.onDeleteEntry != nil {
            commands.append(prioritized(UIKeyCommand(
                input: UIKeyCommand.inputDelete,
                modifierFlags: .control,
                action: #selector(handleDeleteEntryCommand)
            )))
        }
        // Tab must be claimed here or the focus system moves focus off the field.
        if handlers.onTab != nil {
            commands.append(prioritized(UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTabCommand))))
        }
        if handlers.onBackTab != nil {
            commands.append(prioritized(UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleBackTabCommand))))
        }
        for (index, extra) in handlers.extraCommands.enumerated() {
            let command = UIKeyCommand(
                title: "", image: nil, action: #selector(handleExtraCommand(_:)),
                input: extra.input, modifierFlags: extra.modifiers, propertyList: index
            )
            if !extra.title.isEmpty { command.discoverabilityTitle = extra.title }
            commands.append(prioritized(command))
        }
        return commands
    }

    /// ⌘A arrives as the Edit menu's selectAll:, which beats any key command,
    /// so a panel that selects list items claims it here while the field is empty.
    override func selectAll(_ sender: Any?) {
        if let onSelectAll = handlers?.onSelectAll, text?.isEmpty ?? true {
            onSelectAll()
        } else {
            super.selectAll(sender)
        }
    }

    /// An override rather than a ⌘V key command: only the paste: action carries the
    /// user's intent, so reading the pasteboard here doesn't show the system prompt.
    override func paste(_ sender: Any?) {
        if let onPaste = handlers?.onPaste, onPaste(UIPasteboard.general.itemProviders) { return }
        super.paste(sender)
    }

    /// Like paste: an override, so Edit > Copy reaches it too. Selected filter text copies as text.
    override func copy(_ sender: Any?) {
        if !hasSelectedText, let onCopy = handlers?.onCopy, onCopy() { return }
        super.copy(sender)
    }

    private var hasSelectedText: Bool {
        selectedTextRange.map { !$0.isEmpty } ?? false
    }

    /// Whether → has nothing left to do in the text.
    private var isCaretAtEnd: Bool {
        guard let selection = selectedTextRange else { return true }
        return selection.isEmpty && compare(selection.end, to: endOfDocument) == .orderedSame
    }

    // Menu key equivalents (⌘↑, ⌘↓ by default) run before any responder's key
    // commands, but send to the first responder, so a scrolling list takes them here.
    @objc func menuScrollPageUp(_ sender: Any?) { menuScroll(.pageUp) }
    @objc func menuScrollPageDown(_ sender: Any?) { menuScroll(.pageDown) }
    @objc func menuScrollToTop(_ sender: Any?) { menuScroll(.top) }
    @objc func menuScrollToBottom(_ sender: Any?) { menuScroll(.bottom) }

    private func menuScroll(_ scroll: Scroll) {
        // The macOS 15 menu owns ⇧Page and ⇧Home/End, so an extending chord can arrive here.
        handlers?.onScroll?(scroll, KeyboardTracker.shared.hardwareModifierFlags.contains(.shift))
    }

    /// The file list's Quick Look has the image gallery's default chord. Taken
    /// here for the same reason, and only while the two chords are the same.
    @objc func menuToggleImageGallery(_ sender: Any?) { imageGalleryChordCommand?.handler() }

    private var imageGalleryChordCommand: SidebarSearchExtraCommand? {
        guard let sequence = KeybindManager.shared.sequence(for: .toggle_image_gallery), !sequence.isSequence,
              let chord = sequence.first else { return nil }
        return handlers?.extraCommands.first { $0.isQuickLook && $0.input == chord.uiKeyInput && $0.modifiers == chord.uiModifierFlags }
    }

    private static let scrollActions: Set<Selector> = [
        #selector(menuScrollPageUp(_:)), #selector(menuScrollPageDown(_:)),
        #selector(menuScrollToTop(_:)), #selector(menuScrollToBottom(_:)),
    ]

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if Self.scrollActions.contains(action) { return handlers?.onScroll != nil }
        if action == #selector(menuToggleImageGallery(_:)) { return imageGalleryChordCommand != nil }
        if action == #selector(selectAll(_:)), handlers?.onSelectAll != nil, text?.isEmpty ?? true {
            return true
        }
        // Non-prompting checks only; an image-only clipboard leaves the text field's own check false.
        if action == #selector(paste(_:)), handlers?.onPaste != nil,
           UIPasteboard.general.hasPasteableContentWithoutPrompt || UIPasteboard.general.numberOfItems > 0 {
            return true
        }
        if action == #selector(copy(_:)), handlers?.onCopy != nil, !hasSelectedText {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// Chords must beat system text-editing behavior (Ctrl+P caret-up, etc.).
    private func prioritized(_ command: UIKeyCommand) -> UIKeyCommand {
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func handleEscapeCommand() {
        handlers?.onEscape()
    }

    @objc private func handleModifiedSubmitCommand() {
        handlers?.onModifiedSubmit?()
    }

    @objc private func handleQuickSelectCommand(_ command: UIKeyCommand) {
        guard let digit = command.input.flatMap({ Int($0) }) else { return }
        handlers?.onQuickSelect?(digit)
    }

    @objc private func handleTogglePinCommand() {
        handlers?.onTogglePin?()
    }

    @objc private func handleDeleteEntryCommand() {
        handlers?.onDeleteEntry?()
    }

    @objc private func handleTabCommand() {
        handlers?.onTab?()
    }

    @objc private func handleBackTabCommand() {
        handlers?.onBackTab?()
    }

    @objc private func handleExtraCommand(_ command: UIKeyCommand) {
        guard let index = command.propertyList as? Int,
              let extra = handlers?.extraCommands, extra.indices.contains(index) else { return }
        extra[index].handler()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { !handleKeyDown($0) }
        if !unhandled.isEmpty {
            super.pressesBegan(Set(unhandled), with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { !handleKeyUp($0) }
        if !unhandled.isEmpty {
            super.pressesEnded(Set(unhandled), with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // A cancelled press must still release any repeat we started on down.
        let unhandled = presses.filter { !handleKeyUp($0) }
        if !unhandled.isEmpty {
            super.pressesCancelled(Set(unhandled), with: event)
        }
    }

    /// Only plain (unmodified) arrows/escape drive navigation; modified
    /// combinations fall through to the system.
    private func isPlain(_ key: UIKey) -> Bool {
        key.modifierFlags.intersection([.command, .control, .alternate, .shift]).isEmpty
    }

    private func scroll(for key: UIKey) -> Scroll? {
        let modifiers = key.modifierFlags.intersection([.command, .control, .alternate, .shift])
        switch key.keyCode {
        // The app's scroll chords, where no menu has claimed them first.
        case .keyboardUpArrow where modifiers == .command: return .pageUp
        case .keyboardDownArrow where modifiers == .command: return .pageDown
        case _ where !modifiers.subtracting(.shift).isEmpty: return nil
        case .keyboardPageUp: return .pageUp
        case .keyboardPageDown: return .pageDown
        case .keyboardHome: return .top
        case .keyboardEnd: return .bottom
        default: return nil
        }
    }

    private func handleKeyDown(_ press: UIPress) -> Bool {
        guard capturesNavigationKeys else { return false }
        // While composing (IME marked text), arrows navigate the candidate UI.
        guard markedTextRange == nil else { return false }
        guard let key = press.key, let handlers else { return false }
        // Fallback for platforms where the Tab keyCommand does not fire.
        if key.keyCode == .keyboardTab, key.modifierFlags.intersection([.command, .control, .alternate]).isEmpty {
            if key.modifierFlags.contains(.shift) {
                guard let onBackTab = handlers.onBackTab else { return false }
                onBackTab()
            } else {
                guard let onTab = handlers.onTab else { return false }
                onTab()
            }
            return true
        }
        // A text field gets these as presses; its key commands for them never fire on iPad.
        if let onScroll = handlers.onScroll, let scroll = scroll(for: key) {
            onScroll(scroll, key.modifierFlags.contains(.shift))
            return true
        }
        guard isPlain(key) else { return false }
        switch key.keyCode {
        case .keyboardUpArrow:
            handlers.onMoveUpBegan()
            return true
        case .keyboardDownArrow:
            handlers.onMoveDownBegan()
            return true
        case .keyboardLeftArrow:
            guard let onMoveLeft = handlers.onMoveLeft, text?.isEmpty ?? true else { return false }
            onMoveLeft()
            return true
        case .keyboardRightArrow:
            guard let onMoveRight = handlers.onMoveRight, isCaretAtEnd else { return false }
            onMoveRight()
            return true
        default:
            return false
        }
    }

    private func handleKeyUp(_ press: UIPress) -> Bool {
        guard let key = press.key, let handlers else { return false }
        switch key.keyCode {
        case .keyboardUpArrow:
            handlers.onMoveUpEnded()
            return true
        case .keyboardDownArrow:
            handlers.onMoveDownEnded()
            return true
        default:
            return false
        }
    }
}
