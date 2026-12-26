//
//  RexModels.swift
//  rootshell
//
//  What a Rex server reports about itself and its sessions: the session
//  list, a session's view (windows, layers, the split tree, blocks) and the
//  results of the calls that set a connection up.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import Foundation

/// A transfer reserves both sessions together so opposite moves can't
/// deadlock. Operations on unrelated sessions can still run concurrently.
@MainActor
final class RexWindowPlacements {
    private var held: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var generation = UUID()

    func contains(_ id: String) -> Bool { held[id] != nil }

    func acquire(_ ids: Set<String>) async throws {
        let generation = self.generation
        while let busy = ids.first(where: { contains($0) }) {
            await withCheckedContinuation { held[busy, default: []].append($0) }
            guard generation == self.generation else { throw RexError.closed }
        }
        try Task.checkCancellation()
        for id in ids { held[id] = [] }
    }

    func release(_ ids: Set<String>) {
        for id in ids {
            for waiter in held.removeValue(forKey: id) ?? [] { waiter.resume() }
        }
    }

    func reset() {
        generation = UUID()
        release(Set(held.keys))
    }
}

nonisolated struct RexSessionSummary: Codable, Hashable, Sendable {
    let sessionId: String
    let label: String
}

/// The server's display order is independent of the order attachments finish.
nonisolated struct RexSessionList {
    private(set) var sessions: [RexSessionSummary] = []
    private(set) var sequence = 0

    var ids: [String] { sessions.map(\.sessionId) }

    /// A list read can race a create, rename or destroy on the event stream.
    mutating func replace(_ list: [RexSessionSummary], at seq: Int) {
        guard seq >= sequence else { return }
        sequence = seq
        sessions = list
    }

    /// Newly created sessions can attach before their creation event arrives.
    func ordered(_ attached: [String]) -> [String] {
        var remaining = Set(attached)
        let known = ids.filter { remaining.remove($0) != nil }
        return known + attached.filter { remaining.remove($0) != nil }
    }

    func missing(excluding open: Set<String>) -> [String] {
        var seen = open
        return ids.filter { seen.insert($0).inserted }
    }

    mutating func moved(_ id: String, before: String?, at seq: Int) -> Bool {
        guard seq > sequence else { return true }
        guard let index = sessions.firstIndex(where: { $0.sessionId == id }) else { return false }
        var list = sessions
        let session = list.remove(at: index)
        if let before {
            guard let destination = list.firstIndex(where: { $0.sessionId == before }) else { return false }
            list.insert(session, at: destination)
        } else {
            list.append(session)
        }
        replace(list, at: seq)
        return true
    }

    /// Keep the same row through reorders, or its position when it disappears.
    func selection(keeping id: String?, from previous: RexSessionList) -> String? {
        guard let id, !sessions.isEmpty else { return sessions.first?.sessionId }
        if sessions.contains(where: { $0.sessionId == id }) { return id }
        let index = previous.sessions.firstIndex { $0.sessionId == id } ?? 0
        return sessions[min(index, sessions.count - 1)].sessionId
    }

    /// Whether window tabs stand in for the gateway's own tab.
    static func hidesGatewayTab(enabled: Bool, isLive: Bool, hasWindowTabs: Bool, isSelected: Bool, isOnlyPane: Bool) -> Bool {
        enabled && isLive && hasWindowTabs && !isSelected && isOnlyPane
    }

    /// Only sessions with projected windows can share a tab group with the
    /// gateway. Preserve the last group when focus leaves the server.
    static func gatewayGroupSession(
        selected: String?, previous: String?, attached: [String], windowCounts: [String: Int]
    ) -> String? {
        func hasWindows(_ id: String) -> Bool { (windowCounts[id] ?? 0) > 0 }
        if let selected, hasWindows(selected) { return selected }
        if let previous, hasWindows(previous) { return previous }
        return attached.first(where: hasWindows)
    }

    func neighbor(of id: String, forward: Bool, wrap: Bool) -> String? {
        guard sessions.count > 1, let index = sessions.firstIndex(where: { $0.sessionId == id }) else { return nil }
        let next = index + (forward ? 1 : -1)
        guard wrap || sessions.indices.contains(next) else { return nil }
        return sessions[(next + sessions.count) % sessions.count].sessionId
    }

    func move(_ id: String, up: Bool) -> RexMoveSession? {
        guard let other = neighbor(of: id, forward: !up, wrap: false) else { return nil }
        return move(id, to: other)
    }

    /// A downward drag lands after the target. Find its successor in the
    /// full server list, including sessions hidden from the sidebar.
    func move(_ id: String, to target: String) -> RexMoveSession? {
        let order = ids
        guard let from = order.firstIndex(of: id), let to = order.firstIndex(of: target),
              from != to else { return nil }
        let before = from < to ? neighbor(of: target, forward: true, wrap: false) : target
        return RexMoveSession(sessionId: id, beforeSessionId: before)
    }
}

