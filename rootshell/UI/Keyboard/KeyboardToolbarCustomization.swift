//
//  KeyboardToolbarCustomization.swift
//  rootshell
//
//  Data models for keyboard toolbar customization:
//  KeyID (built-in key identifiers), KeySlot (layout slot type),
//  ToolbarLayoutConfig (persisted layout), CustomKey + SequenceStep (user-defined keys).
//

import Foundation
import UIKit

// MARK: - KeyID

/// Identifies a built-in toolbar key. Raw values are stable — never rename or remove a shipped case.
nonisolated enum KeyID: String, Codable, CaseIterable, Hashable, Sendable {
    // Modifiers (5)
    case esc
    case ctrl
    case alt
    case shift
    case cmd

    // Special (1)
    case tab

    // Navigation (5)
    case arrowDrawerToggle
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight

    // Symbols (28)
    case backtick
    case tilde
    case caret
    case underscore
    case backslash
    case pipe
    case leftBracket
    case rightBracket
    case leftBrace
    case rightBrace
    case lessThan
    case greaterThan
    case slash
    case questionMark
    case dash
    case equals
    case singleQuote
    case doubleQuote
    case semicolon
    case colon
    case leftParen
    case rightParen
    case atSign
    case hash
    case dollar
    case percent
    case ampersand
    case asterisk

    // Actions (11)
    case dismiss
    case tabSwitcher
    case compose
    case writingAssistance
    case toolbarSettings
    case paste
    case voiceAgent
    case toggleFullScreen
    case toggleTabBar
    case newConnection
    case appSettings
    case toggleMouseCapture
    case trackpadCursor
    case aiAgent
    case brightnessBoost
    case pictureInPicture
    case remoteDisplays
    case typePassword
    case clipboardManager
    case fileManager
    case httpCapture
    case dictation
    case choosePaneToZoom
    case togglePaneZoom
    case equalizePanes
    case gitDiff
    case imageGallery

    // Toggles (1)
    case drawerToggle

    /// What the Type Password key sends when held: the password, then Return.
    static let typePasswordReturnKeyValue = "__typePasswordReturn__"

    // MARK: - Display Properties

    var displayName: String {
        switch self {
        case .esc: return String(localized: "Escape")
        case .ctrl: return String(localized: "Control")
        case .alt: return String(localized: "Option")
        case .shift: return String(localized: "Shift")
        case .cmd: return String(localized: "Command")
        case .tab: return String(localized: "Tab")
        case .arrowDrawerToggle: return String(localized: "Arrow Joystick")
        case .arrowUp: return String(localized: "Arrow Up")
        case .arrowDown: return String(localized: "Arrow Down")
        case .arrowLeft: return String(localized: "Arrow Left")
        case .arrowRight: return String(localized: "Arrow Right")
        case .backtick: return String(localized: "Backtick `")
        case .tilde: return String(localized: "Tilde ~")
        case .caret: return String(localized: "Caret ^")
        case .underscore: return String(localized: "Underscore _")
        case .backslash: return String(localized: "Backslash \\")
        case .pipe: return String(localized: "Pipe |")
        case .leftBracket: return String(localized: "Left Bracket [")
        case .rightBracket: return String(localized: "Right Bracket ]")
        case .leftBrace: return String(localized: "Left Brace {")
        case .rightBrace: return String(localized: "Right Brace }")
        case .lessThan: return String(localized: "Less Than <")
        case .greaterThan: return String(localized: "Greater Than >")
        case .slash: return String(localized: "Slash /")
        case .questionMark: return String(localized: "Question Mark ?")
        case .dash: return String(localized: "Dash -")
        case .equals: return String(localized: "Equals =")
        case .singleQuote: return String(localized: "Single Quote '")
        case .doubleQuote: return String(localized: "Double Quote \"")
        case .semicolon: return String(localized: "Semicolon ;")
        case .colon: return String(localized: "Colon :")
        case .leftParen: return String(localized: "Left Paren (")
        case .rightParen: return String(localized: "Right Paren )")
        case .atSign: return String(localized: "At Sign @")
        case .hash: return String(localized: "Hash #")
        case .dollar: return String(localized: "Dollar $")
        case .percent: return String(localized: "Percent %")
        case .ampersand: return String(localized: "Ampersand &")
        case .asterisk: return String(localized: "Asterisk *")
        case .dismiss: return String(localized: "Dismiss Keyboard")
        case .tabSwitcher: return String(localized: "Tab Switcher")
        case .compose: return String(localized: "Compose")
        case .writingAssistance: return String(localized: "Writing Assistance")
        case .toolbarSettings: return String(localized: "Toolbar Settings")
        case .paste: return String(localized: "Paste")
        case .voiceAgent: return String(localized: "Voice Agent")
        case .toggleFullScreen: return String(localized: "Toggle Full Screen")
        case .toggleTabBar: return String(localized: "Toggle Top Tab Bar")
        case .newConnection: return String(localized: "New Connection")
        case .appSettings: return String(localized: "App Settings")
        case .toggleMouseCapture: return String(localized: "Toggle Mouse Capture")
        case .trackpadCursor: return String(localized: "Trackpad Cursor")
        case .aiAgent: return String(localized: "AI Agent")
        case .brightnessBoost: return String(localized: "Brightness Boost")
        case .remoteDisplays: return String(localized: "Displays")
        case .pictureInPicture: return String(localized: "Picture in Picture")
        case .typePassword: return String(localized: "Type Password")
        case .clipboardManager: return String(localized: "Clipboard Manager")
        case .fileManager: return String(localized: "File Manager")
        case .httpCapture: return String(localized: "HTTP Capture")
        case .dictation: return String(localized: "Dictation")
        case .choosePaneToZoom: return String(localized: "Choose Pane to Zoom")
        case .togglePaneZoom: return String(localized: "Toggle Pane Zoom")
        case .equalizePanes: return String(localized: "Equalize Panes")
        case .gitDiff: return String(localized: "Git Diff")
        case .imageGallery: return String(localized: "Images", comment: "Toolbar key: show the pane's image gallery")
        case .drawerToggle: return String(localized: "Drawer Toggle")
        }
    }

    /// SF Symbol icon name, if applicable
    var iconName: String? {
        switch self {
        case .esc: return "escape"
        case .ctrl: return "control"
        case .alt: return "option"
        case .shift: return "shift"
        case .cmd: return "command"
        case .tab: return "arrow.right.to.line"
        case .arrowDrawerToggle: return "arrow.up.and.down.and.arrow.left.and.right"
        case .arrowUp: return "arrow.up"
        case .arrowDown: return "arrow.down"
        case .arrowLeft: return "arrow.left"
        case .arrowRight: return "arrow.right"
        case .dismiss: return "chevron.down"
        case .tabSwitcher: return "rectangle.stack"
        case .compose: return "character.cursor.ibeam"
        case .writingAssistance: return TerminalWritingAssistanceMode.toolbarIcon
        case .toolbarSettings: return "gearshape"
        case .paste: return "doc.on.clipboard"
        case .voiceAgent: return "waveform.circle"
        case .toggleFullScreen: return "arrow.up.left.and.arrow.down.right"
        case .toggleTabBar: return "menubar.rectangle"
        case .newConnection: return "plus"
        case .appSettings: return "slider.horizontal.3"
        case .toggleMouseCapture: return "computermouse"
        case .trackpadCursor: return "cursorarrow.motionlines"
        case .aiAgent: return "sparkles"
        case .brightnessBoost: return "sun.max"
        case .remoteDisplays: return "display.2"
        case .pictureInPicture: return "pip.enter"
        case .typePassword: return "key.fill"
        case .clipboardManager: return "list.clipboard"
        case .fileManager: return "folder.badge.gearshape"
        case .httpCapture: return "network.badge.shield.half.filled"
        case .dictation: return "mic"
        case .choosePaneToZoom: return "number.square"
        case .togglePaneZoom: return "arrow.up.left.and.down.right.magnifyingglass"
        case .equalizePanes: return "rectangle.split.2x2"
        case .gitDiff: return GitDiffView.systemImage
        case .imageGallery: return "photo.on.rectangle"
        case .drawerToggle: return "ellipsis"
        default: return nil
        }
    }

    /// The character or key value string this key sends
    var keyValue: String {
        switch self {
        case .esc: return "Esc"
        case .ctrl: return "Ctrl"
        case .alt: return "Alt"
        case .shift: return "Shift"
        case .cmd: return "Cmd"
        case .tab: return "\t"
        case .arrowDrawerToggle: return "__arrowDrawer__"
        case .arrowUp: return "\u{1B}[A"
        case .arrowDown: return "\u{1B}[B"
        case .arrowLeft: return "\u{1B}[D"
        case .arrowRight: return "\u{1B}[C"
        case .backtick: return "`"
        case .tilde: return "~"
        case .caret: return "^"
        case .underscore: return "_"
        case .backslash: return "\\"
        case .pipe: return "|"
        case .leftBracket: return "["
        case .rightBracket: return "]"
        case .leftBrace: return "{"
        case .rightBrace: return "}"
        case .lessThan: return "<"
        case .greaterThan: return ">"
        case .slash: return "/"
        case .questionMark: return "?"
        case .dash: return "-"
        case .equals: return "="
        case .singleQuote: return "'"
        case .doubleQuote: return "\""
        case .semicolon: return ";"
        case .colon: return ":"
        case .leftParen: return "("
        case .rightParen: return ")"
        case .atSign: return "@"
        case .hash: return "#"
        case .dollar: return "$"
        case .percent: return "%"
        case .ampersand: return "&"
        case .asterisk: return "*"
        case .dismiss: return "__dismiss__"
        case .tabSwitcher: return "__tabswitcher__"
        case .compose: return "__compose__"
        case .writingAssistance: return "__writingAssistance__"
        case .toolbarSettings: return "__toolbarSettings__"
        case .paste: return "__paste__"
        case .voiceAgent: return "__voiceAgent__"
        case .toggleFullScreen: return "__toggleFullScreen__"
        case .toggleTabBar: return "__toggleTabBar__"
        case .newConnection: return "__newConnection__"
        case .appSettings: return "__appSettings__"
        case .toggleMouseCapture: return "__toggleMouseCapture__"
        case .trackpadCursor: return "__trackpadCursor__"
        case .aiAgent: return "__aiAgent__"
        case .brightnessBoost: return "__brightnessBoost__"
        case .remoteDisplays: return "__remoteDisplays__"
        case .pictureInPicture: return "__pictureInPicture__"
        case .typePassword: return "__typePassword__"
        case .clipboardManager: return "__clipboardManager__"
        case .fileManager: return "__fileManager__"
        case .httpCapture: return "__httpCapture__"
        case .dictation: return "__dictation__"
        case .choosePaneToZoom: return "__choosePaneToZoom__"
        case .togglePaneZoom: return "__togglePaneZoom__"
        case .equalizePanes: return "__equalizePanes__"
        case .gitDiff: return "__gitDiff__"
        case .imageGallery: return "__imageGallery__"
        case .drawerToggle: return "__extraDrawer__"
        }
    }

    /// Converts this KeyID to a KeyDefinition for the toolbar view
    var keyDefinition: KeyDefinition {
        switch self {
        case .esc: return .esc
        case .ctrl: return .ctrl
        case .alt: return .alt
        case .shift: return .shift
        case .cmd: return .cmd
        case .tab: return .tab
        case .arrowDrawerToggle: return .arrowDrawerToggle
        case .arrowUp: return .text("\u{1B}[A")
        case .arrowDown: return .text("\u{1B}[B")
        case .arrowLeft: return .text("\u{1B}[D")
        case .arrowRight: return .text("\u{1B}[C")
        case .dismiss: return .dismiss
        case .tabSwitcher: return .tabSwitcher
        case .compose: return .compose
        case .writingAssistance: return .text(keyValue)
        case .toolbarSettings: return .toolbarSettings
        case .paste: return .paste
        case .voiceAgent: return .voiceAgent
        case .toggleFullScreen: return .toggleFullScreen
        case .toggleTabBar: return .toggleTabBar
        case .newConnection: return .newConnection
        case .appSettings: return .appSettings
        case .toggleMouseCapture: return .toggleMouseCapture
        case .aiAgent: return .aiAgent
        case .brightnessBoost: return .brightnessBoost
        case .clipboardManager: return .clipboardManager
        case .fileManager: return .fileManager
        case .httpCapture: return .httpCapture
        case .dictation: return .dictation
        case .drawerToggle: return .extraKeysDrawerToggle
        default:
            // All symbol keys use single-text display
            return .text(keyValue)
        }
    }

    /// False for keys whose feature this build or device lacks; they stay in the layout but don't render.
    func isAvailable(in context: ToolbarContext) -> Bool {
        switch self {
        case .remoteDisplays:
            #if os(iOS)
            return context == .screenSharing
            #else
            return false
            #endif
        case .imageGallery: return context == .terminal
        case .pictureInPicture: return context == .screenSharing && VNCPictureInPicture.isSupported
        case .dictation: return DictationSupport.isEnabled
        case .trackpadCursor:
            // A Mac always has a real pointer.
            #if targetEnvironment(macCatalyst)
            return false
            #else
            return true
            #endif
        case .httpCapture:
            #if !CHINA_BUILD && (!targetEnvironment(macCatalyst) || STANDALONE)
            return true
            #else
            return false
            #endif
        default: return true
        }
    }

    /// Whether this key is a modifier (esc/ctrl/alt/shift/cmd)
    var isModifier: Bool {
        switch self {
        case .esc, .ctrl, .alt, .shift, .cmd: return true
        default: return false
        }
    }

    /// Category for grouping in settings UI
    var category: KeyCategory {
        switch self {
        case .esc, .ctrl, .alt, .shift, .cmd: return .modifier
        case .tab: return .special
        case .arrowDrawerToggle, .arrowUp, .arrowDown, .arrowLeft, .arrowRight: return .navigation
        case .dismiss, .tabSwitcher, .compose, .writingAssistance, .toolbarSettings, .paste, .voiceAgent,
             .toggleFullScreen, .toggleTabBar, .newConnection, .appSettings,
             .toggleMouseCapture, .trackpadCursor, .aiAgent, .brightnessBoost, .typePassword, .clipboardManager, .fileManager, .httpCapture, .dictation,
             .pictureInPicture, .remoteDisplays, .choosePaneToZoom, .togglePaneZoom, .equalizePanes, .gitDiff, .imageGallery: return .action
        case .drawerToggle: return .toggle
        default: return .symbol
        }
    }

    enum KeyCategory: String, Sendable {
        case modifier, special, navigation, symbol, action, toggle
    }
}

