//
//  HerdrCoreTerminalStore.swift
//  rootshell
//
//  herdr-core's terminal list as one subscriber sees it: an
//  `events.subscribe` snapshot plus the events after it, applied exactly as
//  `schema/README.md` describes. Pure so the test target compiles it.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

nonisolated struct HerdrCoreTerminalStore: Sendable {

    private(set) var terminals: [String: HerdrCore.Terminal] = [:]
    /// Last applied `seq`; events at or below it are stale.
    private(set) var seq: Int?

    /// What an applied event means for the client beyond the record itself.
    enum Effect: Equatable {
        case none
        case added(String)
        case removed(String)
        /// A kept terminal got its new shell; open viewers must reattach.
        case restarted(String)
        /// The program is gone (finished) or waiting for a new shell (lost).
        case ended(String)
        case statusChanged(String, previous: String?)
        case updated(String)
        /// A document was written on `machine`; nil is the core we dialed.
        case documentChanged(name: String?, machine: String?)
        /// Rebuilt from a snapshot; treat everything as changed.
        case reset
    }

    init() {}

    mutating func reset(seq: Int, terminals list: [HerdrCore.Terminal]) {
        self.seq = seq
        terminals = Dictionary(list.map { ($0.address, $0) }, uniquingKeysWith: { _, new in new })
    }

    /// A record from a method reply (`terminal.run`); the event that
    /// announces it may still be queued, and replaces it when it lands.
    mutating func upsert(_ terminal: HerdrCore.Terminal) {
        terminals[terminal.address] = terminal
    }

    mutating func clear() {
        seq = nil
        terminals.removeAll()
    }

    @discardableResult
    mutating func apply(_ notification: HerdrCore.Notification) -> Effect {
        switch notification {
        case .heartbeat:
            return .none
        case .missed(let seq, let list):
            reset(seq: seq, terminals: list)
            return .reset
        case .event(let event):
            return apply(event)
        }
    }

    @discardableResult
    mutating func apply(_ event: HerdrCore.Event) -> Effect {
        if let seq, event.seq <= seq { return .none }
        seq = event.seq
        switch event.change {
        case .created(let record):
            let existed = terminals[record.address] != nil
            terminals[record.address] = record
            return existed ? .updated(record.address) : .added(record.address)
        case .restarted(let record):
            terminals[record.address] = record
            return .restarted(record.address)
        case .document(let name):
            return .documentChanged(name: name, machine: event.machine)
        case .unknown:
            return .none
        default:
            break
        }
        guard let address = event.terminal else { return .none }
        if case .removed = event.change {
            return terminals.removeValue(forKey: address) == nil ? .none : .removed(address)
        }
        if case .labels(let labels, let record) = event.change {
            if terminals[address] == nil, var record {
                record.labels = labels
                terminals[address] = record
                return .added(address)
            }
        }
        guard var terminal = terminals[address] else { return .none }
        var effect = Effect.updated(address)
        switch event.change {
        case .lost(let ended):
            terminal.reason = ended.reason
            terminal.exit_code = ended.exit_code
            terminal.signal = ended.signal
            terminal.finished_ms = nil
            terminal.pid = nil
            terminal.foreground = nil
            effect = .ended(address)
        case .finished(let ended):
            terminal.state = "finished"
            terminal.reason = ended.reason
            terminal.exit_code = ended.exit_code
            terminal.signal = ended.signal
            terminal.finished_ms = ended.finished_ms
            terminal.foreground = nil
            effect = .ended(address)
        case .keep(let keep):
            terminal.keep = keep
        case .status(let update):
            let previous = terminal.status?.state
            if update.hasStatus { terminal.status = update.status }
            if let records = update.records { terminal.records = records }
            if let reported = update.reported { terminal.reported = reported }
            if update.hasStatusMs { terminal.status_ms = update.status_ms }
            if previous != terminal.status?.state {
                effect = .statusChanged(address, previous: previous)
            }
        case .turn(let turn):
            terminal.turn = turn
        case .title(let title):
            terminal.title = title
        case .labels(let labels, _):
            terminal.labels = labels
        case .size(let cols, let rows):
            terminal.cols = cols
            terminal.rows = rows
        case .foreground(let foreground):
            terminal.foreground = foreground
        default:
            return .none
        }
        terminals[address] = terminal
        return effect
    }

    // MARK: - Presentation

    struct Row: Equatable, Identifiable {
        let terminal: HerdrCore.Terminal
        let depth: Int
        var id: String { terminal.address }
    }

    /// Parents precede children, oldest sibling first. A child without a listed parent
    /// sits at the top level. Disabling `includeMachines` keeps local rows and only
    /// those added-machine terminals passed in `keeping:`.
    func rows(includeFinished: Bool, includeMachines: Bool = true, keeping open: Set<String> = []) -> [Row] {
        let visible = terminals.values.filter {
            (includeFinished || $0.isLive) && (includeMachines || $0.machine == nil || open.contains($0.address))
        }
        let addresses = Set(visible.map(\.address))
        var children: [String: [HerdrCore.Terminal]] = [:]
        var roots: [HerdrCore.Terminal] = []
        for terminal in visible {
            if let parent = Self.parentAddress(of: terminal), addresses.contains(parent), parent != terminal.address {
                children[parent, default: []].append(terminal)
            } else {
                roots.append(terminal)
            }
        }
        func ordered(_ list: [HerdrCore.Terminal]) -> [HerdrCore.Terminal] {
            list.sorted { lhs, rhs in
                if lhs.created_ms != rhs.created_ms { return lhs.created_ms < rhs.created_ms }
                return lhs.address < rhs.address
            }
        }
        var result: [Row] = []
        var visited: Set<String> = []
        func visit(_ terminal: HerdrCore.Terminal, depth: Int) {
            guard visited.insert(terminal.address).inserted else { return }
            result.append(Row(terminal: terminal, depth: depth))
            for child in ordered(children[terminal.address] ?? []) {
                visit(child, depth: depth + 1)
            }
        }
        for root in ordered(roots) { visit(root, depth: 0) }
        return result
    }

    /// `parent` is as the terminal's own core names it: `t3` for a child of
    /// `box/t7` means `box/t3` from here.
    static func parentAddress(of terminal: HerdrCore.Terminal) -> String? {
        guard let parent = terminal.parent, !parent.isEmpty else { return nil }
        if let machine = terminal.machine, !parent.contains("/") {
            return "\(machine)/\(parent)"
        }
        return parent
    }
}