/// `[x, y, w, h]` as fractions of the window.
nonisolated struct RexRect: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let unit = RexRect(x: 0, y: 0, width: 1, height: 1)

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ values: [Double]?) {
        guard let values, values.count == 4 else { self = .unit; return }
        self.init(x: values[0], y: values[1], width: values[2], height: values[3])
    }
}

/// A layer's space divided between blocks, as a binary tree of splits.
nonisolated indirect enum RexLayoutNode: Decodable, Equatable, Sendable {
    case block(id: String, rect: RexRect)
    /// `horizontal` puts `before` on the left; otherwise it is on top.
    case split(id: String, horizontal: Bool, ratio: Double, before: RexLayoutNode, after: RexLayoutNode, rect: RexRect)

    private enum CodingKeys: String, CodingKey {
        case rect, blockId, split
    }

    private enum SplitKeys: String, CodingKey {
        case splitId, direction, ratio, before, after
    }

    init(from decoder: Decoder) throws {
        // Match tmux's per-tree limits, counting both splits and leaves.
        var remaining = 2048
        try self.init(from: decoder, depth: 0, remaining: &remaining)
    }

    private init(from decoder: Decoder, depth: Int, remaining: inout Int) throws {
        guard depth < 64, remaining > 0 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Rex layout exceeds depth or node limit"
            ))
        }
        remaining -= 1
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rect = RexRect(try container.decodeIfPresent([Double].self, forKey: .rect))
        if container.contains(.split), try !container.decodeNil(forKey: .split) {
            let split = try container.nestedContainer(keyedBy: SplitKeys.self, forKey: .split)
            // An unknown direction draws as horizontal.
            self = .split(
                id: try split.decodeIfPresent(String.self, forKey: .splitId) ?? "",
                horizontal: try split.decode(String.self, forKey: .direction) != "vertical",
                ratio: try split.decode(Double.self, forKey: .ratio),
                before: try Self(from: split.superDecoder(forKey: .before), depth: depth + 1, remaining: &remaining),
                after: try Self(from: split.superDecoder(forKey: .after), depth: depth + 1, remaining: &remaining),
                rect: rect
            )
        } else if let block = try container.decodeIfPresent(String.self, forKey: .blockId) {
            self = .block(id: block, rect: rect)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .blockId, in: container, debugDescription: "layout node with no block or split")
        }
    }

    /// Block ids in layout order.
    var blockIDs: [String] {
        switch self {
        case .block(let id, _): return [id]
        case .split(_, _, _, let before, let after, _): return before.blockIDs + after.blockIDs
        }
    }

    /// The border of one split: a block on each side of it, and the share
    /// of the split its before side takes.
    struct Border: Equatable, Sendable {
        let horizontal: Bool
        let before: String
        let after: String
        let ratio: Double
    }

    /// Every split's border, placed where panes along the split's direction
    /// all come out the same size.
    var equalBorders: [Border] {
        guard case .split(_, let horizontal, _, let before, let after, _) = self,
              let first = before.blockIDs.last, let second = after.blockIDs.first else { return [] }
        func weight(_ node: RexLayoutNode) -> Double {
            if case .split(_, let direction, _, let before, let after, _) = node, direction == horizontal {
                return weight(before) + weight(after)
            }
            return 1
        }
        let share = weight(before) / (weight(before) + weight(after))
        return [Border(horizontal: horizontal, before: first, after: second, ratio: share)]
            + before.equalBorders + after.equalBorders
    }
}