// MARK: - KeySlot

/// A slot in the toolbar layout — either a built-in key or a reference to a custom key.
nonisolated enum KeySlot: Codable, Hashable, Sendable {
    case builtIn(KeyID)
    case custom(UUID)

    var keyID: KeyID? {
        if case .builtIn(let id) = self { return id }
        return nil
    }

    var customID: UUID? {
        if case .custom(let id) = self { return id }
        return nil
    }

    var glyphKind: ToolbarGlyphKind {
        guard let keyID else { return .custom }
        switch keyID.category {
        case .modifier: return .modifier
        case .special, .navigation: return .navigation
        case .symbol: return .symbol
        case .action, .toggle: return .action
        }
    }
}

// MARK: - DrawerToggleMode

/// How the "…" button behaves when more than one drawer row is configured.
enum DrawerToggleMode: String, Codable, CaseIterable, Sendable {
    /// Each press reveals one more drawer row; when all are open, the next press collapses them.
    case stack
    /// Each press swaps the single drawer row's contents to the next drawer.
    case cycle

    var displayName: String {
        switch self {
        case .stack: return String(localized: "Stack")
        case .cycle: return String(localized: "Cycle")
        }
    }
}

// MARK: - ToolbarContext

/// The kind of session a toolbar layout serves. Raw values are persisted.
nonisolated enum ToolbarContext: String, CaseIterable, Hashable, Sendable {
    case terminal
    case screenSharing
    case kvm

    var displayName: String {
        switch self {
        case .terminal: return String(localized: "Terminal")
        case .screenSharing: return String(localized: "Screen Sharing")
        case .kvm: return String(localized: "KVM")
        }
    }

    var iconName: String {
        switch self {
        case .terminal: return "apple.terminal"
        case .screenSharing: return "display.2"
        case .kvm: return "cable.connector"
        }
    }

    /// Screen Sharing and KVM draw their toolbar inside the remote screen's glass bar.
    var usesGlassBar: Bool { self != .terminal }
}

