//
//  GhosttySnapshotRestore.swift
//  rootshell
//
//  A terminal sent in Ghostty's binary snapshot format, on its way into a
//  surface (`ghostty_snapshot_restore_*`). The stream's bytes are fed in as
//  they arrive; the restore says when the screen can be shown and where the
//  snapshot ends. Nothing here knows how a snapshot is laid out.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import GhosttyKit

/// Used from one place at a time: the stream that feeds it, and the surface
/// calls that stream waits on.
nonisolated final class GhosttySnapshotRestore: @unchecked Sendable {
    enum State: Sendable {
        /// More bytes are needed.
        case more
        /// The screen is decoded: `apply` shows it, `discard` gives it up.
        case ready
        /// The snapshot ended. `Status.trailing` is what followed it.
        case finished
        /// The bytes are not framed as a snapshot.
        case failed
    }

    struct Status: Sendable {
        let state: State
        /// The snapshot's grid, from `ready` on.
        let cols: Int
        let rows: Int
        /// What the stream carried after the snapshot, once it finished.
        let trailing: Data
    }

    enum Applied: Sendable {
        case applied
        /// The surface is at another grid, and it was not forced.
        case gridDiffers
        /// This surface can't take a snapshot.
        case refused
    }

    private let handle: ghostty_snapshot_restore_t

    /// `surface` is the one the snapshot is meant for, if the pane has one
    /// yet: its image storage limit decides which of the snapshot's images
    /// are kept. The caller keeps it alive for the call (`ghosttyAPIQueue`).
    init?(for surface: ghostty_surface_t?) {
        guard let handle = ghostty_snapshot_restore_new(surface) else { return nil }
        self.handle = handle
    }

    deinit {
        ghostty_snapshot_restore_free(handle)
    }

    /// Takes the next bytes of the stream. `surface` is the one the snapshot
    /// was applied to, which then gets the scrollback and images as they
    /// complete; the caller keeps it alive for the call (`ghosttyAPIQueue`).
    /// Empty `bytes` only moves on what is already held.
    func feed(_ bytes: Data, surface: ghostty_surface_t?) -> Status {
        var out = ghostty_snapshot_restore_s()
        if bytes.isEmpty {
            ghostty_snapshot_restore_feed(handle, surface, nil, 0, &out)
        } else {
            bytes.withUnsafeBytes { raw in
                ghostty_snapshot_restore_feed(
                    handle, surface, raw.bindMemory(to: UInt8.self).baseAddress, UInt(raw.count), &out)
            }
        }
        let state: State
        switch out.state {
        case GHOSTTY_SNAPSHOT_RESTORE_READY: state = .ready
        case GHOSTTY_SNAPSHOT_RESTORE_FINISHED: state = .finished
        case GHOSTTY_SNAPSHOT_RESTORE_FAILED: state = .failed
        default: state = .more
        }
        var trailing = Data()
        if state == .finished, out.trailing_len > 0, let pointer = out.trailing {
            trailing = Data(bytes: pointer, count: Int(out.trailing_len))
        }
        return Status(state: state, cols: Int(out.cols), rows: Int(out.rows), trailing: trailing)
    }

    /// Shows the decoded screen in `surface`. The scrollback only fits a
    /// terminal of the snapshot's width, so a surface at another grid is
    /// left alone unless `force` is set.
    func apply(to surface: ghostty_surface_t, force: Bool) -> Applied {
        switch ghostty_surface_apply_snapshot(surface, handle, force) {
        case GHOSTTY_SNAPSHOT_APPLY_APPLIED: return .applied
        case GHOSTTY_SNAPSHOT_APPLY_GRID: return .gridDiffers
        default: return .refused
        }
    }

    /// Shows nothing: later feeds only find where the snapshot ends.
    func discard() {
        ghostty_snapshot_restore_discard(handle)
    }
}
