//
//  PaneImageCenter.swift
//  rootshell
//
//  App-wide side of image previews: the setting, pausing in the background, and
//  the cache folder.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import UIKit

@MainActor
final class PaneImageCenter {
    static let shared = PaneImageCenter()

    static var isEnabled: Bool { SettingsStore.shared.value(Settings.CodingAgents.imagePreviews) }

    /// Agents whose logs `AgentImageLog` can read.
    static let agentIDs: Set<String> = ["claude", "codex", "pi", "omp", "agy"]

    /// This launch's copies. A pane removes its own part; what an earlier
    /// launch left, because the app was killed, goes at the next start.
    static let cacheRoot = cacheParent.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private static let cacheParent = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PaneImages", isDirectory: true)

    private static func removeEarlierCopies() {
        let parent = cacheParent, current = cacheRoot.lastPathComponent
        Task.detached(priority: .background) {
            let files = FileManager.default
            for name in (try? files.contentsOfDirectory(atPath: parent.path)) ?? [] where name != current {
                try? files.removeItem(at: parent.appendingPathComponent(name))
            }
        }
    }

    private(set) var isPaused = false
    private let panes = NSHashTable<PaneImagePreviews>.weakObjects()
    private var observers: [NSObjectProtocol] = []

    private init() {}

    /// Idempotent; called when a window connects.
    func ensureStarted() {
        guard observers.isEmpty else { return }
        isPaused = Ghostty.isAppBackgrounded
        Self.removeEarlierCopies()
        applySetting()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PaneImageCenter.shared.isPaused = true }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PaneImageCenter.shared.unpause() }
            },
            center.addObserver(forName: .settingsDidChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PaneImageCenter.shared.applySetting() }
            },
            center.addObserver(forName: .toggleImageGallery, object: nil, queue: .main) { notification in
                let pane = notification.object as? Ghostty.TerminalView
                MainActor.assumeIsolated { pane?.toggleImageGallery() }
            },
        ]
    }

    func register(_ pane: PaneImagePreviews) { panes.add(pane) }

    private func unpause() {
        guard isPaused else { return }
        isPaused = false
        panes.allObjects.forEach { $0.resume() }
    }

    private func applySetting() {
        guard !Self.isEnabled else { return }
        for pane in panes.allObjects { pane.close() }
        panes.removeAllObjects()
    }
}

extension Ghostty.TerminalView {
    /// Nil until an agent is found in the pane, or its gallery opened.
    var imagePreviews: PaneImagePreviews? { state.imagePreviews }

    func ensureImagePreviews() -> PaneImagePreviews? {
        guard PaneImageCenter.isEnabled else { return nil }
        if let existing = state.imagePreviews, !existing.isClosed { return existing }
        let previews = PaneImagePreviews(terminal: self)
        state.imagePreviews = previews
        return previews
    }

    /// Rows agent detection has just read, so this costs no terminal read.
    func noteAgentRows(_ rows: [String], agentID: String) {
        guard PaneImageCenter.agentIDs.contains(agentID) else { return }
        ensureImagePreviews()?.noteRows(rows)
    }

    /// The status of the pane's agent, as published. Other programs have one too.
    func noteAgentStatus(_ row: AgentRowState?) {
        let isAgent = row?.agentID.map(PaneImageCenter.agentIDs.contains) ?? false
        state.imagePreviews?.noteStatus(isWorking: isAgent && row?.status == .working)
    }

    func toggleImageGallery() {
        PaneImageGallery.toggle(for: self)
    }

    func closeImagePreviews() {
        state.imagePreviews?.close()
        state.imagePreviews = nil
    }
}
