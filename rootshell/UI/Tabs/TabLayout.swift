//
//  TabLayout.swift
//  rootshell
//
//  Where a window's tabs go, including tabs of servers that are not attached
//  right now. Pure, so the rules can be tested without the app.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// A tab a multiplexer server owns, named so it can be found again after a
/// detach or a relaunch. `server` changes when a server that reuses its
/// window ids restarts.
nonisolated struct RemoteTabKey: Codable, Hashable, Sendable {
    let server: String
    let window: String
}

nonisolated enum TabSlot: Codable, Hashable, Sendable {
    case local(UUID)
    case remote(RemoteTabKey)

    var remoteKey: RemoteTabKey? {
        if case .remote(let key) = self { key } else { nil }
    }
}

nonisolated struct TabLayout: Codable, Equatable, Sendable {
    /// Tabs left to right. A remote slot stays while its tab is away.
    private(set) var order: [TabSlot] = []
    /// Groups the user chose for remote tabs, as `TabGroupID.rawValue`.
    private(set) var groups: [RemoteTabKey: String] = [:]
    /// The remote tab that was in front when the window was last saved.
    var selected: RemoteTabKey?
    /// Servers whose gateways are in this window, or were last.
    private var homeServers: Set<String>?

    /// Bounds slots whose servers never come back.
    static let maxAbsent = 256

    init(order: [TabSlot] = []) { self.order = order }

    var remoteKeys: [RemoteTabKey] { order.compactMap(\.remoteKey) }

    func contains(_ key: RemoteTabKey) -> Bool { order.contains(.remote(key)) }

    /// Takes the tabs on screen as the order, keeping each absent remote slot
    /// behind the slot it followed. A tab opened there meanwhile goes first: it
    /// can be the gateway those tabs return with.
    mutating func absorb(live: [TabSlot]) {
        guard live != order else { return }
        // A slot listed twice would follow itself below.
        let live = Self.unique(live), order = Self.unique(order)
        let liveSet = Set(live)
        var absent: [(slot: TabSlot, after: TabSlot?)] = []
        var previous: TabSlot?
        for slot in order {
            if liveSet.contains(slot) {
                previous = slot
            } else if slot.remoteKey != nil {
                absent.append((slot, previous))
                previous = slot
            }
        }
        absent.removeFirst(max(0, absent.count - Self.maxAbsent))
        guard !absent.isEmpty else {
            self.order = live
            return
        }
        let kept = Set(absent.map(\.slot))
        var following: [TabSlot?: [TabSlot]] = [:]
        for entry in absent {
            let anchor = entry.after.flatMap { liveSet.contains($0) || kept.contains($0) ? $0 : nil }
            following[anchor, default: []].append(entry.slot)
        }
        var result: [TabSlot] = []
        func append(after anchor: TabSlot?) {
            for slot in following[anchor] ?? [] {
                result.append(slot)
                append(after: slot)
            }
        }
        let known = Set(order)
        var anchors: [TabSlot?] = [nil]
        for slot in live {
            if known.contains(slot) {
                anchors.forEach(append)
                anchors = []
            }
            result.append(slot)
            anchors.append(slot)
        }
        anchors.forEach(append)
        self.order = result
    }

    private static func unique(_ slots: [TabSlot]) -> [TabSlot] {
        var seen = Set<TabSlot>()
        return slots.filter { seen.insert($0).inserted }
    }

    /// Where `key` belongs among the tabs on screen: after the nearest one it
    /// followed, else before the nearest one it preceded.
    func insertionIndex(for key: RemoteTabKey, among live: [TabSlot]) -> Int? {
        guard let position = order.firstIndex(of: .remote(key)) else { return nil }
        let indexes = Dictionary(live.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        for slot in order[..<position].reversed() {
            if let index = indexes[slot] { return index + 1 }
        }
        for slot in order[(position + 1)...] {
            if let index = indexes[slot] { return index }
        }
        return live.count
    }

    mutating func setGroup(_ group: String?, for key: RemoteTabKey) {
        groups[key] = group
    }

    mutating func forget(_ keys: Set<RemoteTabKey>) {
        guard !keys.isEmpty else { return }
        order.removeAll { $0.remoteKey.map(keys.contains) == true }
        groups = groups.filter { !keys.contains($0.key) }
        if let selected, keys.contains(selected) { self.selected = nil }
    }

    func isHome(of server: String) -> Bool { homeServers?.contains(server) == true }

    mutating func setHome(of server: String, _ isHome: Bool) {
        var servers = homeServers ?? []
        if isHome { servers.insert(server) } else { servers.remove(server) }
        homeServers = servers.isEmpty ? nil : servers
    }

    /// The gateway opened in another window this time. Tabs that were with it
    /// before come along; those the user put in further windows stay there.
    static func moveHome(of server: String, from old: inout TabLayout, to new: inout TabLayout) {
        let keys = old.remoteKeys.filter { $0.server == server }
        for key in keys where !new.contains(key) {
            new.order.append(.remote(key))
            new.groups[key] = old.groups[key]
        }
        old.forget(Set(keys))
        old.setHome(of: server, false)
        new.setHome(of: server, true)
    }

    /// A tab on screen gets its server identity.
    mutating func identify(_ id: UUID, as key: RemoteTabKey) {
        guard !contains(key), let index = order.firstIndex(of: .local(id)) else { return }
        order[index] = .remote(key)
    }

    /// Local tabs get new ids when a window is restored; one that was not
    /// restored loses its slot.
    func remapped(locals: [UUID: UUID]) -> TabLayout {
        var result = self
        result.order = order.compactMap { slot in
            guard case .local(let id) = slot else { return slot }
            return locals[id].map(TabSlot.local)
        }
        return result
    }

    /// The one move that brings a server's order in line with `siblings`, the
    /// order of the tabs one app window shows. Those can be a part of the
    /// session. Nil when they already agree.
    static func serverMove<ID: Hashable>(of moving: ID, among siblings: [ID], in server: [ID]) -> ServerMove<ID>? {
        guard let index = siblings.firstIndex(of: moving), server.contains(moving) else { return nil }
        let shown = Set(siblings)
        guard server.filter(shown.contains) != siblings.filter(Set(server).contains) else { return nil }
        let rest = server.filter { $0 != moving }
        let position: Int
        if let next = siblings[(index + 1)...].lazy.compactMap({ rest.firstIndex(of: $0) }).first {
            position = next
        } else if let last = siblings[..<index].reversed().lazy.compactMap({ rest.firstIndex(of: $0) }).first {
            position = last + 1
        } else {
            return nil
        }
        return ServerMove(
            moving: moving, after: position > 0 ? rest[position - 1] : nil,
            before: position < rest.count ? rest[position] : nil)
    }

    /// The same for several tabs moved at once, to be sent in this order. Each
    /// goes by tabs already in place: those not moved, and the moved ones to
    /// its right.
    static func serverMoves<ID: Hashable>(of moving: [ID], among siblings: [ID], in server: [ID]) -> [ServerMove<ID>] {
        var order = server
        var waiting = Set(moving)
        return siblings.reversed().compactMap { id in
            guard waiting.remove(id) != nil,
                  let move = serverMove(of: id, among: siblings.filter { !waiting.contains($0) }, in: order) else { return nil }
            order = move.applied(to: order)
            return move
        }
    }

    struct ServerMove<ID: Hashable>: Equatable {
        let moving: ID
        /// Its neighbours once it has moved. Nil at either end.
        let after: ID?
        let before: ID?

        func applied(to order: [ID]) -> [ID] {
            var result = order.filter { $0 != moving }
            result.insert(moving, at: before.flatMap(result.firstIndex(of:)) ?? result.count)
            return result
        }
    }
}

/// A window that closed when its last server detached, to open again with it.
nonisolated struct ParkedWindow: Codable, Equatable, Sendable, Identifiable {
    let id: String
    var layout: TabLayout
    /// x, y, width, height.
    var frame: [Double]?
}
