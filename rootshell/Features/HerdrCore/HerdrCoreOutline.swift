//
//  HerdrCoreOutline.swift
//  rootshell
//
//  How the Herdr app arranges a core's terminals: spaces and their tabs. The
//  app keeps this per machine in the core document `herdr-app`; what the
//  document lacks comes from terminal labels. Read-only and pure, so the test
//  target compiles it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// The arrangement shown in the sidebar and the gateway's terminal list.
nonisolated struct HerdrCoreOutline: Equatable, Sendable {

    /// A terminal, or a helper another terminal started, one level deeper.
    struct Entry: Equatable, Identifiable, Sendable {
        let address: String
        let depth: Int
        var id: String { address }
    }

    struct Tab: Equatable, Identifiable, Sendable {
        let id: String
        /// Nil when nobody named it.
        let name: String?
        let entries: [Entry]
    }

    struct Space: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        /// The added machine it is on; nil for the core we dialed.
        let machine: String?
        let tabs: [Tab]

        var displayTitle: String {
            machine.map { "\(title) · \($0)" } ?? title
        }

        var addresses: [String] { tabs.flatMap { $0.entries.map(\.address) } }
    }

    /// In Herdr's order, the dialed core's before those of added machines.
    fileprivate(set) var spaces: [Space] = []
    /// Terminals outside every space, and finished ones when shown.
    fileprivate(set) var loose: [Entry] = []

    /// A lone space needs no header unless something sits outside it.
    var showsSpaceHeaders: Bool {
        spaces.count > 1 || (!spaces.isEmpty && !loose.isEmpty)
    }

    var addresses: [String] {
        spaces.flatMap(\.addresses) + loose.map(\.address)
    }

    func space(of address: String) -> Space? {
        spaces.first { $0.addresses.contains(address) }
    }

    /// The name given to the tab holding `address`. A helper is not the tab.
    func tabName(of address: String) -> String? {
        for tab in spaces.lazy.flatMap(\.tabs) where tab.entries.contains(where: { $0.address == address && $0.depth == 0 }) {
            return tab.name
        }
        return nil
    }
}

nonisolated extension HerdrCore.RunParams {
    /// Starts on the machine of `terminal`. In a Herdr `space` it also gets a
    /// tab of its own there, which Herdr reads from the labels, on this screen
    /// or when it next starts, and the same folder unless one is set.
    mutating func place(near terminal: HerdrCore.Terminal, in space: HerdrCoreOutline.Space?) {
        on = terminal.machine
        guard let space, space.machine == terminal.machine else { return }
        if cwd == nil, !terminal.workingDirectory.isEmpty { cwd = terminal.workingDirectory }
        // Ids are local to the machine that keeps the terminal.
        let id = space.machine.map { String(space.id.dropFirst($0.count + 1)) } ?? space.id
        labels = ["herdr.space": id, "herdr.seen": "0"]
        keep = true
    }
}