// MARK: - KeyboardToolbarStyle

/// How the system keyboard's toolbar is drawn. All sit on the keyboard's own
/// backdrop; glass adds a capsule around the keys, and the glass bar a clear one
/// the terminal's scrollback slides under. Raw values are persisted.
nonisolated enum KeyboardToolbarStyle: String, CaseIterable, Sendable {
    case flat
    case glass
    case glassBar = "glass-bar"

    var displayName: String {
        switch self {
        case .flat: return String(localized: "Flat")
        case .glass: return String(localized: "Glass")
        case .glassBar: return String(localized: "Glass Bar")
        }
    }

    /// Glass Bar on iOS 26, where it draws real glass. Before 26 it falls back to a
    /// blur, and Catalyst and visionOS resolve it to glass, so those stay flat.
    static var defaultStyle: KeyboardToolbarStyle {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return .flat
        #else
        if #available(iOS 26.0, *) { return .glassBar }
        return .flat
        #endif
    }

    /// The glass bar needs the iPhone and iPad keyboard; elsewhere it reads as glass.
    static var selectableCases: [KeyboardToolbarStyle] {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return [.flat, .glass]
        #else
        return allCases
        #endif
    }

    var resolved: KeyboardToolbarStyle {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return self == .glassBar ? .glass : self
        #else
        return self
        #endif
    }
}

