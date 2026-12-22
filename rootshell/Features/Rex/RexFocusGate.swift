//
//  RexFocusGate.swift
//  rootshell
//
//  Whether a session view's focused pane is news, or older than a move this
//  client made. A window has one focused pane for every client, and events
//  do not say who moved it, but a move's answer carries the revision it
//  made: a view from before that still shows the pane the user left.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct RexFocusGate {
    /// Revisions count one session's changes, and a window can move to another.
    struct Window: Hashable, Sendable {
        let sessionID: String
        let windowID: String
    }

    struct Move: Equatable, Sendable {
        let window: Window
        let blockID: String
        /// Focusing a pane also activates its window, so the last one counts.
        fileprivate let order: UInt64
    }

    /// The server runs one connection's moves in order, so an answer to the
    /// latest settles those before it.
    private struct Entry {
        var move: Move
        var isAnswered = false
        var revision = 0
    }

    private var entries: [Window: Entry] = [:]
    private var serial: UInt64 = 0
    /// Moves the server never answered, for the next connection.
    private var held: [Window: Move] = [:]

    mutating func noteSent(_ window: Window, blockID: String) -> Move {
        held[window] = nil
        let move = nextMove(window, blockID: blockID)
        entries[window] = Entry(move: move, revision: entries[window]?.revision ?? 0)
        return move
    }

    /// `revision` is nil when the move failed: the server's focus stands.
    mutating func noteAnswered(_ move: Move, revision: Int?) {
        guard var entry = entries[move.window] else { return }
        if entry.move == move { entry.isAnswered = true }
        entry.revision = max(entry.revision, revision ?? 0)
        entries[move.window] = entry
    }

    /// A pane chosen while there is no connection to report it on.
    mutating func hold(_ window: Window, blockID: String) {
        held[window] = nextMove(window, blockID: blockID)
    }

    /// The moves to report now that there is a connection again, oldest first.
    mutating func takeHeld() -> [Move] {
        defer { held.removeAll() }
        return held.values.sorted { $0.order < $1.order }
    }

    mutating func discardHeld() {
        held.removeAll()
    }

    func follows(_ window: Window, revision: Int) -> Bool {
        guard held[window] == nil else { return false }
        guard let entry = entries[window] else { return true }
        return entry.isAnswered && revision >= entry.revision
    }

    mutating func connectionClosed() {
        for (window, entry) in entries where !entry.isAnswered { held[window] = entry.move }
        entries.removeAll()
    }

    mutating func remove(_ window: Window) {
        entries[window] = nil
        held[window] = nil
    }

    private mutating func nextMove(_ window: Window, blockID: String) -> Move {
        serial &+= 1
        return Move(window: window, blockID: blockID, order: serial)
    }
}
