//
//  BlocklistCatalog.swift
//  rootshell
//
//  The blocklists the browser can use. Lists are fetched at runtime (never
//  bundled), cached per list, refreshed weekly, and merged with the user's
//  own block and allow rules into one snapshot the proxy reads.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation
import os

/// What the proxy checks each connection against. Immutable.
nonisolated struct BrowserBlockingRules: Sendable {
    var enabled: Bool
    var lists: HostBlocklist
    var blockRules: [String]
    var allowRules: [String]

    static let empty = BrowserBlockingRules(enabled: false, lists: HostBlocklist(), blockRules: [], allowRules: [])

    /// The rule blocking `host`, or nil when it may connect.
    func blockingRule(for host: String) -> String? {
        guard enabled else { return nil }
        if allowRules.contains(where: { HostRuleMatcher.matches(pattern: $0, host: host) }) { return nil }
        if let rule = blockRules.first(where: { HostRuleMatcher.matches(pattern: $0, host: host) }) { return rule }
        return lists.match(host)
    }

    private static let lock = OSAllocatedUnfairLock<BrowserBlockingRules>(initialState: .empty)
    static var current: BrowserBlockingRules { lock.withLock { $0 } }
    static func publish(_ rules: BrowserBlockingRules) { lock.withLock { $0 = rules } }
}

@MainActor
@Observable
final class BlocklistCatalog {
    static let shared = BlocklistCatalog()

    struct Source: Identifiable, Hashable {
        let id: String
        let name: String
        let summary: String
        let url: URL
    }

    struct ListState: Equatable {
        var domainCount = 0
        var updatedAt: Date?
        var isUpdating = false
        var error: String?
    }