/// The documents of a core and the machines added to it, as an arrangement.
nonisolated struct HerdrCoreTopology: Sendable {

    /// By machine; nil is the core we dialed. A machine without one has no spaces.
    var documents: [String?: HerdrCoreLayoutDocument] = [:]

    /// `rows` are the terminals to show, parents before their children.
    func outline(rows: [HerdrCoreTerminalStore.Row]) -> HerdrCoreOutline {
        let terminals = Dictionary(rows.map { ($0.terminal.address, $0.terminal) }, uniquingKeysWith: { _, new in new })
        let live = terminals.filter { $0.value.isLive }
        let machines = documents.keys.sorted { ($0 ?? "") < ($1 ?? "") }
        // Every document comes before any label: one may place another machine's terminal.
        var placed: Set<String> = []
        var layouts = machines.map { documentLayout(on: $0, live: live, placed: &placed) }
        for (index, machine) in machines.enumerated() {
            placeLabeled(on: machine, live: live, placed: &placed, in: &layouts[index])
        }
        let groups = Self.groups(rows: rows, placed: placed)

        var outline = HerdrCoreOutline()
        for (machine, layout) in zip(machines, layouts) {
            for space in layout {
                guard let first = space.tabs.lazy.flatMap(\.terminals).first.flatMap({ live[$0] }) else { continue }
                outline.spaces.append(.init(
                    id: space.id,
                    title: Self.title(of: space, folder: first.workingDirectory),
                    machine: machine,
                    tabs: space.tabs.filter { !$0.terminals.isEmpty }.map { tab in
                        .init(id: tab.id, name: tab.name.isEmpty ? nil : tab.name,
                              entries: tab.terminals.flatMap { groups.entries[$0] ?? [.init(address: $0, depth: 0)] })
                    }))
            }
        }
        outline.loose = groups.loose.flatMap { groups.entries[$0] ?? [] }
        return outline
    }

    // MARK: - Layout

    private struct LayoutTab {
        let id: String
        var name = ""
        var terminals: [String]
    }

    private struct LayoutSpace {
        let id: String
        var name = ""
        var folder = ""
        var tabs: [LayoutTab]
    }

    /// The machine's document with ended terminals dropped.
    private func documentLayout(
        on machine: String?, live: [String: HerdrCore.Terminal], placed: inout Set<String>
    ) -> [LayoutSpace] {
        (documents[machine]?.spaces ?? []).map { space in
            LayoutSpace(
                id: Self.qualify(space.id, machine), name: space.name, folder: space.folder,
                tabs: space.tabs.map { tab in
                    LayoutTab(id: Self.qualify(tab.id, machine), name: tab.name,
                              terminals: tab.terminals.map { Self.qualify($0, machine) }
                                  .filter { live[$0] != nil && placed.insert($0).inserted })
                })
        }
    }

    /// Adds the machine's labeled terminals that no document holds, where
    /// Herdr's own `adopt_layout` puts them.
    private func placeLabeled(
        on machine: String?, live: [String: HerdrCore.Terminal], placed: inout Set<String>, in spaces: inout [LayoutSpace]
    ) {
        // Address order, as Herdr applies them: later ones may join earlier ones' tabs.
        for terminal in live.values.filter({ $0.machine == machine }).sorted(by: { $0.address < $1.address }) {
            guard let spaceLabel = terminal.labels["herdr.space"], !spaceLabel.isEmpty,
                  placed.insert(terminal.address).inserted else { continue }
            let spaceID = Self.qualify(spaceLabel, machine)
            let tabLabel = terminal.labels["herdr.tab"].flatMap { $0.isEmpty ? nil : Self.qualify($0, machine) }
            let tabs = Set(spaces.flatMap { $0.tabs.map(\.id) })
            let tabID = tabLabel ?? Self.adoptedTabID(for: terminal.address, machine: machine, taken: tabs)
            guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else {
                spaces.append(.init(id: spaceID, folder: terminal.workingDirectory,
                                    tabs: [.init(id: tabID, terminals: [terminal.address])]))
                continue
            }
            if let owner = spaces.firstIndex(where: { $0.tabs.contains { $0.id == tabID } }),
               let tab = spaces[owner].tabs.firstIndex(where: { $0.id == tabID }) {
                spaces[owner].tabs[tab].terminals.append(terminal.address)
            } else {
                spaces[index].tabs.append(.init(id: tabID, terminals: [terminal.address]))
            }
        }
    }

    /// The id Herdr gives the tab it makes for a labeled terminal, so the tab
    /// keeps its identity once Herdr writes it down.
    private static func adoptedTabID(for address: String, machine: String?, taken: Set<String>) -> String {
        let local = machine.map { String(address.dropFirst($0.count + 1)) } ?? address
        let base = qualify("adopt:tb:\(local)", machine)
        var id = base
        var suffix = 1
        while taken.contains(id) {
            id = "\(base):\(suffix)"
            suffix += 1
        }
        return id
    }

    private static func qualify(_ id: String, _ machine: String?) -> String {
        machine.map { "\($0)/\(id)" } ?? id
    }

    /// Splits the parent/child list at every terminal with its own place, so
    /// a helper stays with the closest terminal that has one.
    private static func groups(
        rows: [HerdrCoreTerminalStore.Row], placed: Set<String>
    ) -> (entries: [String: [HerdrCoreOutline.Entry]], loose: [String]) {
        var entries: [String: [HerdrCoreOutline.Entry]] = [:]
        var loose: [String] = []
        var ancestors: [(head: String, depth: Int)] = []
        for row in rows {
            let address = row.terminal.address
            ancestors.removeLast(ancestors.count - min(row.depth, ancestors.count))
            let position: (head: String, depth: Int)
            if placed.contains(address) {
                position = (address, 0)
            } else if let parent = ancestors.last {
                position = (parent.head, parent.depth + 1)
            } else {
                position = (address, 0)
                loose.append(address)
            }
            ancestors.append(position)
            entries[position.head, default: []].append(.init(address: address, depth: position.depth))
        }
        return (entries, loose)
    }

    private static func title(of space: LayoutSpace, folder: String) -> String {
        guard space.name.isEmpty else { return space.name }
        let name = (folder as NSString).lastPathComponent
        return name.isEmpty ? (space.folder as NSString).lastPathComponent : name
    }
}

/// The parts of the Herdr app's document this client shows. Unknown fields
/// and pane types are skipped, so a newer app's document still reads.
nonisolated struct HerdrCoreLayoutDocument: Decodable, Equatable, Sendable {

    static let name = "herdr-app"

    struct Space: Decodable, Equatable, Sendable {
        let id: String
        let name: String
        let folder: String
        let tabs: [Tab]

        enum CodingKeys: String, CodingKey { case id, name, folder, tabs }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            folder = try container.decodeIfPresent(String.self, forKey: .folder) ?? ""
            tabs = try container.decodeIfPresent([Tab].self, forKey: .tabs) ?? []
        }
    }

    struct Tab: Decodable, Equatable, Sendable {
        let id: String
        let name: String
        /// In reading order across its splits, as this machine names them.
        let terminals: [String]

        enum CodingKeys: String, CodingKey { case id, name, root }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            terminals = try container.decodeIfPresent(Node.self, forKey: .root)?.terminals ?? []
        }
    }

    /// A pane, or a container of panes.
    private struct Node: Decodable {
        struct Content: Decodable { let terminal: String? }

        let content: Content?
        let children: [Node]?

        var terminals: [String] {
            (content?.terminal.map { [$0] } ?? []) + (children ?? []).flatMap(\.terminals)
        }
    }

    let spaces: [Space]

    enum CodingKeys: String, CodingKey { case spaces }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        spaces = try container.decodeIfPresent([Space].self, forKey: .spaces) ?? []
    }
}