// MARK: - Glyph Colors

/// How toolbar keys color their symbols and labels, on every surface a
/// toolbar is drawn. Raw values are persisted.
enum KeyboardToolbarGlyphColoring: String, CaseIterable, Sendable {
    /// Each surface's own ink with accents for select built-in keys.
    case standard
    case single
    case byKind

    var displayName: String {
        switch self {
        case .standard: return String(localized: "Standard")
        case .single: return String(localized: "One Color")
        case .byKind: return String(localized: "By Key Type")
        }
    }
}

/// The kinds of key that By Key Type colors apart.
nonisolated enum ToolbarGlyphKind: CaseIterable, Hashable, Sendable {
    case modifier
    case navigation
    case symbol
    case action
    case custom

    var displayName: String {
        switch self {
        case .modifier: return String(localized: "Modifiers")
        case .navigation: return String(localized: "Tab and Arrows")
        case .symbol: return String(localized: "Symbols")
        case .action: return String(localized: "Actions")
        case .custom: return String(localized: "Custom Keys")
        }
    }

    var colorKey: SettingKey<String> {
        switch self {
        case .modifier: Settings.KeyboardToolbar.glyphColorModifiers
        case .navigation: Settings.KeyboardToolbar.glyphColorNavigation
        case .symbol: Settings.KeyboardToolbar.glyphColorSymbols
        case .action: Settings.KeyboardToolbar.glyphColorActions
        case .custom: Settings.KeyboardToolbar.glyphColorCustomKeys
        }
    }
}

// MARK: - KeyboardToolbarSize

/// How large a toolbar's keys are, chosen per kind of display. Raw values are persisted.
enum KeyboardToolbarSize: String, CaseIterable, Sendable {
    /// The system keyboard's toolbar at its usual size; the terminal
    /// keyboard's toolbar row sized with the keyboard.
    case automatic
    case small
    case medium
    case large
    case extraLarge

    var displayName: String {
        switch self {
        case .automatic: return String(localized: "Automatic")
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        case .extraLarge: return String(localized: "Extra Large")
        }
    }

    /// Applied to the system keyboard toolbar's usual key sizes, whose width the
    /// terminal keyboard's toolbar counts with too.
    var scale: CGFloat {
        switch self {
        case .automatic, .medium: return 1
        case .small: return 0.86
        case .large: return 1.16
        case .extraLarge: return 1.34
        }
    }

    /// The terminal keyboard's toolbar and drawer row heights; nil sizes them with the keyboard.
    var terminalKeyboardRows: (toolbar: CGFloat, drawer: CGFloat)? {
        switch self {
        case .automatic: return nil
        case .small: return (38, 36)
        case .medium: return (42, 40)
        case .large: return (48, 44)
        case .extraLarge: return (56, 52)
        }
    }