/// A snapshot can replace both a status event and the event announcing a new
/// layout. Keep the latest transition per terminal until its placement is known.
nonisolated struct HerdrCoreStatusChanges {
    private struct Change {
        let created: Int64
        let machineID: String?
        let state: String
    }

    private var pending: [String: Change] = [:]

    mutating func record(_ terminal: HerdrCore.Terminal, machines: [String: HerdrCore.Machine]) {
        pending[terminal.address] = (terminal.status?.state).map {
            Change(created: terminal.created_ms, machineID: terminal.machine.flatMap { machines[$0]?.id }, state: $0)
        }
    }

    mutating func recordSnapshot(
        from previous: HerdrCoreTerminalStore, to current: HerdrCoreTerminalStore,
        machines: [String: HerdrCore.Machine]
    ) {
        for (address, terminal) in current.terminals {
            // First sightings and reused addresses aren't status transitions.
            guard let old = previous.terminals[address], old.created_ms == terminal.created_ms,
                  old.status?.state != terminal.status?.state else { continue }
            record(terminal, machines: machines)
        }
    }

    mutating func discard(_ address: String) {
        pending.removeValue(forKey: address)
    }

    /// Only delay a change if placement can affect visibility. In particular,
    /// a top-level terminal may finish before an unrelated read completes.
    mutating func takeReady(
        store: HerdrCoreTerminalStore, outline: HerdrCoreOutline, machines: [String: HerdrCore.Machine],
        readingMachines: Bool, readingDocuments: Set<String?>, open: Set<String>
    ) -> [String] {
        guard !pending.isEmpty else { return [] }
        var ready: Set<String> = []
        for (address, change) in pending {
            guard let terminal = store.terminals[address], !open.contains(address),
                  terminal.created_ms == change.created, terminal.status?.state == change.state else {
                discard(address)
                continue
            }
            let machine = terminal.machine.flatMap { machines[$0] }
            // Temporary machines never supply an owner document, even on a machine list refresh.
            if machine?.temporary != true,
               outline.helperVisibility(of: terminal, readingMachines: readingMachines,
                                        readingDocuments: readingDocuments) == .pending { continue }
            discard(address)
            if let id = change.machineID, machine?.id != id { continue }
            ready.insert(address)
        }
        return ready.isEmpty ? [] : outline.addresses.filter { ready.contains($0) }
    }
}
