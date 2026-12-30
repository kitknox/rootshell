//
//  KeybindOverrideMerge.swift
//  rootshell
//
//  Merges a backup's keyboard shortcuts into the saved ones as raw JSON,
//  so fields this version doesn't know are kept.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated enum KeybindOverrideMerge {
    struct Result {
        /// What to save, or nil when the backup adds nothing.
        let data: Data?
        let restored: Int
        let skipped: Int
    }

    /// Adds the backup's shortcuts for actions that have none saved. Throws,
    /// leaving the saved ones alone, when the backup can't be used. `validate`
    /// reads data the way the app will: saved data that fails it already
    /// loads as no shortcuts, so the backup replaces it.
    static func merge(existing: Data?, backup: Data, validate: (Data) throws -> Void) throws -> Result {
        let backupRows = try rows(backup)
        try validate(backup)
        guard let existing, (try? validate(existing)) != nil else {
            return Result(data: backup, restored: backupRows.count, skipped: 0)
        }
        let existingRows = try rows(existing)
        let existingActions = Set(existingRows.compactMap { $0["action"] as? String })
        let added = backupRows.filter { row in
            (row["action"] as? String).map { !existingActions.contains($0) } ?? false
        }
        return Result(
            data: added.isEmpty ? nil : try JSONSerialization.data(withJSONObject: existingRows + added),
            restored: added.count, skipped: backupRows.count - added.count)
    }

    private static func rows(_ data: Data) throws -> [[String: Any]] {
        guard let rows = try JSONSerialization.boundedObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return rows
    }
}