    /// The setting for the display the app is on: a Duo's two displays each
    /// have their own, as do iPhone and iPad.
    static var currentKey: SettingKey<KeyboardToolbarSize> {
        if DuoHingeEvents.hasHinge {
            return DuoHingeEvents.isFrontDisplay ? Settings.KeyboardToolbar.sizeDuoFront : Settings.KeyboardToolbar.sizeDuoInner
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? Settings.KeyboardToolbar.sizePad : Settings.KeyboardToolbar.sizePhone
    }

    /// visionOS draws the toolbar as a fixed-size ornament, so it has no size to choose.
    static var current: KeyboardToolbarSize {
        #if os(visionOS)
        .automatic
        #else
        SettingsStore.shared.value(currentKey)
        #endif
    }

    /// The narrowest a main-row key may get on the display the app is on, in
    /// points. Keys fill the row and narrow as more are added, so a wider
    /// floor scrolls or overflows the row sooner. Set per display like the size.
    static var currentMinimumKeyWidthKey: SettingKey<Double> {
        if DuoHingeEvents.hasHinge {
            return DuoHingeEvents.isFrontDisplay
                ? Settings.KeyboardToolbar.minKeyWidthDuoFront : Settings.KeyboardToolbar.minKeyWidthDuoInner
        }
        return UIDevice.current.userInterfaceIdiom == .pad
            ? Settings.KeyboardToolbar.minKeyWidthPad : Settings.KeyboardToolbar.minKeyWidthPhone
    }

    /// 0 leaves the width to the toolbar.
    static var currentMinimumKeyWidth: Double {
        #if os(visionOS)
        0
        #else
        normalizedMinimumKeyWidth(SettingsStore.shared.value(currentMinimumKeyWidthKey))
        #endif
    }

    /// What the minimum key width can be set to; its low end means automatic.
    static let minimumKeyWidthRange: ClosedRange<Double> = 40...140

    /// Clamps into the range, or 0 for automatic. Stored values predating the
    /// key's range may be huge or non-finite and would trap `Int(_:)`.
    static func normalizedMinimumKeyWidth(_ width: Double) -> Double {
        width > minimumKeyWidthRange.lowerBound ? min(width, minimumKeyWidthRange.upperBound) : 0
    }
}

// MARK: - ToolbarLayoutConfig

/// Persisted toolbar layout configuration.
struct ToolbarLayoutConfig: Equatable, Sendable {
    var version: Int
    var mainRow: [KeySlot]
    /// One or more drawer rows. Invariant: never empty — always at least one row (possibly `[]`).
    var drawerRows: [[KeySlot]]
    var hiddenKeys: Set<KeyID>
    /// Optional groups at the ends of the main row, which keep their place when
    /// the row overflows. nil while a group is off.
    var pinnedLeading: [KeySlot]? = nil
    var pinnedTrailing: [KeySlot]? = nil
    /// Drawer keys take the main row's key width, so every row shares its
    /// columns. The terminal keyboard's own toolbar always does.
    var drawerMatchesMainRow = false
    /// A main row too long for its width scrolls between the pinned sections
    /// rather than spilling into the drawer.
    var mainRowScrolls = false
    /// Lets a drag cross neighboring modifiers in the scrolling keys, as it
    /// does on a fixed row. Off, every drag there scrolls.
    var scrollingModifierSwipes = false

    /// Every placed slot, in display order.
    var placedSlots: [KeySlot] {
        (pinnedLeading ?? []) + mainRow + (pinnedTrailing ?? []) + drawerRows.flatMap { $0 }
    }

    /// Takes a slot out of whichever row holds it.
    mutating func remove(_ slot: KeySlot) {
        pinnedLeading?.removeAll { $0 == slot }
        mainRow.removeAll { $0 == slot }
        pinnedTrailing?.removeAll { $0 == slot }
        for index in drawerRows.indices {
            drawerRows[index].removeAll { $0 == slot }
        }
    }

    // MARK: - Defaults

    static let currentVersion = 25

    static func defaultConfig(for idiom: UIUserInterfaceIdiom) -> ToolbarLayoutConfig {
        switch idiom {
        case .pad:
            return iPadDefault
        default:
            return iPhoneDefault
        }
    }

    static let iPhoneDefault = ToolbarLayoutConfig(
        version: currentVersion,
        mainRow: [
            .builtIn(.dismiss),
            .builtIn(.tabSwitcher),
            .builtIn(.esc),
            .builtIn(.ctrl),
            .builtIn(.gitDiff),
            .builtIn(.shift),
            .builtIn(.tab),
            .builtIn(.arrowDrawerToggle),
            .builtIn(.drawerToggle),
            .builtIn(.toolbarSettings),
        ],
        drawerRows: [[
            .builtIn(.alt),
            .builtIn(.cmd),
            .builtIn(.backtick),
            .builtIn(.tilde),
            .builtIn(.caret),
            .builtIn(.underscore),
            .builtIn(.backslash),
            .builtIn(.pipe),
            .builtIn(.leftBracket),
            .builtIn(.rightBracket),
            .builtIn(.leftBrace),
            .builtIn(.rightBrace),
            .builtIn(.slash),
            .builtIn(.questionMark),
            .builtIn(.dash),
            .builtIn(.equals),
            .builtIn(.singleQuote),
            .builtIn(.doubleQuote),
            .builtIn(.leftParen),
            .builtIn(.rightParen),
            .builtIn(.atSign),
            .builtIn(.hash),
            .builtIn(.dollar),
            .builtIn(.percent),
            .builtIn(.semicolon),
            .builtIn(.colon),
            .builtIn(.lessThan),
            .builtIn(.greaterThan),
            .builtIn(.ampersand),
            .builtIn(.asterisk),
            .builtIn(.paste),
            .builtIn(.compose),
            .builtIn(.voiceAgent),
            .builtIn(.dictation),
            .builtIn(.toggleFullScreen),
            .builtIn(.toggleTabBar),
            .builtIn(.choosePaneToZoom),
            .builtIn(.togglePaneZoom),
            .builtIn(.equalizePanes),
            .builtIn(.newConnection),
            .builtIn(.toggleMouseCapture),
            .builtIn(.trackpadCursor),
            .builtIn(.aiAgent),
            .builtIn(.brightnessBoost),
            .builtIn(.clipboardManager),
            .builtIn(.fileManager),
            .builtIn(.imageGallery),
            .builtIn(.writingAssistance),
            .builtIn(.httpCapture),
            .builtIn(.appSettings),
        ]],
        hiddenKeys: [.typePassword]
    )

    // Through v22 these keys followed Toolbar Settings on the iPad main row.
    private static let iPadMainRowExtras: [KeySlot] = [
        .builtIn(.alt),
        .builtIn(.cmd),
        .builtIn(.backtick),
        .builtIn(.dash),
        .builtIn(.slash),
        .builtIn(.singleQuote),
        .builtIn(.semicolon),
        .builtIn(.leftBracket),
        .builtIn(.rightBracket),
    ]

