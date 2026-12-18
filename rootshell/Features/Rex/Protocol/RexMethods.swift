//
//  RexMethods.swift
//  rootshell
//
//  Arguments and results of the Rex methods this client calls.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// The blocks a call creates and how they are arranged.
nonisolated struct RexNewLayout: Encodable, Sendable {
    struct Block: Encodable, Sendable {
        struct Options: Encodable, Sendable {
            var cwd: String?
            var shell: String?
            var command: [String]?
        }
        var flavor = "com.superlogical.terminal.shell"
        var options: Options?
    }
    var block: Block

    /// One terminal running the user's shell.
    static func shell(cwd: String?) -> RexNewLayout {
        RexNewLayout(block: Block(options: cwd.map { Block.Options(cwd: $0) }))
    }

    /// No shell startup files. If the connection drops before cleanup,
    /// the temporary process exits on its own.
    static let temporaryAnchor = RexNewLayout(block: Block(
        options: .init(shell: "none", command: ["sleep", "60"])))
}

nonisolated struct RexSessionRef: Encodable, Sendable {
    let sessionId: String
}

nonisolated struct RexSessionListResult: Decodable, Sendable {
    let sessions: [RexSessionSummary]?
}

nonisolated struct RexSessionCreate: Encodable, Sendable {
    struct Window: Encodable, Sendable {
        var windowLabel: String?
        var layout: RexNewLayout
    }
    var label: String?
    var initialWindows: [Window]
}

nonisolated struct RexSessionCreated: Decodable, Sendable {
    let sessionId: String
}

nonisolated struct RexMoveSession: Encodable, Equatable, Sendable {
    let sessionId: String
    let beforeSessionId: String?
}

nonisolated struct RexTransferWindow: Encodable, Sendable {
    let sessionId: String
    let windowId: String
    let toSessionId: String
    var focus = true
}

nonisolated struct RexSetSessionLabel: Encodable, Sendable {
    let sessionId: String
    /// Empty restores the label the server chose.
    let label: String
}

nonisolated struct RexSessionDestroy: Encodable, Sendable {
    let sessionId: String
    /// A person closed it: the server keeps it briefly for an undo.
    var undoable = true
}

/// What `client.undo_close` brought back, and where.
nonisolated struct RexUndoCloseResult: Decodable, Sendable {
    let sessionId: String?
    let windowId: String?
    let blockId: String?
}

nonisolated struct RexServerVersion: Decodable, Sendable {
    let rexVersion: String
}

nonisolated struct RexNewWindow: Encodable, Sendable {
    let sessionId: String
    var layout: RexNewLayout
    var focus = true
}

nonisolated struct RexNewWindowResult: Decodable, Sendable {
    let windowId: String?
    let blockIds: [String]?
}

extension RexControlChannel {
    /// Rex requires a block to create a window. Move the original PTY
    /// beside a short-lived anchor, then remove only that anchor from the
    /// layout, even if the server refused the move.
    func movePaneToNewWindow(_ block: String, from source: String, in view: RexSessionView) async throws -> String {
        guard view.movableLayer(for: block, in: source) != nil else {
            throw RexActionFailure.refused(String(localized: "The pane layout changed."))
        }
        let session = view.sessionId
        let made = try await request("session.new_window",
            RexNewWindow(sessionId: session, layout: .temporaryAnchor, focus: false),
            as: RexNewWindowResult.self).value
        // Never clean up an ambiguous ID or one that was already live.
        guard let ids = made.blockIds, ids.count == 1, let anchor = ids.first, !anchor.isEmpty,
              !view.windows.contains(where: { $0.blocks.contains { $0.blockId == anchor } })
        else { throw RexError.malformed("session.new_window") }

        let close = RexCloseBlock(sessionId: session, blockId: anchor, undoable: false)
        let window: String
        do {
            guard let id = made.windowId, !id.isEmpty, !view.windows.contains(where: { $0.windowId == id })
            else { throw RexError.malformed("session.new_window") }
            window = id
            if let next = view.windowID(after: source) {
                _ = try await request("session.move_window",
                    RexMoveWindow(sessionId: session, windowId: window, beforeWindowId: next),
                    as: RexEmptyPayload.self)
            }
            _ = try await request("session.move_block",
                RexMoveBlock(sessionId: session, blockId: block, anchorBlockId: anchor,
                             direction: "horizontal", side: "after"), as: RexEmptyPayload.self)
        } catch {
            _ = try? await request("block.close", close, as: RexEmptyPayload.self)
            throw error
        }
        _ = try await request("block.close", close, as: RexEmptyPayload.self)
        return window
    }
}

