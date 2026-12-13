//
//  BrowserHistory.swift
//  rootshell
//
//  Pages visited and bookmarked, for address suggestions. Local to this
//  device; private pages record nothing. History keeps 90 days.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

@MainActor
@Observable
final class BrowserHistory {
    static let shared = BrowserHistory()

    struct Entry: Codable, Hashable, Identifiable {
        var url: URL
        var title: String
        var visitedAt: Date
        var visits: Int
        var id: URL { url }
    }

    struct Bookmark: Codable, Hashable, Identifiable {
        var id = UUID()
        var url: URL
        var title: String
    }

    private(set) var entries: [Entry] = []
    private(set) var bookmarks: [Bookmark] = []
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    private static let retention: TimeInterval = 90 * 24 * 3600
    private static let maxEntries = 5000

    /// Only opt-ins are saved, on this device. Private sessions use their
    /// own in-memory set and never read or write this list.
    private static let wideSitesKey = "browserDuoWideSites"
    var wideSites: Set<String> {
        didSet { UserDefaults.standard.set(Array(wideSites), forKey: Self.wideSitesKey) }
    }

    private init() {
        wideSites = Set(UserDefaults.standard.stringArray(forKey: Self.wideSitesKey) ?? [])
    }

    private static var directory: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Browser", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let dir = Self.directory else { return }
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: dir.appendingPathComponent("history.json")),
           let decoded = try? decoder.decode([Entry].self, from: data) {
            let cutoff = Date().addingTimeInterval(-Self.retention)
            entries = decoded.filter { $0.visitedAt > cutoff }
        }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("bookmarks.json")),
           let decoded = try? decoder.decode([Bookmark].self, from: data) {
            bookmarks = decoded
        }
    }

    func record(url: URL, title: String, sessionKey: BrowserSessionKey) {
        guard !sessionKey.isEphemeral, url.scheme == "http" || url.scheme == "https" else { return }
        loadIfNeeded()
        if let index = entries.firstIndex(where: { $0.url == url }) {
            entries[index].visits += 1
            entries[index].visitedAt = Date()
            if !title.isEmpty { entries[index].title = title }
        } else {
            entries.append(Entry(url: url, title: title, visitedAt: Date(), visits: 1))
            if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        }
        scheduleSave()
    }

    func clearHistory() {
        loadIfNeeded()
        entries.removeAll()
        scheduleSave()
    }

    func isBookmarked(_ url: URL?) -> Bool {
        loadIfNeeded()
        guard let url else { return false }
        return bookmarks.contains { $0.url == url }
    }

    func toggleBookmark(url: URL, title: String) {
        loadIfNeeded()
        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.append(Bookmark(url: url, title: title.isEmpty ? (url.host() ?? url.absoluteString) : title))
        }
        scheduleSave()
    }

    func removeBookmark(_ bookmark: Bookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        scheduleSave()
    }

    func removeEntry(_ entry: Entry) {
        entries.removeAll { $0.url == entry.url }
        scheduleSave()
    }

    /// Bookmarks first, then history by visits and recency.
    func suggestions(for text: String, limit: Int = 8, includeHistory: Bool = true) -> [(url: URL, title: String, isBookmark: Bool)] {
        loadIfNeeded()
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        let encoded = query.replacingOccurrences(of: " ", with: "%20")
        let formEncoded = query.replacingOccurrences(of: " ", with: "+")
        func matches(_ url: URL, _ title: String) -> Bool {
            if query.isEmpty || title.lowercased().contains(query) { return true }
            let address = url.absoluteString.lowercased()
            return address.contains(encoded) || (query != encoded && address.contains(formEncoded))
        }
        var results: [(url: URL, title: String, isBookmark: Bool)] = bookmarks
            .filter { matches($0.url, $0.title) }
            .map { ($0.url, $0.title, true) }
        guard includeHistory else { return Array(results.prefix(limit)) }
        let marked = Set(results.map(\.url))
        let ranked = entries
            .filter { !marked.contains($0.url) && matches($0.url, $0.title) }
            .sorted { ($0.visits, $0.visitedAt) > ($1.visits, $1.visitedAt) }
        results += ranked.map { ($0.url, $0.title, false) }
        return Array(results.prefix(limit))
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let entries = entries, bookmarks = bookmarks
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let dir = await BrowserHistory.directoryAsync() else { return }
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(entries) {
                try? data.write(to: dir.appendingPathComponent("history.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            if let data = try? encoder.encode(bookmarks) {
                try? data.write(to: dir.appendingPathComponent("bookmarks.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }

    private static func directoryAsync() async -> URL? { directory }
}