    static let iPadDefault = ToolbarLayoutConfig(
        version: currentVersion,
        mainRow: iPhoneDefault.mainRow,
        drawerRows: [iPadMainRowExtras + [
            .builtIn(.tilde),
            .builtIn(.caret),
            .builtIn(.underscore),
            .builtIn(.backslash),
            .builtIn(.pipe),
            .builtIn(.leftBrace),
            .builtIn(.rightBrace),
            .builtIn(.lessThan),
            .builtIn(.greaterThan),
            .builtIn(.questionMark),
            .builtIn(.equals),
            .builtIn(.doubleQuote),
            .builtIn(.colon),
            .builtIn(.leftParen),
            .builtIn(.rightParen),
            .builtIn(.atSign),
            .builtIn(.hash),
            .builtIn(.dollar),
            .builtIn(.percent),
            .builtIn(.ampersand),
            .builtIn(.asterisk),
            .builtIn(.paste),
            .builtIn(.compose),
            .builtIn(.voiceAgent),
            .builtIn(.dictation),
            .builtIn(.toggleFullScreen),
            .builtIn(.toggleTabBar),
            .builtIn(.choosePaneToZoom),
            .builtIn(.togglePaneZoom),
            .builtIn(.equalizePanes),
            .builtIn(.newConnection),
            .builtIn(.toggleMouseCapture),
            .builtIn(.trackpadCursor),
            .builtIn(.aiAgent),
            .builtIn(.brightnessBoost),
            .builtIn(.clipboardManager),
            .builtIn(.fileManager),
            .builtIn(.imageGallery),
            .builtIn(.writingAssistance),
            .builtIn(.httpCapture),
            .builtIn(.appSettings),
        ]],
        hiddenKeys: [.typePassword]
    )

    // MARK: - Migration