nonisolated struct RexNewSplit: Encodable, Sendable {
    let sessionId: String
    /// The block whose space is divided.
    let anchorId: String
    /// `horizontal` puts the two side by side.
    let direction: String
    /// `before` is left or top.
    let side: String
    var layout: RexNewLayout
    var focus = true
}

nonisolated struct RexBlockRef: Encodable, Sendable {
    let sessionId: String
    let blockId: String
}

nonisolated struct RexWindowRef: Encodable, Sendable {
    let sessionId: String
    let windowId: String
}

nonisolated struct RexCloseBlock: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    /// A person closed it: the server keeps it briefly for an undo.
    var undoable = true
}

nonisolated struct RexCloseWindow: Encodable, Sendable {
    let sessionId: String
    let windowId: String
    var undoable = true
}

nonisolated struct RexResizePane: Encodable, Sendable {
    let sessionId: String
    let direction: String
    let beforeBlockId: String
    let afterBlockId: String
    let ratio: Double
}

nonisolated struct RexSwapBlocks: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    let otherBlockId: String
}

nonisolated struct RexMoveBlock: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    let anchorBlockId: String
    let direction: String
    let side: String
}

nonisolated struct RexMoveWindow: Encodable, Sendable {
    let sessionId: String
    let windowId: String
    /// Nil moves the window to the end.
    var beforeWindowId: String?
}

nonisolated struct RexSetBlockLabel: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    let label: String
}

nonisolated struct RexSetWindowLabel: Encodable, Sendable {
    let sessionId: String
    let windowId: String
    /// Empty restores the default label.
    let label: String
}

nonisolated struct RexZoomBlock: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    var zoom: Bool?
}

nonisolated struct RexOwnBlock: Encodable, Sendable {
    let sessionId: String
    let blockIds: [String]
    /// `take` owns the blocks now; `request` only those nobody owns.
    let mode: String
}

nonisolated struct RexDataConnect: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    var dataRefId = Rex.terminalDataRef
    var subprotocol = Rex.terminalSubprotocol
}

nonisolated struct RexClientKey: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    let key: RexKey
    /// The keys pressed before `key` when it ends a sequence.
    var prefix: [String]?
}

nonisolated struct RexBlockEventCall: Encodable, Sendable {
    struct Event: Encodable, Sendable {
        struct Payload: Encodable, Sendable {
            var text: String?
            var action: String?
        }
        let type: String
        let payload: Payload
    }
    let sessionId: String
    let blockId: String
    let event: Event

    static func paste(_ text: String, sessionId: String, blockId: String) -> RexBlockEventCall {
        RexBlockEventCall(sessionId: sessionId, blockId: blockId, event: Event(type: "paste", payload: .init(text: text)))
    }

    static func focus(_ focused: Bool, sessionId: String, blockId: String) -> RexBlockEventCall {
        RexBlockEventCall(
            sessionId: sessionId,
            blockId: blockId,
            event: Event(type: "focus", payload: .init(action: focused ? "in" : "out"))
        )
    }
}

/// A call to a method a block's creator provides, such as a terminal's
/// `write`: the block is named beside the method's own arguments.
nonisolated struct RexBlockCall<Args: Encodable & Sendable>: Encodable, Sendable {
    let sessionId: String
    let blockId: String
    let args: Args
}

