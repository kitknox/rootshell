//
//  AgentInboxPanelModel.swift
//  rootshell
//
//  What one window's inbox panel shows and what it is doing: inbox or
//  archive, filters, search, multi-select and the pending undo. Shared by the
//  panel and the side-rail items, which live in different view trees.
//

import SwiftUI

@MainActor
@Observable
final class AgentInboxPanelModel {
    enum Scope: Hashable {
        case inbox, archive
    }

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all, needsYou, failed, done
        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "All Statuses", comment: "Inbox status filter")
            case .needsYou: String(localized: "Needs You", comment: "Inbox status filter")
            case .failed: String(localized: "Failed Runs", comment: "Inbox status filter")
            case .done: String(localized: "Finished", comment: "Inbox status filter")
            }
        }

        func matches(_ status: AgentInboxStatus) -> Bool {
            switch self {
            case .all: true
            case .needsYou: status == .blocked
            case .failed: status == .failed
            case .done: status == .done
            }
        }
    }

    enum Grouping: String, CaseIterable, Identifiable {
        case status, host
        var id: String { rawValue }

        var title: String {
            switch self {
            case .status: String(localized: "Status", comment: "Inbox grouping")
            case .host: String(localized: "Host", comment: "Inbox grouping")
            }
        }
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let rows: [AgentInboxRow]
        var archivable: [AgentInboxRow] { rows.filter(\.canArchive) }
    }

    struct Undo: Identifiable {
        let id = UUID()
        let message: String
        let rows: [AgentInboxRow]
    }

    var scope: Scope = .inbox {
        didSet { if scope != oldValue { selection.removeAll() } }
    }
    var statusFilter: StatusFilter = .all
    var unreadOnly = false
    var currentTabOnly = false
    var grouping: Grouping = .status
    var query = ""
    var isSelecting = false {
        didSet { if !isSelecting { selection.removeAll() } }
    }
    var selection: Set<String> = []
    var undo: Undo?

    var filtersActive: Bool { statusFilter != .all || unreadOnly || currentTabOnly }

    // MARK: - Rows

    func groups(in store: AgentInboxStore, currentTabID: UUID?) -> [Group] {
        let matching = filteredRows(in: store, currentTabID: currentTabID)
        switch (scope, grouping) {
        case (.inbox, .status):
            return [AgentInboxSection.needsYou, .failed, .working, .done].compactMap { section in
                let rows = matching.filter { $0.section == section }
                return rows.isEmpty ? nil : Group(id: section.rawValue, title: section.title, rows: rows)
            }
        case (.archive, .status):
            return matching.isEmpty ? [] : [Group(id: "archived", title: AgentInboxSection.archived.title, rows: matching)]
        case (_, .host):
            // Hosts in order of their newest message.
            var order: [String] = []
            var byHost: [String: [AgentInboxRow]] = [:]
            for row in matching {
                let key = row.host ?? ""
                if byHost[key] == nil { order.append(key) }
                byHost[key, default: []].append(row)
            }
            return order.map { key in
                Group(id: "host:" + key,
                      title: key.isEmpty ? String(localized: "Unknown Host", comment: "Inbox group for rows without a host") : key,
                      rows: byHost[key] ?? [])
            }
        }
    }

    func filteredRows(in store: AgentInboxStore, currentTabID: UUID?) -> [AgentInboxRow] {
        let base = scope == .archive
            ? store.rows(in: .archived)
            : store.rows.filter { !$0.isArchived }.sorted { $0.receivedAt > $1.receivedAt }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.filter { row in
            guard statusFilter.matches(row.status) else { return false }
            if unreadOnly, row.isRead || row.status == .other { return false }
            if currentTabOnly, row.tabID == nil || row.tabID != currentTabID { return false }
            guard !needle.isEmpty else { return true }
            return [row.summary, row.host, row.tab, AgentInboxGlyph.displayName(for: row.agent)]
                .contains { $0?.localizedStandardContains(needle) == true }
        }
    }

    // MARK: - Actions

    func archive(_ ids: Set<String>, in store: AgentInboxStore) {
        let saved = store.rows(ids: ids).filter(\.canArchive)
        guard !saved.isEmpty else { return }
        store.archive(Set(saved.map(\.id)))
        offerUndo(saved.count == 1
            ? String(localized: "Message archived", comment: "Inbox undo toast")
            : String(localized: "\(saved.count) messages archived", comment: "Inbox undo toast"), saved)
        selection.subtract(ids)
    }

    func unarchive(_ ids: Set<String>, in store: AgentInboxStore) {
        let saved = store.rows(ids: ids).filter(\.isArchived)
        guard !saved.isEmpty else { return }
        store.unarchive(Set(saved.map(\.id)))
        offerUndo(saved.count == 1
            ? String(localized: "Message moved to the inbox", comment: "Inbox undo toast")
            : String(localized: "\(saved.count) messages moved to the inbox", comment: "Inbox undo toast"), saved)
        selection.subtract(ids)
    }

    func delete(_ ids: Set<String>, in store: AgentInboxStore) {
        let saved = store.rows(ids: ids)
        guard !saved.isEmpty else { return }
        store.remove(ids)
        offerUndo(saved.count == 1
            ? String(localized: "Message deleted", comment: "Inbox undo toast")
            : String(localized: "\(saved.count) messages deleted", comment: "Inbox undo toast"), saved)
        selection.subtract(ids)
    }

    /// Read when any of them is unread, otherwise unread.
    func toggleRead(_ ids: Set<String>, in store: AgentInboxStore) {
        let rows = store.rows(ids: ids)
        store.setRead(rows.contains { !$0.isRead }, ids: ids)
    }

    func archiveRead(in store: AgentInboxStore) {
        archive(Set(store.rows.filter { $0.canArchive && $0.isRead }.map(\.id)), in: store)
    }

    func archiveAll(in store: AgentInboxStore) {
        archive(Set(store.rows.filter(\.canArchive).map(\.id)), in: store)
    }

    func clearArchive(in store: AgentInboxStore) {
        delete(Set(store.rows(in: .archived).map(\.id)), in: store)
    }

    func performUndo(in store: AgentInboxStore) {
        guard let undo else { return }
        self.undo = nil
        store.restore(undo.rows)
    }

    private func offerUndo(_ message: String, _ rows: [AgentInboxRow]) {
        undo = Undo(message: message, rows: rows)
    }

    /// The panel closed: nothing it was in the middle of carries over.
    func reset() {
        isSelecting = false
        undo = nil
    }
}
