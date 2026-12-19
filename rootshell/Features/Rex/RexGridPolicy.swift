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

import CoreGraphics
import Foundation

/// Terminal resize calls can run out of order on the server. Allow one
/// outstanding call per block and keep only the newest layout behind it.
nonisolated struct RexResizeQueue {
    typealias Resize = RexTerminalMethod.Resize

    private var lastSent: Resize?
    private var inFlight = false
    private var pending: Resize?

    mutating func enqueue(_ size: Resize) -> Resize? {
        if inFlight {
            pending = size
            return nil
        }
        guard lastSent != size else { return nil }
        lastSent = size
        inFlight = true
        return size
    }

    mutating func completed(success: Bool) -> Resize? {
        inFlight = false
        if !success { lastSent = nil }
        guard let pending else { return nil }
        self.pending = nil
        return enqueue(pending)
    }
}

nonisolated enum RexGridPolicy {
    /// Reserve the card header, terminal padding and the viewer's toolbar row.
    static func simulatorFrame(aspect: Double, bounds: CGRect, chrome: CGSize, rowHeight: CGFloat,
                               header: CGFloat, minimum: CGSize) -> CGRect? {
        let overhead = chrome.height + header + rowHeight
        let width = max(minimum.width, bounds.width * 0.6) - chrome.width
        let height = max(minimum.height, bounds.height * 0.9) - overhead
        guard aspect.isFinite, aspect > 0, rowHeight > 0, width > 0, height > 0,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let w = min(bounds.width, max(minimum.width, ceil(min(width, height * aspect) + chrome.width)))
        let h = min(bounds.height, max(minimum.height, ceil(min(height, width / aspect) + overhead)))
        return CGRect(x: max(bounds.minX, floor(bounds.maxX - bounds.width * 0.02 - w)),
                      y: max(bounds.minY, floor(bounds.midY - h / 2)), width: w, height: h)
    }

    typealias Grid = (cols: Int, rows: Int)

    /// While pinned, the surface can be smaller than its slot. Only the
    /// pane's normal font tells us how many cells it can actually use.
    static func gridWhilePinned(
        slot: CGSize, chrome: CGSize, cellPixels: CGSize, scale: CGFloat, fittingFont: Bool
    ) -> Grid? {
        guard !fittingFont, scale > 0, cellPixels.width > 0, cellPixels.height > 0,
              slot.width > chrome.width, slot.height > chrome.height else { return nil }
        return (
            HerdrGeometry.cellBudget(extent: slot.width, chrome: chrome.width, cell: cellPixels.width / scale),
            HerdrGeometry.cellBudget(extent: slot.height, chrome: chrome.height, cell: cellPixels.height / scale)
        )
    }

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