nonisolated enum RexTerminalMethod {
    static let write = Rex.terminalCreator + ".write"
    static let resize = Rex.terminalCreator + ".resize"
    static let setTheme = Rex.terminalCreator + ".set_theme"
    static let process = Rex.terminalCreator + ".process"
    static let programStatus = Rex.terminalCreator + ".program_status"
    static let downloadBegin = Rex.terminalCreator + ".download_begin"

    struct Write: Encodable, Sendable {
        let data: String
    }

    struct Resize: Encodable, Equatable, Sendable {
        let columns: Int
        let rows: Int
        var cellWidthPx: Int?
        var cellHeightPx: Int?
    }

    /// The default colors a terminal answers its programs' color queries
    /// with, and whether they make a light or a dark screen.
    struct SetTheme: Encodable, Equatable, Sendable {
        typealias RGB = (r: UInt8, g: UInt8, b: UInt8)

        let foreground: String
        let background: String
        let cursor: String
        /// Changes to the 256-color palette, each `index=#RRGGBB`.
        let palette: [String]
        let scheme: String

        /// `palette` holds colors in index order. The sixteen named colors
        /// always go; the rest only where they differ from the standard
        /// 256-color table, which every terminal starts with.
        init(foreground: RGB, background: RGB, cursor: RGB, palette: [RGB], isLight: Bool) {
            self.foreground = Self.hex(foreground)
            self.background = Self.hex(background)
            self.cursor = Self.hex(cursor)
            self.palette = palette.prefix(256).enumerated().compactMap { index, color in
                if let standard = Self.standardColor(index), standard == color { return nil }
                return "\(index)=\(Self.hex(color))"
            }
            self.scheme = isLight ? "light" : "dark"
        }

        static func hex(_ color: RGB) -> String {
            String(format: "#%02x%02x%02x", color.r, color.g, color.b)
        }

        /// The standard color of a palette index past the sixteen named
        /// ones: the 6x6x6 cube, then the gray ramp.
        static func standardColor(_ index: Int) -> RGB? {
            switch index {
            case 16...231:
                let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
                let cube = index - 16
                return (levels[cube / 36], levels[(cube / 6) % 6], levels[cube % 6])
            case 232...255:
                let gray = UInt8(8 + 10 * (index - 232))
                return (gray, gray, gray)
            default:
                return nil
            }
        }
    }
}

/// What a terminal block reports when its foreground program changes.
nonisolated struct RexProcessChanged: Decodable, Sendable {
    struct Process: Decodable, Sendable {
        let pid: Int
        let name: String
        let path: String?
        let argv0: String?
        let script: String?
        let cwd: String?
    }
    let foreground: Process?
    /// The foreground process's parents, nearest first.
    let ancestors: [RexProcessID]?

    /// The foreground process and every process above it.
    var foregroundChain: Set<Int> {
        Set([foreground?.pid].compactMap { $0 } + (ancestors ?? []).map(\.pid))
    }
}

/// What a terminal block answers about its processes.
nonisolated struct RexProcessResult: Decodable, Sendable {
    /// The process the terminal started, usually a shell.
    let child: RexProcessChanged.Process?
    let foreground: RexProcessChanged.Process?
    let ancestors: [RexProcessID]?

    var foregroundChain: Set<Int> {
        RexProcessChanged(foreground: foreground, ancestors: ancestors).foregroundChain
    }

    /// Where the block's work is happening: the foreground program's
    /// directory, else its shell's.
    var workingDirectory: String? {
        [foreground?.cwd, child?.cwd].compactMap { $0 }.first { $0.hasPrefix("/") }
    }
}

nonisolated struct RexTitleChanged: Decodable, Sendable {
    let title: String
}

/// One OSC 7501 record a terminal block holds, as the server keeps it.
nonisolated struct RexProgramStatusRecord: Decodable, Sendable {
    /// Missing for the root record, which holds reports that give no id.
    let id: String?
    let state: String
    let kind: String?
    let progress: Int?
    let app: String?
    /// `app`, else the nearest parent record's.
    let effectiveApp: String?
    let title: String?
    let msg: String?
    /// The foreground process when the report arrived.
    let owner: RexProcessID?

    /// Unfinished work whose reporting process is neither in the
    /// foreground nor above it was left behind by a program that quit or
    /// went to the background. Finished results stay.
    func isOrphaned(foreground: Set<Int>) -> Bool {
        guard let owner, !foreground.isEmpty, state != "done", state != "error" else { return false }
        return !foreground.contains(owner.pid)
    }
}

nonisolated struct RexProcessID: Decodable, Sendable {
    let pid: Int
}

nonisolated struct RexProgramStatusResult: Decodable, Sendable {
    let records: [RexProgramStatusRecord]
}

/// A report created or replaced one record.
nonisolated struct RexProgramStatusChanged: Decodable, Sendable {
    /// Empty for the root record.
    let id: String
    let record: RexProgramStatusRecord
}

/// The server dropped records: a clear, a new prompt, the reporting
/// program leaving the foreground, an exit or a reset.
nonisolated struct RexProgramStatusRemoved: Decodable, Sendable {
    /// Exact ids, not prefixes; the root record is the empty string.
    let ids: [String]
}
