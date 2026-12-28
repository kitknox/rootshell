//
//  FileManagerShortcut.swift
//  rootshell
//
//  The file manager's hardware-keyboard map. Key commands, the hint bar, the
//  shortcut sheet, tooltips and menu glyphs are all generated from this table.
//

import UIKit

enum FileManagerCommand: CaseIterable {
    case moveCursor
    case movePage
    case moveToEdge
    case extendSelection
    case toggleSelection
    case selectAll
    case open
    case enterFolder
    case openInTerminal
    case parent
    case back
    case forward
    case switchPane
    case goToPath
    case connect
    case refresh
    case toggleHidden
    case edit
    case editExternal
    case quickLook
    case copyToOther
    case moveToOther
    case copyToClipboard
    case paste
    case rename
    case newFolder
    case delete
    case info
    case focusQueue
    case retryJob
    case cancelJob
    case cancelAllJobs
    case showShortcuts
    case close
}

struct FileManagerShortcut {
    enum Group: CaseIterable {
        case navigate
        case select
        case transfer
        case manage
        case view
        case queue

        var title: String {
            switch self {
            case .navigate: String(localized: "Navigate", comment: "File manager shortcut group")
            case .select: String(localized: "Select", comment: "File manager shortcut group")
            case .transfer: String(localized: "Transfer", comment: "File manager shortcut group")
            case .manage: String(localized: "Manage", comment: "File manager shortcut group")
            case .view: String(localized: "View", comment: "File manager shortcut group: locations and what is shown")
            case .queue: String(localized: "Transfer Queue", comment: "File manager shortcut group")
            }
        }
    }

    /// One way to press the shortcut.
    struct Chord {
        let input: String
        let modifiers: UIKeyModifierFlags

        var glyph: String { keycaps.joined() }

        /// The modifiers in menu order, then the key.
        var keycaps: [String] {
            var caps: [String] = []
            if modifiers.contains(.control) { caps.append("⌃") }
            if modifiers.contains(.alternate) { caps.append("⌥") }
            if modifiers.contains(.shift) { caps.append("⇧") }
            if modifiers.contains(.command) { caps.append("⌘") }
            return caps + [Self.keyGlyph(input)]
        }

        /// Rows an arrow, Page or Home/End chord moves the cursor; the list clamps it.
        func cursorDelta(pageRows: Int) -> Int {
            let distance = switch input {
            case UIKeyCommand.inputPageUp, UIKeyCommand.inputPageDown: pageRows
            case UIKeyCommand.inputHome, UIKeyCommand.inputEnd: Self.toEdge
            default: modifiers.contains(.alternate) ? Self.toEdge : 1
            }
            let isUpward = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputPageUp, UIKeyCommand.inputHome].contains(input)
            return isUpward ? -distance : distance
        }

        /// Past either end of any listing, without overflowing when added to an index.
        static let toEdge = Int.max / 2