nonisolated struct RexBlock: Decodable, Equatable, Sendable {
    let blockId: String
    let label: String?
    let creatorName: String?
    let flavor: String?
    let hostId: String?
    let owner: String?

    struct Availability: Decodable, Equatable, Sendable {
        let state: String
        let reason: String?
        let message: String?
    }
    var ui: [String]? = nil
    var availability: Availability? = nil
    var drop: [String]? = nil
    var drag: Bool? = nil
    var host: String? = nil
    var layerId: String? = nil

    var isTerminal: Bool {
        ui?.contains("terminal") ?? (creatorName == Rex.terminalCreator)
    }

    // Availability affects calls and input, not the identity of the pane.
    // The server normally omits the field when the block recovers.
    var isAvailable: Bool { availability == nil || availability?.state == "available" }

    /// A terminal renderer alone does not imply list_dir or download_begin.
    var supportsTerminalFiles: Bool { isAvailable && creatorName == Rex.terminalCreator }

    /// New blocks use the flavor suffix. Clearing a label restores a generated ID.
    var paneLabel: String? {
        guard let label, !label.isEmpty, label != "Block \(blockId.suffix(8))",
              label != flavor?.split(separator: ".").last.map(String.init) else { return nil }
        return label
    }
}

nonisolated struct RexLayer: Decodable, Equatable, Sendable {
    let layerId: String
    let kind: String
    let bounds: RexRect
    let simulatorAspect: Double?
    let isMinimized: Bool
    let layout: RexLayoutNode?
    let blocks: [RexBlock]

    /// A kind this client does not know draws as floating.
    var isTiled: Bool { kind == "tiled" }

    /// A minimized layer may have no live pane title. Skip generated block names here too.
    var fallbackPaneLabel: String? { blocks.lazy.compactMap(\.paneLabel).first }

    private enum CodingKeys: String, CodingKey {
        case layerId, kind, bounds, simulatorAspect, state, layout, blocks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layerId = try container.decodeIfPresent(String.self, forKey: .layerId) ?? ""
        kind = try container.decode(String.self, forKey: .kind)
        bounds = RexRect(try container.decodeIfPresent([Double].self, forKey: .bounds))
        simulatorAspect = try? container.decode(Double.self, forKey: .simulatorAspect)
        isMinimized = try container.decodeIfPresent(String.self, forKey: .state) == "minimized"
        layout = try container.decodeIfPresent(RexLayoutNode.self, forKey: .layout)
        blocks = try container.decodeIfPresent([RexBlock].self, forKey: .blocks) ?? []
    }
}

nonisolated struct RexWindow: Decodable, Equatable, Sendable {
    let windowId: String
    let label: String?
    let focusedBlockId: String?
    let zoomedBlockId: String?
    let tiledZoomedBlockId: String?
    let layers: [RexLayer]

    private enum CodingKeys: String, CodingKey {
        case windowId, label, focusedBlockId, zoomedBlockId, tiledZoomedBlockId, layers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        windowId = try container.decodeIfPresent(String.self, forKey: .windowId) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label)
        focusedBlockId = try container.decodeIfPresent(String.self, forKey: .focusedBlockId)
        zoomedBlockId = try container.decodeIfPresent(String.self, forKey: .zoomedBlockId)
        tiledZoomedBlockId = try container.decodeIfPresent(String.self, forKey: .tiledZoomedBlockId)
        layers = try container.decodeIfPresent([RexLayer].self, forKey: .layers) ?? []
    }

    var tiledLayer: RexLayer? { layers.first(where: \.isTiled) }
    var floatingLayers: [RexLayer] { layers.filter { !$0.isTiled } }
    var blocks: [RexBlock] { layers.flatMap(\.blocks) }

    /// A label the server made up from the window's id rather than one a
    /// person chose.
    var hasDefaultLabel: Bool {
        guard let label, !label.isEmpty else { return true }
        return label.hasPrefix("Window ") && windowId.hasSuffix(String(label.dropFirst("Window ".count)))
    }
}

nonisolated struct RexSessionView: Decodable, Equatable, Sendable {
    let revision: Int
    let sessionId: String
    let label: String?
    let activeWindowId: String?
    let windows: [RexWindow]

    private enum CodingKeys: String, CodingKey {
        case revision, sessionId, label, activeWindowId, windows
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decode(Int.self, forKey: .revision)
        sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label)
        activeWindowId = try container.decodeIfPresent(String.self, forKey: .activeWindowId)
        windows = try container.decodeIfPresent([RexWindow].self, forKey: .windows) ?? []
    }
}

nonisolated enum RexMergePlacement: CaseIterable, Sendable {
    case right, down, floating
}

extension RexSessionView {
    func windowID(after source: String) -> String? {
        guard let index = windows.firstIndex(where: { $0.windowId == source }),
              index + 1 < windows.count else { return nil }
        return windows[index + 1].windowId
    }