    /// Migrate a saved config from an older version to the current version.
    /// New keys (present in defaults but not in saved and not hidden) are appended to their default section.
    /// Removed keys (saved but KeyID case gone) are silently removed.
    static func migrate(_ saved: ToolbarLayoutConfig, idiom: UIUserInterfaceIdiom) -> ToolbarLayoutConfig {
        guard saved.version < currentVersion else { return saved }

        let defaults = defaultConfig(for: idiom)
        var migrated = saved
        if migrated.drawerRows.isEmpty { migrated.drawerRows = [[]] }

        // Saved defaults (including Reset to Defaults) should follow the new
        // placement. Compare the complete layout so custom placements stay intact.
        var previousDefaults = defaults
        previousDefaults.version = saved.version
        for row in previousDefaults.drawerRows.indices {
            previousDefaults.drawerRows[row].removeAll {
                $0 == .builtIn(.equalizePanes) || (saved.version <= 23 && $0 == .builtIn(.imageGallery))
            }
        }
        if idiom == .pad && saved.version <= 22 {
            previousDefaults.mainRow += iPadMainRowExtras
            previousDefaults.drawerRows[0].removeFirst(iPadMainRowExtras.count)
        }
        if saved.version <= 21 {
            // Through v21, Writing Assistance occupied Git Diff's main-row slot.
            previousDefaults.mainRow = previousDefaults.mainRow.map {
                $0 == .builtIn(.gitDiff) ? .builtIn(.writingAssistance) : $0
            }
            previousDefaults.drawerRows = previousDefaults.drawerRows.map { row in
                row.map { $0 == .builtIn(.writingAssistance) ? .builtIn(.gitDiff) : $0 }
            }
        }
        if saved.version < 18 { previousDefaults.hiddenKeys.remove(.typePassword) }
        if idiom == .pad && saved.version <= 13 {
            // Reconstruct the iPad order shipped through v13 before comparing
            // saved defaults. Do not reorder user-customized layouts.
            previousDefaults.mainRow.removeAll { $0 == .builtIn(.alt) || $0 == .builtIn(.cmd) }
            previousDefaults.mainRow.insert(.builtIn(.alt), at: 4)
            previousDefaults.mainRow.removeAll { $0 == .builtIn(.writingAssistance) }
            previousDefaults.mainRow.insert(contentsOf: [.builtIn(.cmd), .builtIn(.writingAssistance)], at: 6)
        }
        if saved.version < 13 {
            previousDefaults.mainRow = previousDefaults.mainRow.map {
                $0 == .builtIn(.writingAssistance) ? .builtIn(.compose) : $0
            }
            for row in previousDefaults.drawerRows.indices {
                previousDefaults.drawerRows[row].removeAll { $0 == .builtIn(.compose) }
            }
            if saved.version == 12,
               let composeIndex = previousDefaults.mainRow.firstIndex(of: .builtIn(.compose)) {
                previousDefaults.mainRow.insert(.builtIn(.writingAssistance), at: composeIndex + 1)
            }
        }
        if saved.version >= 11, saved == previousDefaults {
            return defaults
        }

        // v2 → v3: Move toolbar settings from drawer to main row (after drawer toggle)
        if saved.version < 3 && !saved.hiddenKeys.contains(.toolbarSettings) {
            // Remove from all rows
            migrated.mainRow.removeAll { $0 == .builtIn(.toolbarSettings) }
            for i in migrated.drawerRows.indices {
                migrated.drawerRows[i].removeAll { $0 == .builtIn(.toolbarSettings) }
            }

            // Insert after .drawerToggle in main row, or append if not found
            if let toggleIndex = migrated.mainRow.firstIndex(of: .builtIn(.drawerToggle)) {
                migrated.mainRow.insert(.builtIn(.toolbarSettings), at: toggleIndex + 1)
            } else {
                migrated.mainRow.append(.builtIn(.toolbarSettings))
            }
        }

        // v17 → v18: Type Password is opt-in and starts hidden.
        if saved.version < 18 { migrated.hiddenKeys.insert(.typePassword) }

        // Collect all KeyIDs currently in the saved config
        let savedKeyIDs = Set(migrated.placedSlots.compactMap(\.keyID))

        // Find new keys in defaults that aren't in saved and aren't hidden
        let defaultMainKeyIDs = defaults.mainRow.compactMap(\.keyID)
        let defaultDrawerKeyIDs = defaults.drawerRows.flatMap { $0 }.compactMap(\.keyID)

        for keyID in defaultMainKeyIDs where !savedKeyIDs.contains(keyID) && !saved.hiddenKeys.contains(keyID) {
            migrated.mainRow.append(.builtIn(keyID))
        }
        for keyID in defaultDrawerKeyIDs where !savedKeyIDs.contains(keyID) && !saved.hiddenKeys.contains(keyID) {
            migrated.drawerRows[0].append(.builtIn(keyID))
        }

        // Remove slots referencing KeyIDs that no longer exist
        let validKeyIDs = Set(KeyID.allCases)
        migrated.mainRow.removeAll { slot in
            if let keyID = slot.keyID { return !validKeyIDs.contains(keyID) }
            return false
        }
        for i in migrated.drawerRows.indices {
            migrated.drawerRows[i].removeAll { slot in
                if let keyID = slot.keyID { return !validKeyIDs.contains(keyID) }
                return false
            }
        }
        migrated.hiddenKeys = migrated.hiddenKeys.filter { validKeyIDs.contains($0) }

        if migrated.drawerRows.isEmpty {
            migrated.drawerRows = [[]]
        }

        migrated.version = currentVersion
        return migrated
    }
}

// MARK: - ToolbarLayoutConfig Codable

// Manual Codable: v10 and earlier persisted a single `drawerRow` array; v11+
// persists `drawerRows`. The decoder accepts either shape so old configs load
// losslessly, and the encoder also writes the first row under the legacy key
// so a downgraded build still finds a usable layout.
extension ToolbarLayoutConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case version
        case mainRow
        case drawerRows
        case drawerRow  // legacy (v ≤ 10)
        case hiddenKeys
        case pinnedLeading
        case pinnedTrailing
        case drawerMatchesMainRow
        case mainRowScrolls
        case scrollingModifierSwipes
    }

    // `mainRow` is stored with the pinned groups folded in, so a build that
    // predates them shows the same row. Its edits win: a pinned key it moved
    // or hid is no longer pinned here.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        let storedMainRow = try container.decode([KeySlot].self, forKey: .mainRow)
        let leading = try container.decodeIfPresent([KeySlot].self, forKey: .pinnedLeading)?
            .filter { storedMainRow.contains($0) }
        let trailing = try container.decodeIfPresent([KeySlot].self, forKey: .pinnedTrailing)?
            .filter { storedMainRow.contains($0) && leading?.contains($0) != true }
        pinnedLeading = leading
        pinnedTrailing = trailing
        mainRow = storedMainRow.filter { leading?.contains($0) != true && trailing?.contains($0) != true }
        drawerMatchesMainRow = try container.decodeIfPresent(Bool.self, forKey: .drawerMatchesMainRow) ?? false
        mainRowScrolls = try container.decodeIfPresent(Bool.self, forKey: .mainRowScrolls) ?? false
        scrollingModifierSwipes = try container.decodeIfPresent(Bool.self, forKey: .scrollingModifierSwipes) ?? false
        hiddenKeys = try container.decode(Set<KeyID>.self, forKey: .hiddenKeys)
        if let rows = try container.decodeIfPresent([[KeySlot]].self, forKey: .drawerRows) {
            drawerRows = rows.isEmpty ? [[]] : rows
        } else {
            drawerRows = [try container.decodeIfPresent([KeySlot].self, forKey: .drawerRow) ?? []]
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode((pinnedLeading ?? []) + mainRow + (pinnedTrailing ?? []), forKey: .mainRow)
        try container.encode(drawerRows, forKey: .drawerRows)
        try container.encode(drawerRows[0], forKey: .drawerRow)
        try container.encode(hiddenKeys, forKey: .hiddenKeys)
        try container.encodeIfPresent(pinnedLeading, forKey: .pinnedLeading)
        try container.encodeIfPresent(pinnedTrailing, forKey: .pinnedTrailing)
        if drawerMatchesMainRow { try container.encode(true, forKey: .drawerMatchesMainRow) }
        if mainRowScrolls { try container.encode(true, forKey: .mainRowScrolls) }
        if scrollingModifierSwipes { try container.encode(true, forKey: .scrollingModifierSwipes) }
    }
}

// MARK: - SavedToolbarLayout

/// A named copy of one toolbar's layout, to return to after experimenting.
struct SavedToolbarLayout: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Raw `ToolbarContext` it was saved from; a newer build's reads as the terminal.
    var sourceName: String
    var date: Date
    var layout: ToolbarLayoutConfig
    /// The custom keys the layout places and the ones those run, so restoring brings back any deleted since.
    var customKeys: [CustomKey]

    var source: ToolbarContext { ToolbarContext(rawValue: sourceName) ?? .terminal }
}

// MARK: - CustomKey

