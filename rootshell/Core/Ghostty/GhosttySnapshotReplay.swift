//
//  GhosttySnapshotReplay.swift
//  rootshell
//
//  Turns a binary terminal snapshot into bytes a surface can be fed through
//  its ordinary output path (`ghostty_snapshot_replay`).
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import GhosttyKit

nonisolated struct GhosttySnapshotReplay: Sendable {
    /// The replay, then any input the snapshot's parser had only partly read.
    let bytes: Data
    /// The grid the surface must have before `bytes` are written.
    let cols: Int
    let rows: Int

    /// Nil if `snapshot` is not one complete snapshot this build can read.
    init?(snapshot: Data) {
        var out = ghostty_snapshot_replay_s()
        let converted = snapshot.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return ghostty_snapshot_replay(base, UInt(raw.count), &out)
        }
        guard converted, let ptr = out.ptr else { return nil }
        defer { ghostty_surface_free_dump(ptr, out.len) }
        bytes = Data(bytes: ptr, count: Int(out.len))
        cols = Int(out.cols)
        rows = Int(out.rows)
    }
}
