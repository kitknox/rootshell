//
//  BrowserStateStore.swift
//  rootshell
//
//  Each browser pane's back/forward list and scroll position, one small file
//  per pane, so window state stays small. Never written for private pages.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

nonisolated enum BrowserStateStore {
    private static let logger = Logger(subsystem: "com.rootshell", category: "BrowserStateStore")
    private static let maxBytes = 512 * 1024

    private static var directory: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("BrowserState", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func url(for paneID: UUID) -> URL? {
        directory?.appendingPathComponent("\(paneID.uuidString).state")
    }

    /// `WKWebView.interactionState`, which WebKit hands out as data.
    static func save(_ state: Any?, for paneID: UUID) {
        guard let url = url(for: paneID) else { return }
        guard let state else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let data: Data?
        if let raw = state as? Data {
            data = raw
        } else {
            data = try? NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: false)
        }
        guard let data, data.count <= maxBytes else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            logger.error("Browser state write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func load(for paneID: UUID) -> Any? {
        guard let url = url(for: paneID), let data = try? Data(contentsOf: url) else { return nil }
        return data
    }

    static func remove(for paneID: UUID) {
        guard let url = url(for: paneID) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes state for panes no saved window holds.
    static func cleanupOrphanedFiles(activeTerminalIds: Set<UUID>) {
        guard let dir = directory,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        let live = Set(activeTerminalIds.map(\.uuidString))
        for file in files where file.pathExtension == "state" {
            if !live.contains(file.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
