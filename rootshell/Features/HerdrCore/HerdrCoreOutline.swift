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
        let folder: String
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
    /// Keyboard traversal skips finished rows, even when Show Finished is on.
    fileprivate(set) var liveAddresses: [String] = []
    /// For each child whose visibility depends on placement, every document
    /// that explicitly lists it (nil is the gateway).
    fileprivate var helperPlacements: [String: Set<String?>] = [:]
    fileprivate var confirmedLayouts: Set<String?> = []

    /// Until the user selects a terminal, follow the first visible live row
    /// as the per-machine documents arrive. Preserve an explicit selection.
    func selection(keeping address: String?, from previous: Self) -> String? {
        guard let address, !liveAddresses.isEmpty else { return nil }
        if liveAddresses.contains(address) { return address }
        let index = previous.liveAddresses.firstIndex(of: address) ?? 0
        return liveAddresses[min(index, liveAddresses.count - 1)]
    }

    /// A lone space needs no header unless something sits outside it.
    var showsSpaceHeaders: Bool {
        spaces.count > 1 || (!spaces.isEmpty && !loose.isEmpty)
    }

    var addresses: [String] {
        spaces.flatMap(\.addresses) + loose.map(\.address)
    }

    enum Visibility { case visible, hidden, pending }

    /// Each layout must confirm the absence of a tab to hide a helper.
    /// A layout that isn't being refreshed can guarantee visibility either
    /// by placing the child or by being missing or unconfirmed.
    func helperVisibility(
        of terminal: HerdrCore.Terminal, readingMachines: Bool = false, readingDocuments: Set<String?> = []
    ) -> Visibility {
        guard let placements = helperPlacements[terminal.address] else { return .visible }
        func showsChild(on machine: String?) -> Bool {
            !confirmedLayouts.contains(machine) || placements.contains(machine)
        }

        var pending = readingDocuments.contains(nil)
        if !pending && showsChild(on: nil) { return .visible }
        if let machine = terminal.machine {
            let ownerPending = readingMachines || readingDocuments.contains(machine)
            if !ownerPending && showsChild(on: machine) { return .visible }
            pending = pending || ownerPending
        }
        return pending ? .pending : .hidden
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

/// A missing captured target must never turn into a request on the gateway.
nonisolated enum HerdrCoreLaunchTarget {
    case gateway
    case terminal(HerdrCore.TerminalIdentity)
    case space(String, owner: HerdrCore.MachineRoute? = nil)
    case unavailable

    var route: HerdrCore.MachineRoute? {
        switch self {
        case .terminal(let target): target.route
        case .space(_, let owner): owner
        case .gateway, .unavailable: nil
        }
    }

    enum Placement: Equatable {
        case pending
        case retry(Set<String?>)
        case unavailable
        case ready
    }

    /// A local document can place a remote terminal, so read it as well
    /// as the owner's document before deciding whether a terminal is loose.
    func placement(readingMachines: Bool, reading: Set<String?>, failed: Set<String?>, retried: Bool = false) -> Placement {
        switch self {
        case .gateway: return .ready
        case .unavailable: return .unavailable
        case .terminal, .space:
            var required: Set<String?> = [route?.name]
            if case .terminal = self { required.insert(nil) }
            if (route != nil && readingMachines) || !reading.isDisjoint(with: required) { return .pending }
            let missing = failed.intersection(required)
            if missing.isEmpty { return .ready }
            return retried ? .unavailable : .retry(missing)
        }
    }

    func parameters(
        argv: [String]? = nil, cwd: String? = nil, coreID: String?, topology: HerdrCoreTopology,
        store: HerdrCoreTerminalStore, machines: [String: HerdrCore.Machine], includeFinished: Bool = false
    ) -> HerdrCore.RunParams? {
        // Restore hidden machines, but follow the gateway's ancestry through
        // finished parents only when it includes those rows.
        var outline: HerdrCoreOutline { topology.outline(rows: store.rows(includeFinished: includeFinished)) }
        let terminals = store.terminals
        var params = HerdrCore.RunParams(argv: argv, cwd: cwd)
        switch self {
        case .gateway: break
        case .unavailable: return nil
        case .terminal(let target):
            guard target.isLive, let terminal = terminals[target.address],
                  target.matches(coreID: coreID, terminal: terminal,
                                 machineID: terminal.machine.flatMap { machines[$0]?.id }) else { return nil }
            params.place(near: terminal, in: outline.space(of: terminal.address))
        case .space(let id, let owner):
            guard let space = outline.spaces.first(where: { $0.id == id }),
                  space.machine == owner?.name else { return nil }
            // The first pane may belong to another machine. Never send its
            // directory to the space owner.
            let local = space.addresses.lazy.compactMap { terminals[$0] }.first {
                $0.isLive && $0.machine == space.machine
            }
            params.place(in: space, directory: local?.workingDirectory ?? space.folder)
        }
        if let name = params.on {
            guard let route, route.name == name, !route.id.isEmpty,
                  let machine = machines[name], machine.isConnected, machine.id == route.id else { return nil }
            params.on = route.id
        }
        return params
    }
}

nonisolated extension HerdrCore.RunParams {
    /// A terminal action follows that terminal, including when a different
    /// machine's document displays it. Space labels are local to their owner.
    mutating func place(near terminal: HerdrCore.Terminal, in space: HerdrCoreOutline.Space?) {
        on = terminal.machine
        guard let space else { return }
        if space.machine == terminal.machine {
            place(in: space, directory: terminal.workingDirectory)
        } else if cwd == nil, !terminal.workingDirectory.isEmpty {
            cwd = terminal.workingDirectory
        }
    }

    mutating func place(in space: HerdrCoreOutline.Space, directory: String) {
        on = space.machine
        if cwd == nil, !directory.isEmpty { cwd = directory }
        let id = space.machine.map { String(space.id.dropFirst($0.count + 1)) } ?? space.id
        labels = ["herdr.space": id, "herdr.seen": "0"]
        keep = true
    }
}

/// The documents of a core and the machines added to it, as an arrangement.
nonisolated struct HerdrCoreTopology: Sendable {

    /// By machine; nil is the core we dialed. Missing keys haven't been read successfully.
    var documents: [String?: HerdrCoreLayoutDocument] = [:]
    /// Cached layouts can still place tabs, but cannot rule out a helper's placement.
    var unconfirmed: Set<String?> = []

    /// A successful null read still enables label adoption, even before Herdr
    /// writes its first layout. Failed reads leave the last good layout intact.
    mutating func received(_ result: HerdrCore.DocumentResult<HerdrCoreLayoutDocument>, on machine: String?) {
        documents[machine] = result.value ?? HerdrCoreLayoutDocument()
        unconfirmed.remove(machine)
    }

    /// Groups parent-first rows into spaces. Only unplaced helpers of running parents
    /// can be hidden, and only with confirmed layouts. `keeping:` exempts open tabs.
    func outline(
        rows: [HerdrCoreTerminalStore.Row], includeBackground: Bool = true, keeping open: Set<String> = []
    ) -> HerdrCoreOutline {
        let terminals = Dictionary(rows.map { ($0.terminal.address, $0.terminal) }, uniquingKeysWith: { _, new in new })
        let live = terminals.filter { $0.value.isLive }
        let machines = documents.keys.sorted { ($0 ?? "") < ($1 ?? "") }
        var outline = HerdrCoreOutline()
        if !includeBackground {
            outline.confirmedLayouts = Set(machines).subtracting(unconfirmed)
            for row in rows where row.depth > 0 {
                let child = row.terminal
                guard !open.contains(child.address), child.labels["herdr.space"]?.isEmpty != false,
                      let address = HerdrCoreTerminalStore.parentAddress(of: child),
                      let parent = live[address], !parent.isAwaitingRestart else { continue }
                outline.helperPlacements[child.address] = []
            }
        }
        // Every document comes before any label: one may place another machine's terminal.
        var placed: Set<String> = []
        var layouts = machines.map {
            documentLayout(on: $0, live: live, placed: &placed, helperPlacements: &outline.helperPlacements)
        }
        for (index, machine) in machines.enumerated() {
            placeLabeled(on: machine, terminals: terminals, placed: &placed, in: &layouts[index])
        }
        let groups = Self.groups(rows: rows, placed: placed) { helper in
            outline.helperVisibility(of: helper) == .visible
        }

        for (machine, layout) in zip(machines, layouts) {
            for space in layout {
                guard let first = space.tabs.lazy.flatMap(\.terminals).first.flatMap({ live[$0] }) else { continue }
                outline.spaces.append(.init(
                    id: space.id,
                    title: Self.title(of: space, folder: first.workingDirectory),
                    machine: machine,
                    folder: space.folder,
                    tabs: space.tabs.filter { !$0.terminals.isEmpty }.map { tab in
                        .init(id: tab.id, name: tab.name.isEmpty ? nil : tab.name,
                              entries: tab.terminals.flatMap { groups.entries[$0] ?? [.init(address: $0, depth: 0)] })
                    }))
            }
        }
        outline.loose = groups.loose.flatMap { groups.entries[$0] ?? [] }
        outline.liveAddresses = outline.addresses.filter { live[$0] != nil }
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

    /// Remember explicit placement even for finished rows. Only live terminals
    /// occupy a space, but a finished tab was never a background helper.
    private func documentLayout(
        on machine: String?, live: [String: HerdrCore.Terminal], placed: inout Set<String>,
        helperPlacements: inout [String: Set<String?>]
    ) -> [LayoutSpace] {
        (documents[machine]?.spaces ?? []).map { space in
            LayoutSpace(
                id: Self.qualify(space.id, machine), name: space.name, folder: space.folder,
                tabs: space.tabs.map { tab in
                    let addresses = tab.terminals.compactMap { id -> String? in
                        let address = Self.qualify(id, machine)
                        // Record all placements before choosing the first one for display.
                        helperPlacements[address]?.insert(machine)
                        guard placed.insert(address).inserted, live[address] != nil else { return nil }
                        return address
                    }
                    return LayoutTab(id: Self.qualify(tab.id, machine), name: tab.name, terminals: addresses)
                })
        }
    }

    /// Adds the machine's labeled terminals that no document holds, where
    /// Herdr's own `adopt_layout` puts them.
    private func placeLabeled(
        on machine: String?, terminals: [String: HerdrCore.Terminal], placed: inout Set<String>, in spaces: inout [LayoutSpace]
    ) {
        // Address order, as Herdr applies them: later ones may join earlier ones' tabs.
        for terminal in terminals.values.filter({ $0.machine == machine }).sorted(by: { $0.address < $1.address }) {
            guard let spaceLabel = terminal.labels["herdr.space"], !spaceLabel.isEmpty,
                  placed.insert(terminal.address).inserted else { continue }
            guard terminal.isLive else { continue }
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
    /// a helper stays with the closest terminal that has one, if it is shown.
    private static func groups(
        rows: [HerdrCoreTerminalStore.Row], placed: Set<String>, showsHelper: (HerdrCore.Terminal) -> Bool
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
                if !row.terminal.isLive { loose.append(address) }
            } else if let parent = ancestors.last {
                guard showsHelper(row.terminal) else {
                    // Its own helpers take its place under the parent.
                    ancestors.append(parent)
                    continue
                }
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

    init() { spaces = [] }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        spaces = try container.decodeIfPresent([Space].self, forKey: .spaces) ?? []
    }
}