    /// Only an explicit merge can empty a window. It must have exactly
    /// one tiled block and no other layers, including minimized ones.
    func movableLayer(for block: String, in source: String, merging: Bool = false) -> RexLayer? {
        guard let origin = windows.first(where: { $0.windowId == source }) else { return nil }
        return origin.layers.first { layer in
            guard !layer.isMinimized, layer.blocks.contains(where: { $0.blockId == block && $0.isTerminal }) else { return false }
            if merging {
                return origin.layers.count == 1 && layer.isTiled && layer.blocks.count == 1
            }
            // Only terminals have a client view. An unsupported block
            // cannot keep the source's projected layout alive.
            if !layer.isTiled && layer.blocks.count != 1 { return false }
            let remaining = layer.isTiled ? layer.blocks : origin.blocks
            return remaining.contains { $0.blockId != block && $0.isTerminal }
        }
    }

    /// Both blocks must still occupy the windows the user chose.
    func paneMove(_ block: String, from source: String, beside anchor: String, in destination: String,
                  stacked: Bool = false, mergingAs placement: RexMergePlacement? = nil)
        -> (move: RexMoveBlock, refloat: RexFloatBlock?)? {
        guard source != destination, block != anchor,
              let layer = movableLayer(for: block, in: source, merging: placement != nil),
              let target = windows.first(where: { $0.windowId == destination }),
              target.tiledLayer?.blocks.contains(where: { $0.blockId == anchor && $0.isTerminal }) == true else { return nil }
        let vertical = placement.map { $0 == .down } ?? stacked
        let move = RexMoveBlock(sessionId: sessionId, blockId: block, anchorBlockId: anchor,
                                direction: vertical ? "vertical" : "horizontal", side: "after")
        if placement == .floating {
            return (move, RexFloatBlock(sessionId: sessionId, blockId: block, bounds: RexFloatBlock.defaultBounds))
        }
        if layer.isTiled { return (move, nil) }
        let box = layer.bounds
        return (move, RexFloatBlock(sessionId: sessionId, blockId: block, bounds: [box.x, box.y, box.width, box.height]))
    }
}

nonisolated struct RexCreatorList: Decodable, Sendable {
    struct Creator: Decodable, Sendable {
        struct Flavor: Decodable, Sendable {
            let flavor: String?
            let ui: [String]?
        }
        let flavors: [Flavor]?
        let availability: RexBlock.Availability?
    }

    let generation: Int?
    let creators: [Creator]?

    var hasFileBrowser: Bool {
        creators?.contains { creator in
            creator.availability == nil && creator.flavors?.contains {
                $0.flavor == RexNewLayout.browserFlavor && $0.ui?.contains("terminal") == true
            } == true
        } == true
    }
}

nonisolated struct RexServerStatus: Decodable, Equatable, Sendable {
    struct Listener: Decodable, Equatable, Sendable {
        let endpoint: String?
        let primary: Bool?
    }

    struct Plugin: Decodable, Equatable, Sendable {
        let name: String
        let availability: RexBlock.Availability?
    }
    struct Network: Decodable, Equatable, Sendable {
        let network: String
        let state: String
    }
    struct Policy: Decodable, Equatable, Sendable {
        let managed: Bool
        let managedBy: String?
    }
    var plugins: [Plugin]? = nil
    var pluginsGeneration: Int? = nil
    var networkPlugins: [Network]? = nil
    var devicePolicy: Policy? = nil

    // Both products use the same protocol and version field.
    // The primary listener remains visible over pairing and tailnet too.
    var listeners: [Listener]? = nil
    var primarySocket: String? {
        guard let endpoint = listeners?.first(where: { $0.primary == true })?.endpoint else { return nil }
        return RexServerLocation.socketPath(from: endpoint)
    }

    var isRootplex: Bool { primarySocket?.hasSuffix("/rootplex/server.sock") == true }

    let instanceId: String
    let hostId: String?
    let sessionCount: Int?
    let apiRevision: Int?
}

nonisolated struct RexDataTicket: Decodable, Equatable, Sendable {
    let sessionId: String
    let blockId: String
    let dataRefId: String
    let ticket: String
    let expiresInMs: Int
}

nonisolated struct RexAttachedSession: Decodable, Equatable, Sendable {
    let session: RexSessionSummary
    let view: RexSessionView
}