    static let sources: [Source] = [
        Source(id: "oisd-small", name: "OISD Small",
               summary: String(localized: "Ads and trackers, tuned to break few sites.", comment: "Blocklist description"),
               url: URL(string: "https://small.oisd.nl/")!),
        Source(id: "adguard-dns", name: "AdGuard DNS Filter",
               summary: String(localized: "Ads, trackers and analytics.", comment: "Blocklist description"),
               url: URL(string: "https://adguardteam.github.io/AdGuardSDNSFilter/Filters/filter.txt")!),
        Source(id: "stevenblack", name: "StevenBlack Unified Hosts",
               summary: String(localized: "Ads and malware hosts.", comment: "Blocklist description"),
               url: URL(string: "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts")!),
        Source(id: "peterlowe", name: "Peter Lowe's List",
               summary: String(localized: "A small, long-running ad server list.", comment: "Blocklist description"),
               url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext")!),
        Source(id: "easyprivacy", name: "EasyPrivacy (domains)",
               summary: String(localized: "Tracking domains from EasyPrivacy.", comment: "Blocklist description"),
               url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
    ]

    private(set) var states: [String: ListState] = [:]
    /// Connections refused since launch, across sessions.
    private(set) var blockedSinceLaunch = 0

    private static let refreshInterval: TimeInterval = 7 * 24 * 3600
    private static let logger = Logger(subsystem: "com.rootshell", category: "BrowserBlocking")
    private var cached: [String: HostBlocklist] = [:]
    private var started = false

    private init() {}

    var enabledIDs: Set<String> { Set(SettingsStore.shared.value(Settings.Browser.enabledBlocklists)) }

    var totalDomains: Int { BrowserBlockingRules.current.lists.count }

    private var cacheLoad: Task<Void, Never>?

    /// Loads cached lists, then fetches missing or stale ones in the
    /// background. Idempotent.
    func start() {
        guard !started else { return }
        started = true
        rebuild()  // the user's own rules count from the first connection
        let load = Task { await loadCaches() }
        cacheLoad = load
        Task {
            await load.value
            await refresh(force: false)
        }
    }

    /// Returns once saved rules and cached lists are in force, so no page
    /// connects ahead of them. Downloads don't hold it up.
    func ready() async {
        start()
        await cacheLoad?.value
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        var ids = enabledIDs
        if enabled { ids.insert(id) } else { ids.remove(id) }
        SettingsStore.shared.set(Settings.Browser.enabledBlocklists, Self.sources.map(\.id).filter(ids.contains))
        Task { await loadCachesAndRefresh(force: false) }
    }

    func setBlockingEnabled(_ enabled: Bool) {
        SettingsStore.shared.set(Settings.Browser.blocksContent, enabled)
        rebuild()
    }

    func setRules(block: [String], allow: [String]) {
        SettingsStore.shared.set(Settings.Browser.blockRules, Self.cleaned(block))
        SettingsStore.shared.set(Settings.Browser.allowRules, Self.cleaned(allow))
        rebuild()
    }

    func addRule(_ host: String, allow: Bool) {
        let store = SettingsStore.shared
        var block = store.value(Settings.Browser.blockRules)
        var allowed = store.value(Settings.Browser.allowRules)
        if allow {
            block.removeAll { $0 == host }
            if !allowed.contains(host) { allowed.append(host) }
        } else {
            allowed.removeAll { $0 == host }
            if !block.contains(host) { block.append(host) }
        }
        setRules(block: block, allow: allowed)
    }

    func noteBlocked() { blockedSinceLaunch += 1 }

    func updateNow() async {
        await loadCachesAndRefresh(force: true)
    }

    private static func cleaned(_ rules: [String]) -> [String] {
        rules.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: - Loading

    private static var directory: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("Browser/Blocklists", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadCachesAndRefresh(force: Bool) async {
        await loadCaches()
        await refresh(force: force)
    }

    private func loadCaches() async {
        guard let dir = Self.directory else { return }
        let wanted = enabledIDs
        for source in Self.sources where wanted.contains(source.id) && cached[source.id] == nil {
            let url = dir.appendingPathComponent("\(source.id).txt")
            let list = await Task.detached(priority: .utility) { HostBlocklist.read(from: url) }.value
            if let list {
                cached[source.id] = list
                let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
                states[source.id, default: ListState()].domainCount = list.count
                states[source.id, default: ListState()].updatedAt = modified
            }
        }
        rebuild()
    }

    private func refresh(force: Bool) async {
        guard let dir = Self.directory else { return }
        for source in Self.sources where enabledIDs.contains(source.id) {
            let state = states[source.id] ?? ListState()
            let stale = state.updatedAt.map { Date().timeIntervalSince($0) > Self.refreshInterval } ?? true
            guard force || stale, !state.isUpdating else { continue }
            await fetch(source, into: dir)
        }
    }

    private func fetch(_ source: Source, into dir: URL) async {
        states[source.id, default: ListState()].isUpdating = true
        defer { states[source.id]?.isUpdating = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: source.url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            let url = dir.appendingPathComponent("\(source.id).txt")
            let list = try await Task.detached(priority: .utility) {
                let list = HostBlocklist.parse(String(decoding: data, as: UTF8.self))
                try list.write(to: url)
                return list
            }.value
            cached[source.id] = list
            states[source.id, default: ListState()].domainCount = list.count
            states[source.id, default: ListState()].updatedAt = Date()
            states[source.id, default: ListState()].error = nil
            Self.logger.info("Blocklist \(source.id, privacy: .public): \(list.count) domains")
            rebuild()
        } catch {
            states[source.id, default: ListState()].error = error.localizedDescription
            Self.logger.error("Blocklist \(source.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Publishes a new snapshot for the proxy.
    func rebuild() {
        let store = SettingsStore.shared
        let wanted = enabledIDs
        let parts = cached.filter { wanted.contains($0.key) }.map(\.value)
        let merged = parts.reduce(HostBlocklist()) { $0.union($1) }
        BrowserBlockingRules.publish(BrowserBlockingRules(
            enabled: store.value(Settings.Browser.blocksContent),
            lists: merged,
            blockRules: store.value(Settings.Browser.blockRules),
            allowRules: store.value(Settings.Browser.allowRules)))
    }
}
