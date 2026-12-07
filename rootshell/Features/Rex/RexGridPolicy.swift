//
//  RexGridPolicy.swift
//  rootshell
//
//  Where a Rex pane's grid goes when its block's stream declares one. A
//  stream is written for the grid it last declared, so the pane follows the
//  stream: ownership news on the control connection is not ordered with
//  the stream's own resizes, and acting on it parses output at the wrong grid.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum RexGridPolicy {
    typealias Grid = (cols: Int, rows: Int)

    struct Decision: Equatable {
        /// The grid the pane is laid out at, or nil for its own.
        let pinned: Grid?
        /// Held output can go now rather than once the parser confirms.
        let releaseNow: Bool

        static func == (lhs: Decision, rhs: Decision) -> Bool {
            lhs.pinned?.cols == rhs.pinned?.cols && lhs.pinned?.rows == rhs.pinned?.rows
                && lhs.releaseNow == rhs.releaseNow
        }
    }

    /// `own` is the pane's grid when nothing pins it; `surface` is the grid
    /// its parser is at now. `ownedHere` says the stream sized the block for
    /// this client (a resize message naming it as owner); a snapshot names
    /// no one.
    static func decide(stream: Grid, own: Grid?, surface: Grid?, ownedHere: Bool) -> Decision {
        func same(_ grid: Grid?) -> Bool { grid.map { $0.cols == stream.cols && $0.rows == stream.rows } ?? false }
        if same(surface) {
            return Decision(pinned: same(own) ? nil : (ownedHere ? nil : stream), releaseNow: true)
        }
        if same(own) {
            // The pane is on its way back to its own grid: wait for the parser.
            return Decision(pinned: nil, releaseNow: false)
        }
        if ownedHere {
            // A size this client has since left: the server follows with the
            // newer one, and waiting here would stall the pane's own resizes.
            return Decision(pinned: nil, releaseNow: true)
        }
        return Decision(pinned: stream, releaseNow: false)
    }
}