nonisolated struct RexBootstrapRequest: Encodable {
    struct TicketKind: Encodable {
        var creatorName = Rex.terminalCreator
        var dataRefId = Rex.terminalDataRef
        var subprotocol = Rex.terminalSubprotocol
    }
    var eventScope = "session"
    var preferredSessionId: String?
    var attachSessionIds: [String]?
    var dataTickets = [TicketKind()]
}

nonisolated struct RexBootstrapResult: Decodable, Sendable {
    struct AttachAll: Decodable, Sendable {
        let sessions: [RexSessionSummary]?
    }
    let clientId: String
    let serverStatus: RexServerStatus
    let attachAll: AttachAll
    let selectedSession: RexAttachedSession?
    let attachedSessions: [RexAttachedSession]?
    let dataTickets: [RexDataTicket]?

    var sessions: [RexSessionSummary] { attachAll.sessions ?? [] }
    /// Every session the call attached, selected or named.
    var attached: [RexAttachedSession] {
        (selectedSession.map { [$0] } ?? []) + (attachedSessions ?? [])
    }
}

nonisolated struct RexAttachResult: Decodable, Sendable {
    let clientId: String?
    let view: RexSessionView
}

nonisolated struct RexTicketResult: Decodable, Sendable {
    let ticket: String
    let expiresInMs: Int
}

/// When the SSH connection carrying a Rex connection counts as lost. A dead
/// one can look open for many minutes; a slow one can say nothing for longer
/// than a new one takes. Times are in seconds.
nonisolated struct RexLinkPolicy: Sendable {
    enum Occasion: Sendable {
        /// The app came back from a suspension.
        case returned
        /// Another network, route or interface.
        case pathChanged
        case inUse
    }

    enum Action: Equatable, Sendable {
        case wait
        /// SSH answers, so only the stream over it is stuck.
        case reopenStream
        case redial
    }

    /// How long the server may lag behind an SSH connection that answers.
    static let streamGrace: TimeInterval = 10
    /// Redials that follow each other this closely, again and again, mean
    /// redialing is not the cure. One alone may be the next network change.
    private static let relapse: TimeInterval = 300

    private var redials = 0
    private var lastRedial: ContinuousClock.Instant?

    mutating func noteRedial(at now: ContinuousClock.Instant) {
        if let lastRedial, lastRedial.duration(to: now) < .seconds(Self.relapse) { redials += 1 } else { redials = 1 }
        lastRedial = now
    }

    /// How much silence means the connection is gone. In use, a short one is
    /// as likely a bad link, which redialing makes worse, over and over.
    func limit(on occasion: Occasion, roundTrip: TimeInterval?, at now: ContinuousClock.Instant) -> TimeInterval {
        let roundTrip = roundTrip ?? 0
        let (base, ceiling) = switch occasion {
        case .returned: (min(max(3, 10 * roundTrip), 15), 15.0)
        case .pathChanged: (min(max(5, 10 * roundTrip), 15), 30.0)
        case .inUse: (min(max(20, 20 * roundTrip), 60), 120.0)
        }
        guard let lastRedial, lastRedial.duration(to: now) < .seconds(Self.relapse) else { return base }
        return min(base * Double(1 << min(redials - 1, 6)), ceiling)
    }

    /// Something has been waiting for an answer for `waiting` seconds. In that
    /// time nothing at all has arrived for `silence`, and nothing on the
    /// stream for `streamSilence`. `sshAnswered` is how long ago SSH answered
    /// a question asked after the wait began.
    func action(
        on occasion: Occasion, waiting: TimeInterval, silence: TimeInterval, streamSilence: TimeInterval,
        sshAnswered: TimeInterval?, roundTrip: TimeInterval?, at now: ContinuousClock.Instant
    ) -> Action {
        if min(waiting, silence) >= limit(on: occasion, roundTrip: roundTrip, at: now) { return .redial }
        if let sshAnswered, min(sshAnswered, streamSilence) >= Self.streamGrace { return .reopenStream }
        return .wait
    }
}