/// A user-defined key that sends an arbitrary sequence of key combos and text.
struct CustomKey: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var label: String
    var iconName: String?
    var sequence: [SequenceStep]
    /// Hex RGB. Wins over the toolbar's key colors.
    var colorHex: String?
    /// While the keyboard is hidden, sends the sequence, then shows the
    /// keyboard until one more input is sent.
    var showsKeyboardOnce: Bool
    /// Typed on the terminal keyboard, this offers the key in the suggestion bar.
    var abbreviation: String?

    init(id: UUID = UUID(), label: String, iconName: String? = nil, sequence: [SequenceStep] = [],
         colorHex: String? = nil, showsKeyboardOnce: Bool = false, abbreviation: String? = nil) {
        self.id = id
        self.label = label
        self.iconName = iconName
        self.sequence = sequence
        self.colorHex = colorHex
        self.showsKeyboardOnce = showsKeyboardOnce
        self.abbreviation = abbreviation
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, iconName, sequence, colorHex, showsKeyboardOnce, abbreviation
        /// The whole sequence, when older builds cannot read it.
        case macro
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        label = try container.decode(String.self, forKey: .label)
        iconName = try container.decodeIfPresent(String.self, forKey: .iconName)
        sequence = try (try? container.decodeIfPresent([SequenceStep].self, forKey: .macro))
            ?? container.decode([SequenceStep].self, forKey: .sequence)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        showsKeyboardOnce = try container.decodeIfPresent(Bool.self, forKey: .showsKeyboardOnce) ?? false
        abbreviation = try container.decodeIfPresent(String.self, forKey: .abbreviation)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(label, forKey: .label)
        try container.encodeIfPresent(iconName, forKey: .iconName)
        let basic = SequenceStep.forOlderBuilds(sequence)
        try container.encode(basic, forKey: .sequence)
        if basic != sequence { try container.encode(sequence, forKey: .macro) }
        try container.encodeIfPresent(colorHex, forKey: .colorHex)
        try container.encode(showsKeyboardOnce, forKey: .showsKeyboardOnce)
        try container.encodeIfPresent(abbreviation, forKey: .abbreviation)
    }

    /// The icon, unless this OS lacks the symbol: a key synced from a newer one shows its label.
    var availableIconName: String? {
        iconName.flatMap { UIImage(systemName: $0) == nil ? nil : $0 }
    }

    /// Human-readable summary of the sequence (e.g. "Ctrl+B -> Return")
    var sequenceSummary: String {
        Self.summary(of: sequence, showsKeyboardOnce: showsKeyboardOnce)
    }

    static func summary(of steps: [SequenceStep], showsKeyboardOnce: Bool) -> String {
        var parts = steps.map(\.displayText)
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        if showsKeyboardOnce {
            parts.append(String(localized: "Show Keyboard",
                                comment: "Custom key summary step: the keyboard opens for one key"))
        }
        #endif
        return parts.joined(separator: " \u{2192} ")
    }
}

extension CustomKey {
    /// If this key is a single plain character with no baked-in modifiers, return it.
    /// Used to route simple custom keys through the normal modifier-aware key path
    /// so that toolbar modifiers (Ctrl, Alt, etc.) are applied.
    var plainCharacter: Character? {
        guard sequence.count == 1 else { return nil }
        switch sequence[0] {
        case .text(let s):
            return s.count == 1 ? s.first : nil
        case .keyCombo(let combo):
            guard combo.modifiers.isEmpty else { return nil }
            switch combo.key {
            case .letter(let c), .digit(let c), .symbol(let c):
                return c
            case .special:
                return nil
            }
        default:
            return nil
        }
    }

    /// Base sequence of a lone special key with no baked-in modifiers, so
    /// toolbar modifiers can be applied to it (e.g. Ctrl+Page Up).
    var plainSpecialKeyInput: String? {
        guard sequence.count == 1, case .keyCombo(let combo) = sequence[0],
              combo.modifiers.isEmpty, case .special(let key) = combo.key else { return nil }
        return combo.key.input
    }
}

// MARK: - Step names

extension SequenceStep {
    @MainActor
    var displayText: String {
        switch self {
        case .text(let text), .paste(let text): return "\"\(text.replacingOccurrences(of: "\n", with: "\u{23CE}"))\""
        case .keyCombo(let combo): return combo.displayText
        case .insert(let variable): return variable.displayName
        case .ask(let question):
            return String(localized: "Ask: \(question.prompt)", comment: "Macro step: asks for a value by this name")
        case .wait(let milliseconds):
            return String(localized: "Wait \(Self.seconds(milliseconds))", comment: "Macro step: a pause of this long")
        case .run(let id):
            return KeyboardToolbarManager.shared.customKey(for: id)?.label
                ?? String(localized: "Missing Custom Key", comment: "Swipe gesture binding: referenced custom key was deleted")
        case .repeated(let step, let times): return "\(step.displayText) \u{00D7}\(times)"
        }
    }

    /// The step under any repeat count.
    var unrepeated: SequenceStep {
        if case .repeated(let step, _) = self { return step.unrepeated }
        return self
    }

    var times: Int {
        if case .repeated(_, let times) = self { return times }
        return 1
    }

    func repeated(_ times: Int) -> SequenceStep {
        times > 1 ? .repeated(unrepeated, times: times) : unrepeated
    }

    static func seconds(_ milliseconds: Int) -> String {
        Measurement(value: Double(milliseconds) / 1000, unit: UnitDuration.seconds)
            .formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0...2))))
    }
}

extension SequenceStep.Variable {
    var displayName: String {
        switch self {
        case .clipboard: String(localized: "Clipboard", comment: "Macro step: pastes the clipboard")
        case .date: String(localized: "Date", comment: "Macro step: types today's date")
        case .time: String(localized: "Time", comment: "Macro step: types the time")
        case .timestamp: String(localized: "Timestamp", comment: "Macro step: types the date and time for a file name")
        case .unixTime: String(localized: "Unix Time", comment: "Macro step: types seconds since 1970")
        case .uuid: String(localized: "UUID", comment: "Macro step: types a new random identifier")
        }
    }
}