        private static func keyGlyph(_ input: String) -> String {
            switch input {
            case UIKeyCommand.inputUpArrow: "↑"
            case UIKeyCommand.inputDownArrow: "↓"
            case UIKeyCommand.inputLeftArrow: "←"
            case UIKeyCommand.inputRightArrow: "→"
            case UIKeyCommand.inputPageUp: "⇞"
            case UIKeyCommand.inputPageDown: "⇟"
            case UIKeyCommand.inputHome: "↖"
            case UIKeyCommand.inputEnd: "↘"
            case UIKeyCommand.inputEscape: "esc"
            case UIKeyCommand.inputDelete: "⌫"
            case UIKeyCommand.f2: "F2"
            case UIKeyCommand.f4: "F4"
            case UIKeyCommand.f5: "F5"
            case UIKeyCommand.f6: "F6"
            case "\r": "↩\u{FE0E}" // text style, not the emoji
            case "\t": "⇥"
            case " ": "Space"
            default: input.uppercased()
            }
        }
    }

    let command: FileManagerCommand
    let title: String
    let group: Group
    let chords: [Chord]
    /// Shown as one badge (e.g. "↑↓") instead of the chord glyphs.
    var displayOverride: String?
    /// Keycaps for the shortcut sheet when the chords share a key (e.g. ⇧ with ↑ or ↓).
    var keycapOverride: [[String]]?
    /// A shorter badge for the hint bar.
    var hintOverride: String?
    /// Arrows, Tab, Return, Escape, ⌘A, ⌘C and ⌘V are handled by the filter field itself;
    /// everything else becomes a key command.
    var isFieldHandled = false

    var glyph: String {
        displayOverride ?? chords.map(\.glyph).joined(separator: " / ")
    }

    /// One list of keycaps per way to press the shortcut.
    var keycaps: [[String]] { keycapOverride ?? chords.map(\.keycaps) }

    var hintGlyph: String { hintOverride ?? glyph }

    /// "Copy to Other Pane (F5)" for tooltips.
    var helpText: String { "\(title) (\(glyph))" }

    static func shortcut(for command: FileManagerCommand) -> FileManagerShortcut {
        all.first { $0.command == command }!
    }

    static let all: [FileManagerShortcut] = [
        .init(command: .moveCursor, title: String(localized: "Move", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: UIKeyCommand.inputUpArrow, modifiers: []), Chord(input: UIKeyCommand.inputDownArrow, modifiers: [])],
              displayOverride: "↑↓", keycapOverride: [["↑", "↓"]], isFieldHandled: true),
        .init(command: .movePage, title: String(localized: "Move by Page", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: UIKeyCommand.inputPageUp, modifiers: []), Chord(input: UIKeyCommand.inputPageDown, modifiers: [])],
              displayOverride: "⇞⇟", keycapOverride: [["PgUp", "PgDn"]]),
        .init(command: .moveToEdge, title: String(localized: "First or Last Item", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: UIKeyCommand.inputHome, modifiers: []), Chord(input: UIKeyCommand.inputEnd, modifiers: []),
                       Chord(input: UIKeyCommand.inputUpArrow, modifiers: .alternate), Chord(input: UIKeyCommand.inputDownArrow, modifiers: .alternate)],
              displayOverride: "⌥↑↓ / ↖↘", keycapOverride: [["⌥", "↑", "↓"], ["Home", "End"]]),
        .init(command: .enterFolder, title: String(localized: "Open Folder", comment: "File manager shortcut: go into the folder under the cursor"), group: .navigate,
              chords: [Chord(input: UIKeyCommand.inputRightArrow, modifiers: [])], isFieldHandled: true),
        .init(command: .open, title: String(localized: "Open", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: "\r", modifiers: [])], isFieldHandled: true),
        .init(command: .parent, title: String(localized: "Enclosing Folder", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: UIKeyCommand.inputLeftArrow, modifiers: [])], isFieldHandled: true),
        .init(command: .switchPane, title: String(localized: "Other Pane", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: "\t", modifiers: []), Chord(input: "\t", modifiers: .shift)],
              hintOverride: "⇥", isFieldHandled: true),
        .init(command: .back, title: String(localized: "Back", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: "[", modifiers: .command)]),
        .init(command: .forward, title: String(localized: "Forward", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: "]", modifiers: .command)]),
        .init(command: .goToPath, title: String(localized: "Go to Folder", comment: "File manager shortcut"), group: .navigate,
              chords: [Chord(input: "g", modifiers: .command)]),
        .init(command: .connect, title: String(localized: "Connect", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: "o", modifiers: .command)]),
        .init(command: .refresh, title: String(localized: "Refresh", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: "r", modifiers: .command)]),
        .init(command: .toggleHidden, title: String(localized: "Show Hidden Files", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: ".", modifiers: [.command, .shift])]),
        .init(command: .openInTerminal, title: String(localized: "Open in Terminal", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: "\r", modifiers: .command)]),

        .init(command: .extendSelection, title: String(localized: "Extend Selection", comment: "File manager shortcut"), group: .select,
              chords: [Chord(input: UIKeyCommand.inputUpArrow, modifiers: .shift), Chord(input: UIKeyCommand.inputDownArrow, modifiers: .shift),
                       Chord(input: UIKeyCommand.inputPageUp, modifiers: .shift), Chord(input: UIKeyCommand.inputPageDown, modifiers: .shift),
                       Chord(input: UIKeyCommand.inputHome, modifiers: .shift), Chord(input: UIKeyCommand.inputEnd, modifiers: .shift),
                       Chord(input: UIKeyCommand.inputUpArrow, modifiers: [.shift, .alternate]),
                       Chord(input: UIKeyCommand.inputDownArrow, modifiers: [.shift, .alternate])],
              displayOverride: "⇧↑↓", keycapOverride: [["⇧", "↑", "↓"]]),
        .init(command: .toggleSelection, title: String(localized: "Select", comment: "File manager shortcut"), group: .select,
              chords: [Chord(input: " ", modifiers: [])], isFieldHandled: true),
        .init(command: .selectAll, title: String(localized: "Select All", comment: "File manager shortcut"), group: .select,
              chords: [Chord(input: "a", modifiers: .command)], isFieldHandled: true),
        .init(command: .edit, title: String(localized: "Edit", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: UIKeyCommand.f4, modifiers: []), Chord(input: "e", modifiers: .command)]),
        .init(command: .editExternal, title: String(localized: "Edit in External Editor", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: "e", modifiers: [.command, .alternate])]),
        .init(command: .quickLook, title: String(localized: "Quick Look", comment: "File manager shortcut"), group: .select,
              chords: [Chord(input: "y", modifiers: .command)]),

        .init(command: .copyToOther, title: String(localized: "Copy to Other Pane", comment: "File manager shortcut"), group: .transfer,
              chords: [Chord(input: UIKeyCommand.f5, modifiers: []), Chord(input: "c", modifiers: [.command, .alternate])]),
        .init(command: .moveToOther, title: String(localized: "Move to Other Pane", comment: "File manager shortcut"), group: .transfer,
              chords: [Chord(input: UIKeyCommand.f6, modifiers: []), Chord(input: "x", modifiers: [.command, .alternate])]),
        .init(command: .copyToClipboard, title: String(localized: "Copy to Clipboard", comment: "File manager shortcut: put files on the system clipboard"), group: .transfer,
              chords: [Chord(input: "c", modifiers: .command)], isFieldHandled: true),
        .init(command: .paste, title: String(localized: "Paste", comment: "File manager shortcut: upload files from the clipboard"), group: .transfer,
              chords: [Chord(input: "v", modifiers: .command)], isFieldHandled: true),

        .init(command: .rename, title: String(localized: "Rename", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: UIKeyCommand.f2, modifiers: []), Chord(input: "r", modifiers: [.command, .alternate])]),
        .init(command: .newFolder, title: String(localized: "New Folder", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: "n", modifiers: [.command, .shift])]),
        .init(command: .delete, title: String(localized: "Delete", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: UIKeyCommand.inputDelete, modifiers: .command)]),
        .init(command: .info, title: String(localized: "Get Info", comment: "File manager shortcut"), group: .manage,
              chords: [Chord(input: "i", modifiers: [.command, .alternate])]),

        .init(command: .focusQueue, title: String(localized: "Focus Queue", comment: "File manager shortcut"), group: .queue,
              chords: [Chord(input: "j", modifiers: .command)]),
        .init(command: .retryJob, title: String(localized: "Retry", comment: "File manager: retry a transfer"), group: .queue,
              chords: [Chord(input: "\r", modifiers: [])], isFieldHandled: true),
        .init(command: .cancelJob, title: String(localized: "Cancel Transfer", comment: "File manager shortcut"), group: .queue,
              chords: [Chord(input: UIKeyCommand.inputDelete, modifiers: [])], isFieldHandled: true),
        .init(command: .cancelAllJobs, title: String(localized: "Cancel All", comment: "File manager shortcut"), group: .queue,
              chords: [Chord(input: UIKeyCommand.inputDelete, modifiers: .command)], isFieldHandled: true),

        .init(command: .showShortcuts, title: String(localized: "All Shortcuts", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: "/", modifiers: .command)]),
        .init(command: .close, title: String(localized: "Close", comment: "File manager shortcut"), group: .view,
              chords: [Chord(input: UIKeyCommand.inputEscape, modifiers: [])], isFieldHandled: true),
    ]

    /// Key commands for a focused pane; queue-only rows are wired by the queue list.
    static func paneCommands(handler: @escaping (FileManagerCommand, Chord) -> Void) -> [SidebarSearchExtraCommand] {
        all.filter { !$0.isFieldHandled && $0.group != .queue || $0.command == .focusQueue }
            .flatMap { shortcut in
                shortcut.chords.map { chord in
                    SidebarSearchExtraCommand(
                        input: chord.input, modifiers: chord.modifiers, title: shortcut.title, isQuickLook: shortcut.command == .quickLook
                    ) {
                        handler(shortcut.command, chord)
                    }
                }
            }
    }

    /// Hints for the bar under the panes, most relevant first.
    static func hints(hasSelection: Bool, queueFocused: Bool) -> [FileManagerShortcut] {
        let commands: [FileManagerCommand]
        if queueFocused {
            commands = [.moveCursor, .retryJob, .cancelJob, .cancelAllJobs, .close]
        } else if hasSelection {
            commands = [.copyToOther, .moveToOther, .delete, .rename, .toggleSelection]
        } else {
            commands = [.moveCursor, .parent, .enterFolder, .open, .switchPane, .toggleSelection, .connect]
        }
        return commands.map { shortcut(for: $0) }
    }
}