/// What `RexGatewayWatch` knows of a connection, and what it makes of it.
nonisolated struct RexLinkWatch: Sendable {
    typealias Instant = ContinuousClock.Instant

    /// What can be seen at one moment.
    struct Sight: Sendable {
        let now: Instant
        /// Since when the server owes an answer, on an open stream or to an
        /// attempt to connect.
        var waitingSince: Instant?
        var isStream = false
        /// When the stream last brought anything; nil while its reader is
        /// busy with what came.
        var streamHeard: Instant?
        /// When the SSH connection last brought anything, on any channel.
        var sshHeard: Instant?
        var roundTrip: TimeInterval?
    }

    enum Step: Equatable, Sendable {
        /// Ask SSH itself for an answer.
        case ask
        case showWaiting, hideWaiting
        case reopenStream, redial
        /// A connection given up on has come back by itself.
        case resume
    }

    private struct Question: Sendable {
        let asked: Instant
        var answered: Instant?
    }

    private var policy = RexLinkPolicy()
    private var occasion = RexLinkPolicy.Occasion.inUse
    /// Waits and silences count from here at the earliest.
    private var since: Instant
    private var question: Question?
    /// Kept across connections: a new one has not measured its own yet.
    private var roundTrip: TimeInterval?
    private var showsWaiting = false
    private var abandonedAt: Instant?

    /// The pill has a grace of its own on top.
    static let showAfter: TimeInterval = 3.5
    /// An answer this late is worth asking SSH itself.
    static let askAfter: TimeInterval = 2

    init(at now: Instant) { since = now }

    var awaitsSSH: Bool { question != nil && question?.answered == nil }

    /// Another connection, or none: nothing known of the last one applies.
    mutating func startOver(at now: Instant) {
        since = now
        question = nil
        occasion = .inUse
        showsWaiting = false
        abandonedAt = nil
    }

    /// Nothing could have arrived until now.
    mutating func wasSuspended(at now: Instant) { since = now }

    /// Something happened that connections often do not survive. True if it
    /// is worth asking SSH about.
    mutating func check(_ occasion: RexLinkPolicy.Occasion, at now: Instant) -> Bool {
        // Coming back often finds another network too: one question will do.
        if occasion == .pathChanged, self.occasion == .returned, awaitsSSH { return false }
        since = now
        self.occasion = occasion
        return true
    }

    mutating func asked(at now: Instant) { question = Question(asked: now) }

    mutating func answered(askedAt asked: Instant, at now: Instant) {
        guard question?.asked == asked else { return }
        question?.answered = now
        if since <= asked { roundTrip = asked.duration(to: now) / .seconds(1) }
        occasion = .inUse
    }

    /// Nobody will dial a connection given up on: it is the user's to dial
    /// again, or the server's to answer late.
    mutating func abandoned(at now: Instant) { abandonedAt = now }

    mutating func look(_ sight: Sight) -> [Step] {
        let now = sight.now
        func seconds(from start: Instant) -> TimeInterval { start.duration(to: now) / .seconds(1) }
        if let abandonedAt {
            guard let heard = sight.sshHeard, heard > abandonedAt else { return [] }
            startOver(at: now)
            return [.resume]
        }
        let owedBySSH = question.flatMap { $0.answered == nil ? $0.asked : nil }
        guard let began = [sight.waitingSince, owedBySSH].compactMap({ $0 }).min() else {
            defer { showsWaiting = false }
            return showsWaiting ? [.hideWaiting] : []
        }
        let isStream = sight.isStream && sight.waitingSince != nil
        // The answer may be in what the reader is busy with.
        if isStream, sight.streamHeard == nil { return [] }
        var steps: [Step] = []
        let from = max(began, since)
        let waiting = seconds(from: from)
        let streamSilence = seconds(from: max(from, sight.streamHeard ?? from))
        if waiting >= Self.askAfter, !awaitsSSH, question.map({ $0.asked < from }) ?? true { steps.append(.ask) }
        if isStream, streamSilence >= Self.showAfter, !showsWaiting {
            showsWaiting = true
            steps.append(.showWaiting)
        }
        var sshAnswered: TimeInterval?
        if isStream, let question, question.asked >= from { sshAnswered = question.answered.map(seconds) }
        switch policy.action(
            on: occasion, waiting: waiting, silence: seconds(from: max(from, sight.sshHeard ?? from)),
            streamSilence: streamSilence, sshAnswered: sshAnswered,
            roundTrip: [sight.roundTrip, roundTrip].compactMap { $0 }.max(), at: now) {
        case .wait:
            break
        case .reopenStream:
            since = now
            // The pill tells of the new connection from here on.
            showsWaiting = false
            steps.append(.reopenStream)
        case .redial:
            policy.noteRedial(at: now)
            startOver(at: now)
            steps = [.redial]
        }
        return steps
    }
}
