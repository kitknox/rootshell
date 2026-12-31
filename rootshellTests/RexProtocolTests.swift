import CryptoKit
import Foundation
import os
import XCTest

/// In-memory Rex server end of a byte pipe: the test feeds what the server
/// would send and reads back everything the client wrote.
private actor FakeRexPipe: AsyncBytePipe {
    private var inbound: [Data] = []
    private var readers: [CheckedContinuation<Data?, Error>] = []
    private var closed = false
    private(set) var written = Data()
    /// Writes fail while reads still wait, as on a link that broke one way.
    private var writesFail = false
    /// Writes neither finish nor fail until the pipe closes, as on a dead link.
    private var writesStall = false
    private var stalled: [CheckedContinuation<Void, Error>] = []
    /// Every write takes this long, and is lost if the pipe closes meanwhile.
    private var writeDelay: Duration?
    var isClosed: Bool { closed }
    private var writeWaiters: [(Int, CheckedContinuation<Void, Error>)] = []

    func feed(_ data: Data) {
        if let reader = readers.first {
            readers.removeFirst()
            reader.resume(returning: data)
        } else {
            inbound.append(data)
        }
    }

    func finish() {
        closed = true
        for reader in readers { reader.resume(returning: nil) }
        readers.removeAll()
        for (_, waiter) in writeWaiters { waiter.resume(throwing: RexError.closed) }
        writeWaiters.removeAll()
        for write in stalled { write.resume(throwing: RexError.closed) }
        stalled.removeAll()
    }

    func stallWrites() { writesStall = true }
    func slowWrites(_ delay: Duration) { writeDelay = delay }

    func read(maxBytes: Int) async throws -> Data? {
        if !inbound.isEmpty { return inbound.removeFirst() }
        if closed { return nil }
        return try await withCheckedThrowingContinuation { readers.append($0) }
    }

    func failWrites() {
        writesFail = true
    }

    func write(_ data: Data) async throws {
        guard !closed, !writesFail else { throw RexError.closed }
        if writesStall { return try await withCheckedThrowingContinuation { stalled.append($0) } }
        if let writeDelay {
            try await Task.sleep(for: writeDelay)
            guard !closed else { throw RexError.closed }
        }
        written.append(data)
        let ready = writeWaiters.filter { written.count >= $0.0 }
        writeWaiters.removeAll { written.count >= $0.0 }
        for (_, waiter) in ready { waiter.resume() }
    }

    func close() async {
        finish()
    }

    /// Waits until at least `count` bytes were written; throws once closed.
    func waitForWritten(_ count: Int) async throws {
        if written.count >= count { return }
        guard !closed else { throw RexError.closed }
        try await withCheckedThrowingContinuation { writeWaiters.append((count, $0)) }
    }

    /// Everything written from `offset` on.
    func written(from offset: Int) -> Data {
        Data(written.dropFirst(offset))
    }
}

/// An unmasked frame, as a server sends it.
private func serverFrame(_ opcode: UInt8, _ payload: Data, fin: Bool = true) -> Data {
    var frame = Data([(fin ? 0x80 : 0) | opcode])
    if payload.count < 126 {
        frame.append(UInt8(payload.count))
    } else {
        frame.append(126)
        frame.append(UInt8(payload.count >> 8))
        frame.append(UInt8(payload.count & 0xFF))
    }
    frame.append(payload)
    return frame
}

/// The payloads of the masked frames a client wrote.
private func clientFrames(_ data: Data) -> [(opcode: UInt8, payload: Data)] {
    let bytes = [UInt8](data)
    var frames: [(UInt8, Data)] = []
    var index = 0
    while index + 6 <= bytes.count {
        let opcode = bytes[index] & 0x0F
        var length = Int(bytes[index + 1] & 0x7F)
        var header = 2
        if length == 126 {
            length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            header = 4
        }
        let mask = Array(bytes[(index + header)..<(index + header + 4)])
        let start = index + header + 4
        guard start + length <= bytes.count else { break }
        let payload = (0..<length).map { bytes[start + $0] ^ mask[$0 & 3] }
        frames.append((opcode, Data(payload)))
        index = start + length
    }
    return frames
}

/// Answers the upgrade request on `pipe` and returns its length.
private func acceptUpgrade(on pipe: FakeRexPipe, subprotocol: String) async throws -> Int {
    // A fresh pipe: the request may already be written in full by now.
    try await pipe.waitForWritten(1)
    var request = String(decoding: await pipe.written, as: UTF8.self)
    while !request.contains("\r\n\r\n") {
        try await pipe.waitForWritten(await pipe.written.count + 1)
        request = String(decoding: await pipe.written, as: UTF8.self)
    }
    let key = request.components(separatedBy: "\r\n")
        .first { $0.lowercased().hasPrefix("sec-websocket-key:") }!
        .split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
    let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
    await pipe.feed(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\nSec-WebSocket-Protocol: \(subprotocol)\r\n\r\n".utf8))
    return request.utf8.count
}

/// A control channel on a fresh fake pipe, past its welcome. `offset` is
/// how much the client had written by then.
private func openControlChannel(maxMessageBytes: Int = 1048576, revision: Int = 31) async throws -> (pipe: FakeRexPipe, channel: RexControlChannel, offset: Int) {
    let pipe = FakeRexPipe()
    async let opening = RexWebSocket.connect(
        pipe: pipe, host: "rex", path: "/api/control", subprotocol: Rex.controlSubprotocol)
    let upgrade = try await acceptUpgrade(on: pipe, subprotocol: Rex.controlSubprotocol)
    let socket = try await opening
    let hello = RexHello(
        apiRevision: Rex.apiRevision, apiMinRevision: Rex.minimumRevision,
        client: RexClientInfo(platform: "ios", name: "rootshell", version: "1.0", label: nil))
    async let channelOpening = RexControlChannel.open(socket: socket, hello: hello, onClose: { _ in })
    try await pipe.waitForWritten(upgrade + 8)
    await pipe.feed(serverFrame(1, Data(#"{"type":"welcome","protocol":"rex.control.v1","limits":{"max_message_bytes":\#(maxMessageBytes)},"client":{"id":"client:c","reconnect_token":"tok"},"api_revision":\#(revision),"api_server_revision":99}"#.utf8)))
    let channel = try await channelOpening
    return (pipe, channel, await pipe.written.count)
}

/// The requests among what the client wrote from `offset` on.
private func sentRequests(_ pipe: FakeRexPipe, from offset: Int) async throws -> [[String: Any]] {
    try clientFrames(await pipe.written(from: offset)).filter { $0.opcode == 1 }.map {
        try XCTUnwrap(JSONSerialization.jsonObject(with: $0.payload) as? [String: Any])
    }
}

final class RexSessionManagementTests: XCTestCase {
    private func summaries(_ ids: [String]) -> [RexSessionSummary] {
        ids.map { RexSessionSummary(sessionId: $0, label: $0.uppercased()) }
    }

    func testDisclosurePreservesOtherServersAndLocalGroups() {
        var collapsed: Set<String> = ["local", "other-server", "a"]
        let gateway = UUID()
        func apply(_ action: RexClientAction, to target: String) {
            RexSessionDisclosureChange(gateway: gateway, action: action, target: target, groups: ["a", "b", "c"])
                .apply(to: &collapsed)
        }
        apply(.collapseOthers, to: "a")
        XCTAssertEqual(collapsed, ["local", "other-server", "b", "c"])
        apply(.expandSession, to: "b")
        apply(.collapseSession, to: "a")
        XCTAssertEqual(collapsed, ["local", "other-server", "a", "c"])
    }

    func testHistoryMergeDistinguishesMissingModeFromExplicitServerDefault() {
        for mode in [RexSessionJoinMode.all, .preferred] {
            XCTAssertEqual(RexSessionJoinMode.merged(local: mode, remote: nil, remoteAutoEnable: nil), mode)
            XCTAssertEqual(RexSessionJoinMode.merged(local: mode, remote: nil, remoteAutoEnable: true), mode)
            XCTAssertEqual(RexSessionJoinMode.merged(local: mode, remote: .server, remoteAutoEnable: true), .server)
            XCTAssertNil(RexSessionJoinMode.merged(local: mode, remote: mode, remoteAutoEnable: false))
        }
    }

    @MainActor
    func testNewWindowWaitsForTransferWithoutBlockingUnrelatedSessions() async throws {
        let placements = RexWindowPlacements()
        try await placements.acquire(["source", "destination"])
        try await placements.acquire(["unrelated"])
        // On the main actor this can run only once the second acquire yields.
        let transfer = Task { @MainActor in
            XCTAssertTrue(placements.contains("source"))
            placements.release(["source", "destination"])
        }
        try await placements.acquire(["source"])
        XCTAssertFalse(placements.contains("destination"))
        await transfer.value
        XCTAssertTrue(placements.contains("source"))
        placements.release(["source"])
        XCTAssertFalse(placements.contains("source"))
        XCTAssertTrue(placements.contains("unrelated"))
    }

    @MainActor
    func testResetRejectsQueuedPlacementsFromPreviousConnection() async throws {
        let placements = RexWindowPlacements()
        try await placements.acquire(["a"])
        let reset = Task { @MainActor in placements.reset() }
        do {
            try await placements.acquire(["a", "b"])
            XCTFail("A queued transfer survived its connection")
        } catch RexError.closed {}
        await reset.value
        XCTAssertFalse(placements.contains("a"))
        XCTAssertFalse(placements.contains("b"))
    }

    func testProfileJoinModeOverridesOnlyAutomaticJoins() throws {
        for preference in [true, false] {
            XCTAssertEqual(RexSessionJoinMode.server.joinsAll(serverPreference: preference), preference)
            XCTAssertTrue(RexSessionJoinMode.all.joinsAll(serverPreference: preference))
            XCTAssertFalse(RexSessionJoinMode.preferred.joinsAll(serverPreference: preference))
        }
        struct Profile: Codable { var rexSessionJoinMode: RexSessionJoinMode? }
        let legacy = try JSONDecoder().decode(Profile.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.rexSessionJoinMode ?? .server, .server)
        for mode in [RexSessionJoinMode.server, .preferred, .all] {
            let data = try JSONEncoder().encode(Profile(rexSessionJoinMode: mode))
            XCTAssertEqual(try JSONDecoder().decode(Profile.self, from: data).rexSessionJoinMode, mode)
        }
    }

    func testJoinAllKeepsPreferredAndSkipsPendingSessions() throws {
        let json = """
        {"client_id":"c","server_status":{"instance_id":"i"},
         "attach_all":{"sessions":[{"session_id":"a","label":"A"},{"session_id":"b","label":"B"},
            {"session_id":"c","label":"C"},{"session_id":"d","label":"D"},{"session_id":"e","label":"E"}]},
         "selected_session":{"session":{"session_id":"c","label":"C"},
            "view":{"revision":1,"session_id":"c","label":"C","windows":[]}}}
        """
        let boot = try Rex.decoder.decode(RexBootstrapResult.self, from: Data(json.utf8))
        let list = RexSessionList(sessions: boot.sessions)
        let showing = Set(boot.attached.map(\.view.sessionId))
        XCTAssertEqual(list.missing(excluding: showing), ["a", "b", "d", "e"])
        XCTAssertEqual(list.missing(excluding: showing.union(["a", "e"])), ["b", "d"])
        XCTAssertTrue(list.missing(excluding: Set(list.ids)).isEmpty)
        XCTAssertEqual(list.ordered(["c", "e", "b", "a", "d"]), list.ids)
    }

    func testRefreshRespectsDetachAndStaleReadsCannotUndoChanges() {
        var list = RexSessionList(sessions: summaries(["a", "b"]), sequence: 5)
        let previous = Set(list.ids)
        list.replace(summaries(["a", "c", "d"]), at: 9)
        list.replace(summaries(["b"]), at: 8)
        // A refresh picks up new sessions. A reconnect or explicit Join All
        // also picks up the previously detached a.
        XCTAssertEqual(list.missing(excluding: previous.union(["d"])), ["c"])
        XCTAssertEqual(list.missing(excluding: ["d"]), ["a", "c"])
        XCTAssertEqual(list.ordered(["d", "e", "c", "e"]), ["c", "d", "e"])
    }

    func testGatewaySelectionFollowsSessionThenNearestRow() {
        let empty = RexSessionList()
        let original = RexSessionList(sessions: summaries(["a", "b", "c"]))
        let reordered = RexSessionList(sessions: summaries(["c", "a", "b"]))
        let remaining = RexSessionList(sessions: summaries(["a", "c"]))
        XCTAssertEqual(original.selection(keeping: nil, from: empty), "a")
        XCTAssertEqual(reordered.selection(keeping: "b", from: original), "b")
        XCTAssertEqual(remaining.selection(keeping: "b", from: original), "c")
        XCTAssertEqual(remaining.selection(keeping: "b", from: reordered), "c")
        XCTAssertNil(empty.selection(keeping: "a", from: remaining))
    }

    func testGatewayFollowsLastActiveSessionWithWindows() {
        func group(_ selected: String?, _ previous: String?, _ counts: [String: Int]) -> String? {
            RexSessionList.gatewayGroupSession(
                selected: selected, previous: previous, attached: ["empty", "a", "b"], windowCounts: counts)
        }
        let counts = ["empty": 0, "a": 2, "b": 1]
        XCTAssertEqual(group(nil, nil, counts), "a")
        XCTAssertEqual(group("b", "a", counts), "b")
        XCTAssertEqual(group(nil, "b", counts), "b")
        XCTAssertEqual(group(nil, "b", ["a": 2]), "a")
        XCTAssertNil(group(nil, "a", ["a": 0]))
    }

    func testGatewayTabHidesOnlyWhileWindowTabsStandInForIt() {
        func hides(enabled: Bool = true, isLive: Bool = true, hasWindowTabs: Bool = true,
                   isSelected: Bool = false, isOnlyPane: Bool = true) -> Bool {
            RexSessionList.hidesGatewayTab(enabled: enabled, isLive: isLive, hasWindowTabs: hasWindowTabs,
                                           isSelected: isSelected, isOnlyPane: isOnlyPane)
        }
        XCTAssertTrue(hides())
        XCTAssertFalse(hides(enabled: false))
        XCTAssertFalse(hides(isLive: false))
        XCTAssertFalse(hides(hasWindowTabs: false))
        XCTAssertFalse(hides(isSelected: true))
        XCTAssertFalse(hides(isOnlyPane: false))
    }

    func testSessionDragUsesServerOrder() throws {
        var list = RexSessionList(sessions: summaries(["a", "b", "c", "hidden", "d"]))
        XCTAssertNil(list.move("a", to: "a"))
        XCTAssertNil(list.move("gone", to: "b"))
        XCTAssertNil(list.move("a", to: "gone"))
        let move = try XCTUnwrap(list.move("a", to: "c"))
        XCTAssertEqual(move.beforeSessionId, "hidden")
        XCTAssertTrue(list.moved(move.sessionId, before: move.beforeSessionId, at: 1))
        XCTAssertEqual(list.ids, ["b", "c", "a", "hidden", "d"])
        XCTAssertEqual(list.move("d", to: "b"), RexMoveSession(sessionId: "d", beforeSessionId: "b"))
        XCTAssertEqual(list.move("b", to: "d"), RexMoveSession(sessionId: "b", beforeSessionId: nil))
    }

    func testSessionNavigationAndServerMoves() throws {
        var list = RexSessionList(sessions: summaries(["a", "b", "c"]))
        XCTAssertEqual(list.neighbor(of: "a", forward: false, wrap: true), "c")
        XCTAssertEqual(list.neighbor(of: "c", forward: true, wrap: true), "a")
        XCTAssertNil(list.neighbor(of: "c", forward: true, wrap: false))
        XCTAssertNil(list.move("a", up: true))
        XCTAssertNil(list.move("c", up: false))
        XCTAssertEqual(list.move("b", up: true), RexMoveSession(sessionId: "b", beforeSessionId: "a"))
        XCTAssertEqual(list.move("a", up: false), RexMoveSession(sessionId: "a", beforeSessionId: "c"))
        let move = try XCTUnwrap(list.move("b", up: false))
        XCTAssertNil(move.beforeSessionId)
        XCTAssertTrue(list.moved(move.sessionId, before: move.beforeSessionId, at: 7))
        XCTAssertEqual(list.ids, ["a", "c", "b"])
        XCTAssertTrue(list.moved("b", before: "a", at: 8))
        XCTAssertTrue(list.moved("a", before: "b", at: 6))
        XCTAssertFalse(list.moved("b", before: "gone", at: 9))
        XCTAssertEqual(list.ordered(["c", "b"]), ["b", "c"])
        XCTAssertEqual(list.ids, ["b", "a", "c"])
    }

    func testSessionActionsAndWireArguments() throws {
        let actions = RexKeymapRequest().actions
        let names = Set(actions.map(\.name))
        for action in ["new", "new.on_host", "switch", "select", "next", "previous", "rename", "close",
                       "undo_close", "refresh", "collapse", "expand", "collapse_others"] {
            XCTAssertTrue(names.contains("session." + action), action)
        }
        XCTAssertTrue(names.contains("client.tab.move_to_previous_session"))
        XCTAssertTrue(names.contains("client.tab.move_to_next_session"))
        for action in ["increase", "decrease", "reset"] {
            XCTAssertTrue(names.contains("client.font." + action), action)
            XCTAssertFalse(RexBoundAction.needsRemoteControl("client.font." + action))
        }
        XCTAssertEqual(RexClientAction.selectSession.info.args?.required, ["session_id"])
        XCTAssertNotNil(RexClientAction.selectSession.info.args?.properties["window_id"])
        XCTAssertEqual(RexClientAction.collapseOthers.info.args?.required, [])
        let move = RexMoveSession(sessionId: "a", beforeSessionId: nil)
        let payload = try JSONSerialization.jsonObject(with: Rex.encoder.encode(move))
        XCTAssertEqual(payload as? [String: String], ["session_id": "a"])
        let transfer = RexTransferWindow(sessionId: "a", windowId: "w", toSessionId: "b")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(transfer)) as? [String: Any])
        XCTAssertEqual(encoded["to_session_id"] as? String, "b")
        XCTAssertEqual(encoded["window_id"] as? String, "w")
        XCTAssertEqual(encoded["focus"] as? Bool, true)
    }
}

final class RexProtocolTests: XCTestCase {
    func testSimulatorMoveExpiresOnPlacementOrViewportChange() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let original = CGRect(x: 0.63, y: 0.05, width: 0.35, height: 0.9)
        let move = PendingFloatingMove(frame: CGRect(x: 630, y: 40, width: 350, height: 720),
                                       original: original, aspect: 0.46, bounds: bounds)
        XCTAssertTrue(move.applies(to: original, aspect: 0.46, in: bounds))
        XCTAssertFalse(move.applies(to: original, aspect: 0.46, in: bounds.insetBy(dx: 0, dy: 100)))
        XCTAssertFalse(move.applies(to: original, aspect: nil, in: bounds))
        XCTAssertFalse(move.applies(to: original.offsetBy(dx: -0.1, dy: 0), aspect: 0.46, in: bounds))
    }

    func testSimulatorFloatSizing() throws {
        let layer = try Rex.decoder.decode(RexLayer.self, from: Data(#"{"kind":"floating","simulator_aspect":0.5}"#.utf8))
        XCTAssertEqual(layer.simulatorAspect, 0.5)
        let legacy = try Rex.decoder.decode(RexLayer.self, from: Data(#"{"kind":"floating"}"#.utf8))
        XCTAssertNil(legacy.simulatorAspect)
        let bounds = CGRect(x: 10, y: 20, width: 1200, height: 800)
        func fit(_ aspect: Double, in area: CGRect) -> CGRect? {
            RexGridPolicy.simulatorFrame(aspect: aspect, bounds: area, chrome: CGSize(width: 12, height: 8),
                                         rowHeight: 18, header: 34, minimum: CGSize(width: 220, height: 120))
        }
        for aspect in [0.46, 0.75, 1, 1.33, 2.17] {
            let card = try XCTUnwrap(fit(aspect, in: bounds))
            XCTAssertEqual(card.maxX, 1186)
            XCTAssertEqual(card.midY, bounds.midY, accuracy: 0.5)
            XCTAssertEqual((card.width - 12) / (card.height - 60), aspect, accuracy: 0.01)
            XCTAssertTrue(card.width == 720 || card.height == 720)
            XCTAssertTrue(bounds.contains(card))
        }
        let small = CGRect(x: 0, y: 0, width: 180, height: 100)
        XCTAssertEqual(fit(0.46, in: small), small)
        XCTAssertNil(fit(0, in: bounds))
        XCTAssertNil(fit(.infinity, in: bounds))
    }


    // MARK: - Stream parser

    private let nonce: UInt64 = 751576704500644433

    /// What follows a block's snapshot. Ghostty reads the snapshot itself
    /// and says where it ends.
    private var sampleStream: (bytes: Data, parts: [RexStreamPart]) {
        let resize = Data("\u{1B}_rex1;\(nonce);{\"type\":\"resize\",\"cols\":80,\"rows\":24,\"cell_width_px\":8,\"cell_height_px\":16,\"owner\":null}\u{1B}\\".utf8)
        let foreign = Data("\u{1B}_rex1;42;{\"type\":\"resize\"}\u{1B}\\".utf8)
        let body = Data("hello \u{1B}[31mred\u{1B}[0m ".utf8)
        let exited = Data("\u{1B}_rex1;\(nonce);{\"type\":\"child_exited\",\"exit_code\":3}\u{1B}\\".utf8)
        return (
            resize + body + foreign + Data("tail".utf8) + exited,
            [
                .message(.resize(cols: 80, rows: 24, cellWidthPx: 8, cellHeightPx: 16, owner: nil)),
                .output(body + foreign + Data("tail".utf8)),
                .message(.childExited(code: 3)),
            ]
        )
    }

    private func parse(_ stream: Data, chunk: Int) throws -> [RexStreamPart] {
        var parser = RexTerminalStreamParser(nonce: nonce)
        var parts: [RexStreamPart] = []
        var offset = 0
        while offset < stream.count {
            let count = min(chunk, stream.count - offset)
            for part in parser.feed(Data(stream[offset..<(offset + count)])) {
                if case .output(let more) = part, case .output(let sofar)? = parts.last {
                    parts[parts.count - 1] = .output(sofar + more)
                } else {
                    parts.append(part)
                }
            }
            offset += count
        }
        return parts
    }

    func testStreamSplitsTheSameAtEveryChunkSize() throws {
        let sample = sampleStream
        for chunk in [1, 2, 3, 7, 16, 61, sample.bytes.count] {
            XCTAssertEqual(try parse(sample.bytes, chunk: chunk), sample.parts, "chunk size \(chunk)")
        }
    }

    func testPlainOutputPassesThrough() {
        var parser = RexTerminalStreamParser(nonce: nonce)
        XCTAssertEqual(parser.feed(Data("plain".utf8)), [.output(Data("plain".utf8))])
    }

    // MARK: - Typed input

    func testTypedBytesBecomeKeys() {
        XCTAssertEqual(RexTypedInput.items(for: Data("ls -la".utf8)), [.key(.text("ls -la"))])
        XCTAssertEqual(
            RexTypedInput.items(for: Data("a\rb".utf8)),
            [.key(.text("a")), .key(.named("enter")), .key(.text("b"))])
        XCTAssertEqual(RexTypedInput.items(for: Data("\u{1b}[A".utf8)), [.key(.named("arrow_up"))])
        XCTAssertEqual(
            RexTypedInput.items(for: Data("\u{1b}OB\u{7f}".utf8)),
            [.key(.named("arrow_down")), .key(.named("backspace"))])
        XCTAssertEqual(RexTypedInput.items(for: Data("\u{1b}".utf8)), [.key(.named("escape"))])
        var interrupt = RexKey.named("key_c", mods: "ctrl")
        interrupt.unshiftedCodepoint = 99
        XCTAssertEqual(RexTypedInput.items(for: Data([0x03])), [.key(interrupt)])
    }

    func testAnUnknownSequenceTakesTheRestAsBytes() {
        XCTAssertEqual(
            RexTypedInput.items(for: Data("x\u{1b}[200~p".utf8)),
            [.key(.text("x")), .write(Data("\u{1b}[200~p".utf8))])
    }

    func testKeyNamesAndMods() {
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x04), "key_a")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x1D), "key_z")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x1E), "digit_1")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x27), "digit_0")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x45), "f12")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x68), "f13")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0x52), "arrow_up")
        XCTAssertEqual(RexKeyNames.name(hidUsage: 0xFFFF), "unidentified")
        XCTAssertEqual(RexKeyMods(shift: true, ctrl: true, commandRight: true).wire, "shift+ctrl+super_side")
        XCTAssertEqual(RexKeyMods().wire, "")
    }

    func testRepliesAreStrippedOneSequenceAtATime() {
        let mixed = Data("\u{1b}[?62;c\u{1b}[200~hi\u{1b}[201~\u{1b}[I\u{1b}]11;rgb:0/0/0\u{07}\u{1b}[<0;3;4M".utf8)
        XCTAssertEqual(
            HerdrReplyFilter.strippingAutomaticReplies(mixed),
            Data("\u{1b}[200~hi\u{1b}[201~\u{1b}[<0;3;4M".utf8))
        XCTAssertEqual(HerdrReplyFilter.strippingAutomaticReplies(Data("\u{1b}[24;80R".utf8)), Data())
    }

    // MARK: - Wire

    func testRevisionNegotiationAndClose() async throws {
        for revision in [31, 32, 33, 57] {
            let (_, channel, _) = try await openControlChannel(revision: revision)
            defer { channel.close() }
            XCTAssertEqual(channel.welcome.apiServerRevision, 99)
            XCTAssertEqual(channel.revision, revision)
            for undo in [true, false] {
                let close = channel.closePayload(sessionId: "s", blockId: "b", undoable: undo)
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(close)) as? [String: Any])
                XCTAssertEqual(payload["undoable"] as? Bool, revision < 33 ? undo : nil)
                XCTAssertEqual(payload["undoable_for_secs"] as? Int, revision >= 33 ? (undo ? 60 : 0) : nil)
            }
        }
        for revision in [30, 58] {
            do {
                _ = try await openControlChannel(revision: revision)
                XCTFail("Accepted an out-of-range revision")
            } catch RexError.incompatible {}
        }
    }

    func testNewShellInheritsOnlyExplicitBlockHost() throws {
        for host in [nil, "host:remote"] {
            let layout = RexNewLayout.shell(cwd: "/work", host: host)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(layout)) as? [String: Any])
            let block = try XCTUnwrap(json["block"] as? [String: Any])
            XCTAssertEqual(block["host"] as? String, host)
        }
    }

    func testBrowserRequiresAnAvailableTerminalFlavor() throws {
        let json = #"{"generation":5,"creators":[{"flavors":[{"flavor":"com.superlogical.fs.browser","ui":["terminal"]}]}]}"#
        let list = try Rex.decoder.decode(RexCreatorList.self, from: Data(json.utf8))
        XCTAssertTrue(list.hasFileBrowser)
        let unsupported = json.replacingOccurrences(of: "terminal", with: "unknown")
        XCTAssertFalse(try Rex.decoder.decode(RexCreatorList.self, from: Data(unsupported.utf8)).hasFileBrowser)
        let layout = RexNewLayout.fileBrowser(directory: "/work")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(layout)) as? [String: Any])
        let block = try XCTUnwrap(payload["block"] as? [String: Any])
        XCTAssertEqual(block["flavor"] as? String, RexNewLayout.browserFlavor)
        XCTAssertEqual(block["options"] as? [String: String], ["working_dir": "/work"])
    }

    func testBlockTerminalCapability() throws {
        func terminal(_ fields: String) throws -> Bool {
            let json = #"{"block_id":"b",\#(fields)}"#
            return try Rex.decoder.decode(RexBlock.self, from: Data(json.utf8)).isTerminal
        }
        XCTAssertTrue(try terminal(#""creator_name":"com.superlogical.terminal""#))
        XCTAssertTrue(try terminal(#""creator_name":"com.superlogical.fs","ui":["future","terminal"]"#))
        XCTAssertTrue(try terminal(#""ui":["terminal"],"availability":{"state":"unavailable"}"#))
        for state in ["starting", "unavailable", "future", "available"] {
            let json = #"{"block_id":"b","ui":["terminal"],"availability":{"state":"\#(state)"}}"#
            let block = try Rex.decoder.decode(RexBlock.self, from: Data(json.utf8))
            XCTAssertEqual(block.isAvailable, state == "available")
        }
        XCTAssertFalse(try terminal(#""ui":["future"]"#))
    }

    func testAvailabilityAndNetworkEvents() throws {
        XCTAssertTrue(RexSessionEvent.blockAvailabilityChanged.requiresViewRefresh)
        XCTAssertTrue(RexSessionEvent.viewChanged(revision: 3).requiresViewRefresh)
        XCTAssertFalse(RexSessionEvent.blockClosed(blockID: "b").requiresViewRefresh)
        for name in ["plugins_changed", "network_plugins_changed"] {
            let event = try RexEvent(envelope: ["type": name, "payload": ["generation": 2]])
            guard case .statusChanged(let generation) = event else { return XCTFail() }
            XCTAssertEqual(generation, name == "plugins_changed" ? 2 : nil)
        }
    }

    func testHelloStaysUnderTheSizeLimit() throws {
        let hello = RexHello(
            apiRevision: Rex.apiRevision,
            apiMinRevision: Rex.minimumRevision,
            client: RexClientInfo(platform: "ios", name: "rootshell", version: "1.0", label: String(repeating: "x", count: 900)),
            reconnectToken: String(repeating: "t", count: 40))
        let data = try hello.encoded()
        XCTAssertLessThan(data.count, Rex.maxHelloBytes)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "hello")
        XCTAssertEqual(object["api_min_revision"] as? Int, 31)
        XCTAssertEqual(object["api_revision"] as? Int, Rex.apiRevision)
        XCTAssertEqual(object["reconnect_token"] as? String, String(repeating: "t", count: 40))
    }

    func testPaneLabelTargetsBlockAndIgnoresAutomaticNames() throws {
        let request = RexSetBlockLabel(sessionId: "s", blockId: "block:12345678", label: "Compiler")
        let payload = try JSONSerialization.jsonObject(with: Rex.encoder.encode(request))
        XCTAssertEqual(payload as? [String: String], [
            "session_id": "s", "block_id": "block:12345678", "label": "Compiler"
        ])
        func paneLabel(_ name: String) -> String? {
            RexBlock(blockId: request.blockId, label: name, creatorName: Rex.terminalCreator,
                     flavor: Rex.terminalCreator + ".shell", hostId: nil, owner: nil).paneLabel
        }
        XCTAssertEqual(paneLabel("Compiler"), "Compiler")
        XCTAssertNil(paneLabel("shell"))
        XCTAssertNil(paneLabel("Block 12345678"))
        XCTAssertNil(paneLabel(""))
    }

    func testMinimizedLayerFallbackSkipsGeneratedBlockNames() throws {
        let json = #"""
        [{"kind":"floating","state":"minimized","blocks":[
          {"block_id":"block:12345678","label":"Block 12345678"}]},
         {"kind":"floating","state":"minimized","blocks":[
          {"block_id":"block:a","flavor":"com.superlogical.terminal.shell","label":"shell"},
          {"block_id":"block:b","label":"iPhone Duo · iOS 27.0"}]}]
        """#
        let layers = try Rex.decoder.decode([RexLayer].self, from: Data(json.utf8))
        XCTAssertNil(layers[0].fallbackPaneLabel)
        XCTAssertEqual(layers[1].fallbackPaneLabel, "iPhone Duo · iOS 27.0")
    }

    func testPaneMovesPreserveFloatingBoundsAndRequireLivePlacements() throws {
        let json = #"""
        {"revision":1,"session_id":"s","windows":[
          {"window_id":"one","layers":[
            {"kind":"tiled","blocks":[{"block_id":"a","creator_name":"com.superlogical.terminal"},{"block_id":"b","creator_name":"com.superlogical.terminal"}]},
            {"kind":"floating","bounds":[0.12,0.18,0.6,0.5],"blocks":[{"block_id":"card","creator_name":"com.superlogical.terminal"}]},
            {"kind":"floating","state":"minimized","blocks":[{"block_id":"hidden","creator_name":"com.superlogical.terminal"}]},
            {"kind":"floating","blocks":[{"block_id":"c","creator_name":"com.superlogical.terminal"},{"block_id":"d","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"two","layers":[{"kind":"tiled","blocks":[{"block_id":"anchor","creator_name":"com.superlogical.terminal"}]}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        let card = try XCTUnwrap(view.paneMove("card", from: "one", beside: "anchor", in: "two"))
        XCTAssertEqual(card.move.anchorBlockId, "anchor")
        XCTAssertEqual(card.move.blockId, "card")
        XCTAssertEqual(card.refloat?.blockId, "card")
        XCTAssertEqual(card.refloat?.bounds, [0.12, 0.18, 0.6, 0.5])
        XCTAssertEqual(card.move.direction, "horizontal")
        let tile = try XCTUnwrap(view.paneMove("a", from: "one", beside: "anchor", in: "two", stacked: true))
        XCTAssertNil(tile.refloat)
        XCTAssertEqual(tile.move.direction, "vertical")
        XCTAssertEqual(tile.move.side, "after")
        for invalid in ["hidden", "c", "gone", "anchor"] {
            XCTAssertNil(view.paneMove(invalid, from: "one", beside: "anchor", in: "two"))
        }
        XCTAssertNil(view.paneMove("card", from: "one", beside: "b", in: "two"))
        XCTAssertNil(view.paneMove("anchor", from: "two", beside: "b", in: "one"))
        XCTAssertNil(view.paneMove("a", from: "one", beside: "b", in: "one"))
    }

    func testMergeOnlyEmptiesAStandaloneTabAndKeepsTheOriginalBlock() throws {
        let json = #"""
        {"revision":1,"session_id":"s","windows":[
          {"window_id":"solo","layers":[{"kind":"tiled","blocks":[{"block_id":"p","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"dest","layers":[{"kind":"tiled","blocks":[{"block_id":"a","creator_name":"com.superlogical.terminal"},{"block_id":"b","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"busy","layers":[{"kind":"tiled","blocks":[{"block_id":"t","creator_name":"com.superlogical.terminal"}]},
            {"kind":"floating","state":"minimized","blocks":[{"block_id":"f","creator_name":"com.superlogical.terminal"}]}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        for placement in RexMergePlacement.allCases {
            let plan = try XCTUnwrap(view.paneMove("p", from: "solo", beside: "b", in: "dest",
                                                   stacked: true, mergingAs: placement))
            XCTAssertEqual(plan.move.blockId, "p")
            XCTAssertEqual(plan.move.anchorBlockId, "b")
            XCTAssertEqual(plan.move.direction, placement == .down ? "vertical" : "horizontal")
            XCTAssertEqual(plan.move.side, "after")
            XCTAssertEqual(plan.refloat?.blockId, placement == .floating ? "p" : nil)
            XCTAssertEqual(plan.refloat?.bounds, placement == .floating ? RexFloatBlock.defaultBounds : nil)
        }
        XCTAssertNil(view.paneMove("p", from: "solo", beside: "b", in: "dest"))
        XCTAssertNil(view.paneMove("p", from: "solo", beside: "f", in: "busy", mergingAs: .down))
        XCTAssertNil(view.paneMove("p", from: "solo", beside: "gone", in: "dest", mergingAs: .right))
        for (block, source) in [("a", "dest"), ("t", "busy"), ("f", "busy"), ("gone", "solo")] {
            XCTAssertNil(view.paneMove(block, from: source, beside: "p", in: "solo", mergingAs: .right))
        }
    }

    func testOrdinaryMoveCannotEmptyAFloatingOnlyWindow() throws {
        let json = #"""
        {"revision":1,"session_id":"s","windows":[
          {"window_id":"solo","layers":[{"kind":"tiled","blocks":[]},
            {"kind":"floating","blocks":[{"block_id":"only","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"dest","layers":[{"kind":"tiled","blocks":[{"block_id":"a","creator_name":"com.superlogical.terminal"}]}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        XCTAssertNil(view.movableLayer(for: "only", in: "solo"))
        XCTAssertNil(view.movableLayer(for: "only", in: "solo", merging: true))
        XCTAssertNil(view.paneMove("only", from: "solo", beside: "a", in: "dest"))
    }

    func testUnsupportedBlocksCannotKeepAProjectedRexTabAlive() throws {
        let json = #"""
        {"revision":1,"session_id":"s","windows":[
          {"window_id":"mixed","layers":[{"kind":"tiled","blocks":[
            {"block_id":"a","creator_name":"com.superlogical.terminal"},
            {"block_id":"other","creator_name":"other.creator"}]}]},
          {"window_id":"float","layers":[{"kind":"tiled","blocks":[{"block_id":"unknown"}]},
            {"kind":"floating","blocks":[{"block_id":"b","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"dest","layers":[{"kind":"tiled","blocks":[
            {"block_id":"anchor","creator_name":"com.superlogical.terminal"}]}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        for (block, window) in [("a", "mixed"), ("other", "mixed"), ("b", "float")] {
            XCTAssertNil(view.movableLayer(for: block, in: window))
            XCTAssertNil(view.paneMove(block, from: window, beside: "anchor", in: "dest"))
        }
        XCTAssertNil(view.paneMove("anchor", from: "dest", beside: "other", in: "mixed", mergingAs: .right))
    }

    func testMovePaneToNewTabUsesOnlyTheTemporaryBlockForCleanup() async throws {
        let json = #"""
        {"revision":1,"session_id":"s","windows":[
          {"window_id":"one","layers":[
            {"kind":"tiled","blocks":[{"block_id":"a","creator_name":"com.superlogical.terminal"},{"block_id":"b","creator_name":"com.superlogical.terminal"}]},
            {"kind":"floating","blocks":[{"block_id":"card","creator_name":"com.superlogical.terminal"}]}]},
          {"window_id":"two","layers":[{"kind":"tiled","blocks":[{"block_id":"last","creator_name":"com.superlogical.terminal"}]}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        XCTAssertNil(view.movableLayer(for: "last", in: "two"))
        XCTAssertNil(view.movableLayer(for: "a", in: "two"))
        XCTAssertNil(view.windowID(after: "two"))

        for (block, refused, malformed) in [("card", false, false), ("a", false, false),
                                             ("a", true, false), ("a", false, true)] {
            let (pipe, channel, offset) = try await openControlChannel()
            defer { channel.close() }
            async let moved = channel.movePaneToNewWindow(block, from: "one", in: view)
            var cursor = offset
            func answer(_ id: Int, _ method: String, _ result: String = #""payload":{}"#) async throws -> [String: Any] {
                try await pipe.waitForWritten(cursor + 1)
                let requests = try await sentRequests(pipe, from: cursor)
                let request = try XCTUnwrap(requests.first)
                XCTAssertEqual(request["method"] as? String, method)
                let payload = try XCTUnwrap(request["payload"] as? [String: Any])
                XCTAssertEqual(payload["session_id"] as? String, "s")
                cursor = await pipe.written.count
                await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"\#(id)","seq":\#(id),\#(result)}"#.utf8)))
                return payload
            }

            let create = try await answer(1, "session.new_window", malformed
                ? #""payload":{"window_id":"one","block_ids":["tmp"]}"#
                : #""payload":{"window_id":"new","block_ids":["tmp"]}"#)
            XCTAssertEqual(create["focus"] as? Bool, false)
            let layout = try XCTUnwrap(create["layout"] as? [String: Any])
            let placeholder = try XCTUnwrap(layout["block"] as? [String: Any])
            let options = try XCTUnwrap(placeholder["options"] as? [String: Any])
            XCTAssertEqual(options["shell"] as? String, "none")
            XCTAssertEqual(options["command"] as? [String], ["sleep", "60"])
            if malformed {
                let close = try await answer(2, "block.close")
                XCTAssertEqual(close["block_id"] as? String, "tmp")
                XCTAssertEqual(close["undoable"] as? Bool, false)
                do {
                    _ = try await moved
                    XCTFail("A reused window ID must never authorize a move")
                } catch RexError.malformed {}
                continue
            }
            let order = try await answer(2, "session.move_window")
            XCTAssertEqual(order["window_id"] as? String, "new")
            XCTAssertEqual(order["before_window_id"] as? String, "two")
            let move = try await answer(3, "session.move_block", refused
                ? #""error":{"code":"conflict","message":"busy","status":409}"# : #""payload":{}"#)
            XCTAssertEqual(move["block_id"] as? String, block)
            XCTAssertEqual(move["anchor_block_id"] as? String, "tmp")
            let close = try await answer(4, "block.close")
            XCTAssertEqual(close["block_id"] as? String, "tmp")
            XCTAssertEqual(close["undoable"] as? Bool, false)
            do {
                let window = try await moved
                XCTAssertFalse(refused)
                XCTAssertEqual(window, "new")
            } catch let error as RexRemoteError {
                XCTAssertTrue(refused)
                XCTAssertEqual(error.code, "conflict")
            }
        }
    }

    func testViewDecodesItsSplitTree() throws {
        let json = #"""
        {"revision":7,"session_id":"session:s","label":"work","active_window_id":"window:1234abcd","future_field":1,
         "windows":[{"window_id":"window:1234abcd","label":"Window 1234abcd","focused_block_id":"block:a",
           "tiled_zoomed_block_id":"block:b",
           "layers":[{"layer_id":"layer:t","kind":"tiled","bounds":[0,0,1,1],
             "layout":{"rect":[0,0,1,1],"split":{"split_id":"split:1","direction":"vertical","ratio":0.25,
               "before":{"rect":[0,0,1,0.25],"block_id":"block:a"},
               "after":{"rect":[0,0.25,1,0.75],"block_id":"block:b"}}},
             "blocks":[{"block_id":"block:a","creator_name":"com.superlogical.terminal"},
                       {"block_id":"block:b","creator_name":"com.superlogical.terminal","owner":"client:x"}]},
            {"layer_id":"layer:f","kind":"hovering","bounds":[0.1,0.1,0.5,0.5],"state":"minimized","layout":null,"blocks":null}]}]}
        """#
        let view = try Rex.decoder.decode(RexSessionView.self, from: Data(json.utf8))
        XCTAssertEqual(view.revision, 7)
        let window = try XCTUnwrap(view.windows.first)
        XCTAssertTrue(window.hasDefaultLabel)
        XCTAssertEqual(window.tiledZoomedBlockId, "block:b")
        XCTAssertEqual(window.tiledLayer?.layout?.blockIDs, ["block:a", "block:b"])
        guard case .split(_, let horizontal, let ratio, _, _, _)? = window.tiledLayer?.layout else {
            return XCTFail("expected a split")
        }
        XCTAssertFalse(horizontal)
        XCTAssertEqual(ratio, 0.25)
        // A layer kind this client does not know draws as floating.
        XCTAssertEqual(window.floatingLayers.map(\.layerId), ["layer:f"])
        XCTAssertTrue(window.floatingLayers[0].isMinimized)
        XCTAssertEqual(window.blocks.last?.owner, "client:x")
    }

    func testEventsDecodeAndUnknownOnesAreSkipped() throws {
        let viewChanged = #"{"type":"event","seq":4,"payload":{"type":"session_event","payload":{"session_id":"session:s","event":{"type":"session_view_changed","payload":{"revision":9}}}}}"#
        guard case .event(4, .session("session:s", .viewChanged(9))) = try RexInbound.parse(Data(viewChanged.utf8)) else {
            return XCTFail("expected a view change")
        }
        let bell = #"{"type":"event","seq":5,"payload":{"type":"session_event","payload":{"session_id":"session:s","event":{"type":"block_event","payload":{"block_id":"block:a","creator_name":"com.superlogical.terminal","name":"title_changed","payload":{"title":"vim"}}}}}}"#
        guard case .event(5, .session(_, .blockEvent(let event))) = try RexInbound.parse(Data(bell.utf8)) else {
            return XCTFail("expected a block event")
        }
        XCTAssertEqual(event.decode(RexTitleChanged.self)?.title, "vim")
        guard case .event(_, .unknown("from_the_future")) = try RexInbound.parse(
            Data(#"{"type":"event","seq":6,"payload":{"type":"from_the_future","payload":{}}}"#.utf8)) else {
            return XCTFail("expected an unknown event")
        }
        guard case .unknown = try RexInbound.parse(Data(#"{"type":"from_the_future"}"#.utf8)) else {
            return XCTFail("expected an unknown message")
        }
    }

    func testProgramStatusDecodes() throws {
        let changed = #"{"type":"event","seq":9,"payload":{"type":"session_event","payload":{"session_id":"session:s","event":{"type":"block_event","payload":{"block_id":"block:a","creator_name":"com.superlogical.terminal","name":"program_status_changed","payload":{"id":"build/test","record":{"id":"build/test","state":"blocked","kind":"permission","progress":40,"effective_app":"claude","title":"test","msg":"Allow?","updated_at":"2026-12-07T21:39:35.011646-08:00","owner":{"pid":38034,"name":"bash"}},"reason":"report"}}}}}}"#
        guard case .event(9, .session(_, .blockEvent(let event))) = try RexInbound.parse(Data(changed.utf8)),
              let change = event.decode(RexProgramStatusChanged.self) else {
            return XCTFail("expected a program status change")
        }
        XCTAssertEqual(change.id, "build/test")
        XCTAssertEqual(change.record.state, "blocked")
        XCTAssertEqual(change.record.kind, "permission")
        XCTAssertEqual(change.record.progress, 40)
        XCTAssertNil(change.record.app)
        XCTAssertEqual(change.record.effectiveApp, "claude")
        XCTAssertEqual(change.record.msg, "Allow?")

        let removed = try Rex.decoder.decode(RexProgramStatusRemoved.self, from: Data(#"{"ids":["","build"],"reason":"foreground"}"#.utf8))
        XCTAssertEqual(removed.ids, ["", "build"])

        let listed = try Rex.decoder.decode(RexProgramStatusResult.self, from: Data(#"{"records":[{"state":"working","app":"claude","effective_app":"claude","updated_at":"2026-12-07T21:39:34Z","owner":null}]}"#.utf8))
        XCTAssertNil(listed.records.first?.id)
        XCTAssertEqual(listed.records.first?.state, "working")
        XCTAssertFalse(listed.records[0].isOrphaned(foreground: [1, 2]), "no owner: nothing to judge by")
    }

    func testOrphanedProgramStatusFollowsTheForegroundChain() throws {
        let process = try Rex.decoder.decode(RexProcessChanged.self, from: Data(#"{"generation":4,"foreground":{"pid":30,"name":"curl"},"ancestors":[{"pid":20,"name":"agy"},{"pid":10,"name":"bash"}]}"#.utf8))
        XCTAssertEqual(process.foregroundChain, [30, 20, 10])
        func record(_ state: String, owner: Int) throws -> RexProgramStatusRecord {
            try Rex.decoder.decode(RexProgramStatusRecord.self, from: Data(#"{"state":"\#(state)","owner":{"pid":\#(owner),"name":"x"}}"#.utf8))
        }
        // A tool the agent runs in the foreground keeps the agent's record.
        XCTAssertFalse(try record("working", owner: 20).isOrphaned(foreground: process.foregroundChain))
        // Back at the shell, the quit agent's idle report is left behind.
        XCTAssertTrue(try record("idle", owner: 20).isOrphaned(foreground: [10, 5]))
        XCTAssertFalse(try record("done", owner: 20).isOrphaned(foreground: [10, 5]))
        XCTAssertFalse(try record("idle", owner: 20).isOrphaned(foreground: []))
    }

    func testRequestsFromOtherClientsCarryTheirArguments() throws {
        let perform = #"{"type":"event","seq":7,"payload":{"type":"client_perform_requested","payload":{"call_id":"3","action":"client.url.open","args":{"url":"file:///tmp/a.txt","index":2},"origin":"cli","session_id":"session:s","block_id":"block:b","requester":{"client_id":"client:c","info":{"kind":"cli","name":"rex"},"principal":{"kind":"peer","transport":"unix","display":"uid 501"}}}}}"#
        guard case .event(7, .performRequested(let request)) = try RexInbound.parse(Data(perform.utf8)) else {
            return XCTFail("expected a perform request")
        }
        XCTAssertEqual(request.callID, "3")
        XCTAssertEqual(RexClientAction(rawValue: request.action), .openURL)
        XCTAssertEqual(request.argument("url", as: String.self), "file:///tmp/a.txt")
        XCTAssertEqual(request.argument("index", as: Int.self), 2)
        XCTAssertNil(request.argument("missing", as: String.self))
        XCTAssertEqual(request.sessionID, "session:s")
        XCTAssertEqual(request.blockID, "block:b")
        XCTAssertEqual(request.requesterName, "rex")

        let call = #"{"type":"event","seq":8,"payload":{"type":"client_call_requested","payload":{"call_id":"4","server":"id-b","method":"session.list"}}}"#
        guard case .event(8, .callRequested(let relayed)) = try RexInbound.parse(Data(call.utf8)) else {
            return XCTFail("expected a call request")
        }
        XCTAssertEqual(relayed.server, "id-b")
        XCTAssertEqual(relayed.method, "session.list")
        XCTAssertNil(relayed.args)
    }

    func testAnswersKeepAPassedOnResultAsWritten() throws {
        let passed = RexAnswer.result(callID: "5", json: Data(#"{"sessionId":"x"}"#.utf8))
        XCTAssertEqual(String(decoding: passed, as: UTF8.self), #"{"call_id":"5","result":{"sessionId":"x"}}"#)
        XCTAssertEqual(String(decoding: RexAnswer.result(callID: "6", json: nil), as: UTF8.self),
                       #"{"call_id":"6","result":null}"#)
        let refusal = try XCTUnwrap(JSONSerialization.jsonObject(
            with: RexAnswer.error(callID: "7", code: "refused", message: "no")) as? [String: Any])
        XCTAssertEqual(refusal["call_id"] as? String, "7")
        XCTAssertEqual((refusal["error"] as? [String: String])?["code"], "refused")
        XCTAssertNil(refusal["result"])
    }

    func testARequestKeepsAnOddMethodNameInsideItsString() throws {
        let data = RexRequest.encode(id: "9", method: #"a"b\c"#, payload: Data(#"{"x":1}"#.utf8))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["method"] as? String, #"a"b\c"#)
        XCTAssertEqual(object["id"] as? String, "9")
        XCTAssertEqual((object["payload"] as? [String: Int])?["x"], 1)
        let bare = try XCTUnwrap(JSONSerialization.jsonObject(
            with: RexRequest.encode(id: "1", method: "session.list", payload: nil)) as? [String: Any])
        XCTAssertEqual(bare["method"] as? String, "session.list")
        XCTAssertNil(bare["payload"])
    }

    func testQueuedClientActionsComeOutInOrder() {
        let raw = Data(#"{"ordered_after":"7","client_actions":[{"action":"pane.split","args":{"direction":"right"}},{"action":"client.tab.next"}]}"#.utf8)
        let queued = RexRunActionResult(raw: raw).queued(sessionID: "session:s")
        XCTAssertEqual(queued.map(\.action), ["pane.split", "client.tab.next"])
        XCTAssertEqual(queued[0].argument("direction", as: String.self), "right")
        XCTAssertNil(queued[1].args)
        XCTAssertEqual(queued[1].sessionID, "session:s")
        XCTAssertTrue(RexRunActionResult(raw: Data(#"{"client_actions":[]}"#.utf8)).queued(sessionID: nil).isEmpty)
    }

    func testBrowserActionSchemasKeepServerActionsIndependent() throws {
        let keymap = try Rex.encoder.encode(RexKeymapRequest())
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: keymap) as? [String: Any])
        let actions = try XCTUnwrap(request["actions"] as? [[String: Any]])
        let names = actions.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(names).count, actions.count)
        XCTAssertTrue(names.contains("client.url.open"))
        for action in RexLocalPaneAction.allCases { XCTAssertTrue(names.contains(action.rawValue)) }
        let open = try XCTUnwrap(actions.first { $0["name"] as? String == "client.browser.open" })
        let args = try XCTUnwrap(open["args"] as? [String: Any])
        XCTAssertEqual(args["required"] as? [String], ["url"])
        let properties = try XCTUnwrap(args["properties"] as? [String: [String: Any]])
        XCTAssertEqual(properties["placement"]?["enum"] as? [String], ["right", "left", "down", "up", "floating"])
        XCTAssertNotNil(properties["route"])
        XCTAssertEqual(RexLocalPaneAction.route.info.args?.required, ["route"])
        XCTAssertTrue(names.contains("client.screen_sharing.open"))
        let server = Data(#"{"actions":[{"name":"preview","kind":"lua","args":{"properties":{"n":{"type":"integer"}}}}]}"#.utf8)
        XCTAssertEqual(RexKeymapResult(raw: server).actions.first?.name, "preview")
    }

    func testCustomSocketServerIdentificationFromKeymap() {
        let raw = Data(#"{"config":{"path":"/home/test/.config/rootplex/init.lua"}}"#.utf8)
        XCTAssertTrue(RexKeymapResult(raw: raw).usesRootplexConfig)
        XCTAssertFalse(RexKeymapResult(raw: Data(#"{"config":{"path":"/srv/rex/init.lua"}}"#.utf8)).usesRootplexConfig)
    }

    func testKeymapReplyKeepsBindingsAndTheirArguments() throws {
        let raw = Data(#"{"bindings":[{"keys":["ctrl+s","h"],"action":"pane.focus","args":{"direction":"left"},"source":"init.lua:3"},{"keys":["x"],"action":"pane.zoom","mode":"resize"},{"keys":["q"]}],"actions":[{"name":"dev","kind":"lua","title":"Dev"},{"name":"com.superlogical.terminal.reset","kind":"block"}],"diagnostics":[]}"#.utf8)
        let result = RexKeymapResult(raw: raw)
        XCTAssertEqual(result.actions.map(\.name), ["dev", "com.superlogical.terminal.reset"])
        XCTAssertEqual(result.bindings.map(\.keys), [["ctrl+s", "h"], ["x"]])
        XCTAssertEqual(result.bindings[1].mode, "resize")
        let args = try XCTUnwrap(result.bindings[0].args)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: args) as? [String: String], ["direction": "left"])
        XCTAssertTrue(RexKeymapResult(raw: Data("{}".utf8)).bindings.isEmpty)

        let request = RexRunAction(action: "dev", origin: "key", sessionId: "session:s", blockId: "block:b")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: request.payload(args: args)) as? [String: Any])
        XCTAssertEqual(sent["origin"] as? String, "key")
        XCTAssertEqual(sent["session_id"] as? String, "session:s")
        XCTAssertEqual(sent["args"] as? [String: String], ["direction": "left"])
        let bare = try XCTUnwrap(JSONSerialization.jsonObject(with: request.payload(args: nil)) as? [String: Any])
        XCTAssertNil(bare["args"])
        let key = RexClientKey(sessionId: "session:s", blockId: "block:b", key: .named("key_h"), prefix: ["ctrl+s"])
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(key)) as? [String: Any])
        XCTAssertEqual(wire["prefix"] as? [String], ["ctrl+s"])
    }

    func testKeySpellingsAreReadAsTheServerWritesThem() {
        XCTAssertEqual(RexKeyStroke("ctrl+h")?.key, .character(104))
        XCTAssertEqual(RexKeyStroke("ctrl+alt+shift+cmd+a")?.mods, [.ctrl, .alt, .shift, .cmd])
        XCTAssertEqual(RexKeyStroke("ctrl++")?.key, .character(43))
        XCTAssertEqual(RexKeyStroke("ctrl++")?.mods, .ctrl)
        XCTAssertEqual(RexKeyStroke("+")?.key, .character(43))
        XCTAssertEqual(RexKeyStroke("esc")?.key, .physical("escape"))
        XCTAssertEqual(RexKeyStroke("shift+pageup")?.key, .physical("page_up"))
        XCTAssertEqual(RexKeyStroke("f5")?.key, .physical("f5"))
        XCTAssertEqual(RexKeyStroke("f")?.key, .character(102))
        XCTAssertEqual(RexKeyStroke("cmd+[KeyK]")?.key, .physical("key_k"))
        XCTAssertEqual(RexKeyStroke("cmd+[Digit1]")?.key, .physical("digit_1"))
        XCTAssertEqual(RexKeyStroke("[F13]")?.key, .physical("f13"))
        XCTAssertEqual(RexKeyStroke("[NumpadEnter]")?.key, .physical("numpad_enter"))
        XCTAssertEqual(RexKeyStroke("[BracketLeft]")?.key, .physical("bracket_left"))
        // Spellings the server could not read come back as written.
        XCTAssertNil(RexKeyStroke("hyper+a"))
        XCTAssertNil(RexKeyStroke("pgup"))
        XCTAssertNil(RexKeyStroke("ctrl+b>c"))
    }

    func testWheelStepsAreBoundOnlyUnderTheirModifiers() {
        XCTAssertEqual(RexKeyStroke("ctrl+wheelup")?.key, .physical("wheel_up"))
        XCTAssertEqual(RexKeyStroke("ctrl+[WheelUp]")?.key, .physical("wheel_up"))
        func binding(_ keys: [String], _ action: String) -> RexBinding {
            RexBinding(keys: keys, action: action, args: nil, mode: nil)
        }
        let grow = binding(["ctrl+wheelup"], "grow")
        var keymap = RexKeymap(bindings: [grow, binding(["wheeldown"], "bare"), binding(["alt+k", "alt+wheelup"], "sequence")])
        let supported = RexKeymap.wheelKeys
        XCTAssertTrue(keymap.hasWheelBindings)
        XCTAssertTrue(keymap.bindsWheel(mods: .ctrl, supported: supported))
        XCTAssertTrue(keymap.bindsWheel("wheel_up", mods: .ctrl, supported: supported))
        XCTAssertFalse(keymap.bindsWheel("wheel_down", mods: .ctrl, supported: supported))
        XCTAssertFalse(keymap.bindsWheel(mods: [.ctrl, .shift], supported: supported))
        XCTAssertFalse(keymap.bindsWheel(mods: .ctrl, supported: supported) { $0 != "grow" })
        XCTAssertFalse(keymap.bindsWheel(mods: .ctrl, supported: []))
        XCTAssertFalse(keymap.bindsWheel(mods: .ctrl, supported: ["wheel_down"]))
        XCTAssertTrue(keymap.bindsWheel(mods: .ctrl, supported: ["wheel_up"]))
        // A plain scroll always scrolls, and a sequence never claims one.
        XCTAssertFalse(keymap.bindsWheel(mods: [], supported: supported))
        XCTAssertFalse(keymap.bindsWheel(mods: .alt, supported: supported))
        let press = RexKeyPress(.named("wheel_up", mods: "ctrl"))
        XCTAssertEqual(press.map { keymap.press($0) }, .run(grow, prefix: []))
    }

    func testWheelSequencesNeverTakeAKeyboardPrefixOrShadowASingleStep() throws {
        func binding(_ keys: [String]) -> RexBinding { RexBinding(keys: keys, action: RexBoundAction.forward) }
        let sequences = [binding(["alt+k", "alt+wheelup"]), binding(["ctrl+[WheelUp]", "a"])]
        var keymap = RexKeymap(bindings: sequences + [binding(["wheelright"])])
        XCTAssertFalse(keymap.hasWheelBindings)
        XCTAssertEqual(keymap.press(try XCTUnwrap(RexKeyPress(.named("key_k", mods: "alt")))), .unbound)
        XCTAssertFalse(keymap.isWaiting)
        XCTAssertEqual(keymap.press(try XCTUnwrap(RexKeyPress(.named("key_a")))), .unbound)

        let single = binding(["ctrl+wheelup"])
        keymap = RexKeymap(bindings: sequences + [single, binding(["ctrl+s", "k"])])
        XCTAssertEqual(keymap.press(try XCTUnwrap(RexKeyPress(.named("wheel_up", mods: "ctrl")))), .run(single, prefix: []))
        XCTAssertEqual(keymap.press(try XCTUnwrap(RexKeyPress(.named("key_s", mods: "ctrl")))), .swallowed)
        XCTAssertFalse(keymap.bindsWheel(mods: .ctrl, supported: RexKeymap.wheelKeys))
        XCTAssertTrue(keymap.isWaiting)
    }

    func testWheelMatchesAndDispatchesTheSameNormalizedModifiers() throws {
        let alt = RexBinding(keys: ["alt+wheelup"], action: "alt")
        let ctrlAlt = RexBinding(keys: ["ctrl+alt+wheelup"], action: "both")
        // Right Option after removal of an iPad layout's synthetic Control.
        var held = RexKeyMods(alt: true, capsLock: true, altRight: true)
        let snapshot = RexWheelModifiers(held)
        held.ctrl = true
        let both = RexWheelModifiers(held)
        var keymap = RexKeymap(bindings: [ctrlAlt])
        XCTAssertFalse(keymap.bindsWheel(mods: snapshot.mods, supported: RexKeymap.wheelKeys))
        XCTAssertTrue(keymap.bindsWheel(mods: both.mods, supported: RexKeymap.wheelKeys))
        keymap = RexKeymap(bindings: [ctrlAlt, alt])
        XCTAssertEqual(snapshot.wire, "alt+caps_lock+alt_side")
        for (modifiers, expected) in [(snapshot, alt), (both, ctrlAlt)] {
            XCTAssertTrue(keymap.bindsWheel("wheel_up", mods: modifiers.mods, supported: RexKeymap.wheelKeys))
            let press = try XCTUnwrap(RexKeyPress(.named("wheel_up", mods: modifiers.wire)))
            XCTAssertEqual(keymap.press(press), .run(expected, prefix: []))
        }
    }

    func testWheelVelocityOnlySuppliesTheFirstDirection() {
        var steps = RexWheelSteps(mods: .ctrl)
        let velocity = CGPoint(x: 0, y: 900)
        XCTAssertEqual(steps.keys(for: .zero, velocity: velocity) { _ in true }, ["wheel_up"])
        XCTAssertEqual(steps.keys(for: .zero, velocity: velocity) { _ in true }, [])
        let down = CGPoint(x: 0, y: -RexWheelSteps.stepLength)
        XCTAssertEqual(steps.keys(for: down, velocity: velocity) { _ in true }, ["wheel_down"])
    }

    func testScrollingBecomesWheelSteps() {
        let all: (String) -> Bool = { _ in true }
        let step = RexWheelSteps.stepLength
        var steps = RexWheelSteps()
        XCTAssertEqual(steps.keys(for: .zero, isBound: all), [])
        // The first movement is a step however short; then distance counts.
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: 2), isBound: all), ["wheel_up"])
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: step / 2), isBound: all), [])
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: step / 2), isBound: all), ["wheel_up"])
        // The axis holds for the whole scroll, and it can turn back.
        XCTAssertEqual(steps.keys(for: CGPoint(x: step * 5, y: 0), isBound: all), [])
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: -step * 2), isBound: all), ["wheel_down", "wheel_down"])
        // A flick is capped, and what it scrolled past the cap is dropped.
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: step * 40), isBound: all).count, RexWheelSteps.maximumPerEvent)
        XCTAssertEqual(steps.keys(for: CGPoint(x: 0, y: 1), isBound: all), [])

        var sideways = RexWheelSteps()
        XCTAssertEqual(sideways.keys(for: CGPoint(x: -2, y: 0), isBound: all), ["wheel_right"])
        // Only Shift may turn an unbound horizontal scroll into a vertical step.
        let left = CGPoint(x: 2, y: 0)
        let verticalOnly: (String) -> Bool = { $0 == "wheel_up" }
        var control = RexWheelSteps(mods: .ctrl)
        XCTAssertEqual(control.keys(for: left, isBound: verticalOnly), [])
        var turned = RexWheelSteps(mods: [.ctrl, .shift])
        XCTAssertEqual(turned.keys(for: left, isBound: verticalOnly), ["wheel_up"])
        var explicit = RexWheelSteps(mods: .shift)
        XCTAssertEqual(explicit.keys(for: left, isBound: all), ["wheel_left"])
        var unbound = RexWheelSteps()
        XCTAssertEqual(unbound.keys(for: CGPoint(x: 0, y: 2)) { $0 == "wheel_down" }, [])
    }

    func testKeyPressesAreNamedForBindings() {
        var typed = RexKey.named("key_h", mods: "shift+ctrl+super+caps_lock+ctrl_side")
        typed.unshiftedCodepoint = 72
        XCTAssertEqual(RexKeyPress(typed), RexKeyPress(key: "key_h", mods: [.shift, .ctrl, .cmd], codepoint: 104))
        // Without a codepoint the key's US legend stands in.
        XCTAssertEqual(RexKeyPress(.named("key_h", mods: "ctrl"))?.codepoint, 104)
        XCTAssertEqual(RexKeyPress(.named("bracket_left"))?.codepoint, 91)
        XCTAssertEqual(RexKeyPress(.named("arrow_up"))?.codepoint, 0)
        // A chord on a Cyrillic layout keeps its letter and carries the key's
        // US legend beside it.
        func codepoints(_ key: String, _ mods: RexKeyStroke.Mods, _ codepoint: UInt32) -> [UInt32] {
            let press = RexKeyPress(key: key, mods: mods, codepoint: codepoint)
            return [press.codepoint, press.positionalCodepoint]
        }
        XCTAssertEqual(codepoints("key_c", .ctrl, 0x441), [0x441, 99])
        XCTAssertEqual(codepoints("key_c", [.alt, .shift], 0x421), [0x441, 99])
        XCTAssertEqual(codepoints("semicolon", .ctrl, 0x436), [0x436, 59])
        // Typed text, a Latin letter, a letter of no known layout and a key
        // with no legend have none.
        XCTAssertEqual(codepoints("key_c", .shift, 0x441), [0x441, 0])
        XCTAssertEqual(codepoints("key_c", [], 0x441), [0x441, 0])
        XCTAssertEqual(codepoints("key_c", .ctrl, 99), [99, 0])
        XCTAssertEqual(codepoints("semicolon", .ctrl, 0xF6), [0xF6, 0])
        XCTAssertEqual(codepoints("unidentified", .ctrl, 0x441), [0x441, 0])
        XCTAssertEqual(RexKeyPress(.text("h")), RexKeyPress(key: "unidentified", mods: [], codepoint: 104))
        XCTAssertEqual(RexKeyPress(.text("H")), RexKeyPress(key: "unidentified", mods: .shift, codepoint: 104))
        XCTAssertEqual(RexKeyPress(.text("{")), RexKeyPress(key: "unidentified", mods: .shift, codepoint: 91))
        XCTAssertNil(RexKeyPress(.text("ls")))
        XCTAssertNil(RexKeyPress(.named("control_left", mods: "ctrl")))
        typed.action = "release"
        XCTAssertNil(RexKeyPress(typed))
    }

    func testBindingsRunInOrderAndSequencesWait() {
        func binding(_ keys: [String], _ action: String, mode: String? = nil) -> RexBinding {
            RexBinding(keys: keys, action: action, args: nil, mode: mode)
        }
        func press(_ key: String, _ mods: RexKeyStroke.Mods = [], _ codepoint: UInt32) -> RexKeyPress {
            RexKeyPress(key: key, mods: mods, codepoint: codepoint)
        }
        var keymap = RexKeymap(bindings: [
            binding(["ctrl+k"], "dev"),
            binding(["ctrl+s", "h"], "pane.focus"),
            binding(["ctrl+s", "ctrl+s"], "client.key.forward"),
            binding(["ctrl+l"], "client.palette.toggle"),
            binding(["ctrl+l"], "pane.focus.right"),
            binding(["ctrl+h"], "pane.focus"),
            binding(["x"], "pane.zoom", mode: "resize"),
            binding(["cmd+[KeyD]"], "pane.split.down"),
            binding(["pgup"], "pane.zoom"),
            binding(["ctrl+o"], "client.url.open"),
            binding(["ctrl+o"], "pane.focus.up"),
        ])
        // What reaches past the server's own windows waits for Remote
        // Control, and until then leaves its key to the next binding.
        for remoteControl in [false, true] {
            let outcome = keymap.press(press("key_o", .ctrl, 111)) { remoteControl || !RexBoundAction.needsRemoteControl($0) }
            XCTAssertEqual(outcome, .run(binding(["ctrl+o"], remoteControl ? "client.url.open" : "pane.focus.up"), prefix: []))
        }
        XCTAssertTrue(RexBoundAction.needsRemoteControl("client.browser.open"))
        XCTAssertTrue(RexBoundAction.needsRemoteControl("client.screen_sharing.open"))
        XCTAssertFalse(RexBoundAction.needsRemoteControl("pane.close"))
        XCTAssertFalse(RexBoundAction.needsRemoteControl("client.tab.new"))
        XCTAssertFalse(RexBoundAction.needsRemoteControl("dev"))
        XCTAssertEqual(keymap.press(press("key_h", .ctrl, 104)), .run(binding(["ctrl+h"], "pane.focus"), prefix: []))
        XCTAssertEqual(keymap.press(press("key_h", [], 104)), .unbound)
        // A binding in a mode applies only inside it.
        XCTAssertEqual(keymap.press(press("key_x", [], 120)), .unbound)
        // The first binding this client can run has the key.
        XCTAssertEqual(
            keymap.press(press("key_l", .ctrl, 108)) { $0 != "client.palette.toggle" },
            .run(binding(["ctrl+l"], "pane.focus.right"), prefix: []))
        XCTAssertEqual(keymap.press(press("key_s", .ctrl, 115)), .swallowed)
        XCTAssertTrue(keymap.isWaiting)
        XCTAssertEqual(
            keymap.press(press("key_h", [], 104)), .run(binding(["ctrl+s", "h"], "pane.focus"), prefix: ["ctrl+s"]))
        XCTAssertFalse(keymap.isWaiting)
        XCTAssertEqual(keymap.press(press("key_s", .ctrl, 115)), .swallowed)
        XCTAssertEqual(
            keymap.press(press("key_s", .ctrl, 115)),
            .run(binding(["ctrl+s", "ctrl+s"], "client.key.forward"), prefix: ["ctrl+s"]))
        // A key no sequence continues with ends the sequence and goes nowhere.
        XCTAssertEqual(keymap.press(press("key_s", .ctrl, 115)), .swallowed)
        XCTAssertEqual(keymap.press(press("key_q", [], 113)), .swallowed)
        XCTAssertEqual(keymap.press(press("key_q", [], 113)), .unbound)
        // A sequence given up, as when its pane loses the keyboard, starts over.
        XCTAssertEqual(keymap.press(press("key_s", .ctrl, 115)), .swallowed)
        keymap.cancel()
        XCTAssertFalse(keymap.isWaiting)
        XCTAssertEqual(keymap.press(press("key_h", [], 104)), .unbound)
        // A key by position ignores what the layout types there.
        XCTAssertEqual(
            keymap.press(press("key_d", .cmd, 101)), .run(binding(["cmd+[KeyD]"], "pane.split.down"), prefix: []))
        XCTAssertEqual(keymap.press(press("page_up", [], 0)), .unbound)

        let focus = RexBoundAction.resolve(binding(["a"], "pane.focus.left"))
        XCTAssertEqual(focus.action, "pane.focus")
        XCTAssertEqual(focus.args.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }, ["direction": "left"])
        XCTAssertEqual(RexBoundAction.resolve(binding(["a"], "pane.split.auto")).action, "pane.split")
        XCTAssertEqual(RexBoundAction.resolve(binding(["a"], "pane.focus_next")).action, "pane.focus_next")
    }

    func testATypedLetterHasItsBindingBeforeTheKeyInItsPlace() throws {
        func binding(_ keys: [String], _ action: String) -> RexBinding {
            RexBinding(keys: keys, action: action, args: nil, mode: nil)
        }
        func press(_ mods: RexKeyStroke.Mods, _ codepoint: UInt32) -> RexKeyPress {
            RexKeyPress(key: "key_c", mods: mods, codepoint: codepoint)
        }
        // The Cyrillic с (U+0441) is on the C key.
        let cyrillic = binding(["ctrl+с"], "cyrillic")
        let latin = binding(["ctrl+c"], "latin")
        let physical = binding(["ctrl+[KeyC]"], "physical")
        // With both bound, each layout's chord runs the binding that names
        // its letter, whichever comes first.
        for bindings in [[cyrillic, latin], [latin, cyrillic]] {
            var keymap = RexKeymap(bindings: bindings)
            XCTAssertEqual(keymap.press(press(.ctrl, 0x441)), .run(cyrillic, prefix: []))
            XCTAssertEqual(keymap.press(press(.ctrl, 99)), .run(latin, prefix: []))
            // A binding that names the letter keeps the press when it cannot run.
            XCTAssertEqual(keymap.press(press(.ctrl, 0x441)) { $0 != "cyrillic" }, .unbound)
        }
        // Alone, the Latin binding holds on a Cyrillic layout.
        var latinOnly = RexKeymap(bindings: [latin])
        XCTAssertEqual(latinOnly.press(press(.ctrl, 0x441)), .run(latin, prefix: []))
        XCTAssertEqual(latinOnly.press(press(.ctrl, 99)), .run(latin, prefix: []))
        // A Latin layout does not reach a Cyrillic binding.
        var cyrillicOnly = RexKeymap(bindings: [cyrillic])
        XCTAssertEqual(cyrillicOnly.press(press(.ctrl, 99)), .unbound)
        XCTAssertEqual(cyrillicOnly.press(press(.ctrl, 0x441)), .run(cyrillic, prefix: []))
        // By position too, a binding that cannot run leaves the key to the next.
        let second = binding(["ctrl+c"], "second")
        var twice = RexKeymap(bindings: [latin, second])
        XCTAssertEqual(twice.press(press(.ctrl, 0x441)) { $0 != "latin" }, .run(second, prefix: []))
        // A letter and a key by position both name the press: the first has it.
        var letterFirst = RexKeymap(bindings: [cyrillic, physical])
        XCTAssertEqual(letterFirst.press(press(.ctrl, 0x441)), .run(cyrillic, prefix: []))
        XCTAssertEqual(letterFirst.press(press(.ctrl, 0x441)) { $0 != "cyrillic" }, .run(physical, prefix: []))
        var keyFirst = RexKeymap(bindings: [physical, cyrillic])
        XCTAssertEqual(keyFirst.press(press(.ctrl, 0x441)), .run(physical, prefix: []))
        // A key by position comes before a letter in its place, in either order.
        for bindings in [[latin, physical], [physical, latin]] {
            var keymap = RexKeymap(bindings: bindings)
            XCTAssertEqual(keymap.press(press(.ctrl, 0x441)), .run(physical, prefix: []))
        }
        // Typed text is never read by position.
        let plain = binding(["c"], "plain")
        var text = RexKeymap(bindings: [plain, binding(["shift+c"], "capital")])
        XCTAssertEqual(text.press(press([], 0x441)), .unbound)
        XCTAssertEqual(text.press(press(.shift, 0x441)), .unbound)
        XCTAssertEqual(text.press(press([], 99)), .run(plain, prefix: []))
        let typed = binding(["с"], "typed")
        var letter = RexKeymap(bindings: [typed])
        XCTAssertEqual(letter.press(press([], 0x441)), .run(typed, prefix: []))
        // The same letter from a software keyboard, with no key behind it.
        let software = try XCTUnwrap(RexKeyPress(.text("с")))
        XCTAssertEqual(letter.press(software), .run(typed, prefix: []))
    }

    func testSequencesContinueWithChordsOnACyrillicLayout() {
        func binding(_ keys: [String], _ action: String) -> RexBinding {
            RexBinding(keys: keys, action: action, args: nil, mode: nil)
        }
        func press(_ key: String, _ codepoint: UInt32, _ mods: RexKeyStroke.Mods = .ctrl) -> RexKeyPress {
            RexKeyPress(key: key, mods: mods, codepoint: codepoint)
        }
        let forward = binding(["ctrl+s", "ctrl+s"], "client.key.forward")
        let focus = binding(["ctrl+s", "ctrl+h"], "pane.focus")
        var keymap = RexKeymap(bindings: [forward, focus])
        // Russian ы and Ukrainian і are on S, р is on H. The keys pressed
        // before are named as the binding spells them.
        XCTAssertEqual(keymap.press(press("key_s", 0x44B)), .swallowed)
        XCTAssertTrue(keymap.isWaiting)
        XCTAssertEqual(keymap.press(press("key_h", 0x440)), .run(focus, prefix: ["ctrl+s"]))
        XCTAssertEqual(keymap.press(press("key_s", 0x456)), .swallowed)
        XCTAssertEqual(keymap.press(press("key_s", 0x456)), .run(forward, prefix: ["ctrl+s"]))
        // A sequence begun on a Latin layout goes on with a Cyrillic one.
        XCTAssertEqual(keymap.press(press("key_s", 115)), .swallowed)
        XCTAssertEqual(keymap.press(press("key_h", 0x440)), .run(focus, prefix: ["ctrl+s"]))
        // Inside a sequence too, the letter typed comes first.
        let cyrillic = binding(["ctrl+s", "ctrl+с"], "cyrillic")
        let latin = binding(["ctrl+s", "ctrl+c"], "latin")
        for bindings in [[cyrillic, latin], [latin, cyrillic]] {
            var keymap = RexKeymap(bindings: bindings)
            XCTAssertEqual(keymap.press(press("key_s", 115)), .swallowed)
            XCTAssertEqual(keymap.press(press("key_c", 0x441)), .run(cyrillic, prefix: ["ctrl+s"]))
            XCTAssertEqual(keymap.press(press("key_s", 115)), .swallowed)
            XCTAssertEqual(keymap.press(press("key_c", 99)), .run(latin, prefix: ["ctrl+s"]))
        }
        // A binding under another first key names nothing here.
        var apart = RexKeymap(bindings: [binding(["ctrl+x", "ctrl+ы"], "other"), forward])
        XCTAssertEqual(apart.press(press("key_s", 115)), .swallowed)
        XCTAssertEqual(apart.press(press("key_s", 0x44B)), .run(forward, prefix: ["ctrl+s"]))
        // A first key named by its letter starts only its own sequences.
        let own = binding(["ctrl+ы", "x"], "own")
        var first = RexKeymap(bindings: [binding(["ctrl+s", "y"], "latin"), own])
        XCTAssertEqual(first.press(press("key_s", 0x44B)), .swallowed)
        XCTAssertEqual(first.press(press("key_x", 120, [])), .run(own, prefix: ["ctrl+ы"]))
    }

    func testBrowserArgumentsRejectUnsafeURLsAndInvalidTargets() throws {
        let open = RexLocalPaneAction.open
        let url = "http://localhost:3000/?a=1&b=2"
        let args = try open.arguments(JSONEncoder().encode(["url": url]))
        XCTAssertEqual(args.url?.absoluteString, url)
        XCTAssertEqual(args.placement, .right)
        XCTAssertThrowsError(try open.arguments(nil))
        XCTAssertThrowsError(try RexLocalPaneAction.navigate.arguments(nil))
        for invalid in ["file:///tmp/test", "rootshell://rex/local", "javascript:alert(1)", "data:,text",
                        "https:///path", "http://localhost:0", "http://localhost:65536",
                        "https://user@localhost:8443", "https://user:secret@localhost:8443"] {
            XCTAssertThrowsError(try open.arguments(JSONEncoder().encode(["url": invalid])), invalid)
        }
        XCTAssertThrowsError(try open.arguments(Data(#"{"url":"https://rootshell.com","placement":"tab"}"#.utf8)))
        XCTAssertThrowsError(try RexLocalPaneAction.list.arguments(JSONEncoder().encode(["pane": UUID().uuidString])))
        for invalid in [#"{"pane":42}"#, #"{"pane":null}"#, #"{"pane":"abc"}"#, #"{"paen":"x"}"#] {
            XCTAssertThrowsError(try RexLocalPaneAction.close.arguments(Data(invalid.utf8)))
        }
    }

    func testBrowserRouteArguments() throws {
        let routes: [(String, RexBrowserRoute)] = [
            ("automatic", .network(.automatic)), ("wifi", .network(.wifi)),
            ("wired", .network(.wired)), ("cellular", .network(.cellular)),
            ("never-cellular", .network(.neverCellular)), ("interface:en0", .network(.interface("en0"))),
            ("gateway", .gateway), ("tailnet", .tailnet), ("exit-node:n123", .exitNode("n123")),
            ("ssh:Build Mac", .ssh("Build Mac", firstHop: .automatic)),
            ("tssh:Dev", .tssh("Dev")), ("profile:Lab: East", .profile("Lab: East")),
        ]
        for (text, route) in routes {
            let data = try JSONEncoder().encode(["route": text])
            XCTAssertEqual(try RexLocalPaneAction.route.arguments(data).route, route)
            let navigation = try JSONEncoder().encode(["url": "https://example.org", "route": text])
            XCTAssertEqual(try RexLocalPaneAction.open.arguments(navigation).route, route)
            XCTAssertEqual(try RexLocalPaneAction.navigate.arguments(navigation).route, route)
        }
        let args = try RexLocalPaneAction.route.arguments(Data(#"{"route":"ssh:Lab","first_hop":"wifi"}"#.utf8))
        XCTAssertEqual(args.route, .ssh("Lab", firstHop: .wifi))
        XCTAssertNil(try RexLocalPaneAction.navigate.arguments(Data(#"{"url":"https://example.org"}"#.utf8)).route)
    }

    func testInvalidRouteNeverDefaultsToAutomatic() throws {
        XCTAssertThrowsError(try RexLocalPaneAction.route.arguments(nil))
        for text in ["", "vpn", "ssh", "ssh:", "tssh: ", "profile:", "gateway:other", "interface:",
                     "interface:en0:en1", "exit-node:", "tailnet:private", "wifi:foo"] {
            let data = try JSONEncoder().encode(["url": "https://example.org", "route": text])
            XCTAssertThrowsError(try RexLocalPaneAction.open.arguments(data), text)
        }
        for value in [#"{"first_hop":"wifi"}"#, #"{"route":"wifi","first_hop":"wired"}"#,
                      #"{"route":"ssh:lab","first_hop":"tailnet"}"#, #"{"route":"gateway","url":"https://example.org"}"#] {
            XCTAssertThrowsError(try RexLocalPaneAction.route.arguments(Data(value.utf8)))
        }
        XCTAssertThrowsError(try RexLocalPaneAction.reload.arguments(Data(#"{"route":"wifi"}"#.utf8)))
    }

    func testProfileSelectionRequiresOneEligibleMatch() throws {
        let a = UUID(), b = UUID(), missing = UUID()
        let profiles = [(a, "Lab", true), (b, "Lab", true), (UUID(), "Desk", false),
                        (UUID(), "Desk", true), (UUID(), missing.uuidString, true)]
        func resolve(_ text: String) throws -> UUID {
            try RexProfileSelector.resolve(text, in: profiles) { p in p.2 ? (p.0, p.1) : nil }.0
        }
        XCTAssertEqual(try resolve(a.uuidString.lowercased()), a)
        XCTAssertEqual(try resolve("Desk"), profiles[3].0)
        XCTAssertThrowsError(try resolve("Lab"))
        XCTAssertThrowsError(try resolve("Unknown"))
        XCTAssertThrowsError(try resolve(profiles[2].0.uuidString))
        XCTAssertThrowsError(try resolve(missing.uuidString))
    }

    func testScreenSharingUsesOnlySavedProfilesAndKeepsOriginatingBlock() throws {
        let open = RexLocalPaneAction.openScreen
        XCTAssertEqual(open.info.args?.required, ["profile"])
        XCTAssertEqual(open.info.args?.properties["placement"]?.enum, RexLocalPaneAction.open.info.args?.properties["placement"]?.enum)
        XCTAssertEqual(try open.arguments(Data(#"{"profile":"Desk"}"#.utf8)).placement, .right)
        for bad in ["{}", #"{"profile":" "}"#, #"{"profile":12}"#, #"{"profile":"Desk","password":"x"}"#,
                    #"{"profile":"Desk","host":"x"}"#, #"{"profile":"Desk","placement":"tab"}"#] {
            XCTAssertThrowsError(try open.arguments(Data(bad.utf8)))
        }
        let raw = Data(#"{"client_actions":[{"action":"client.screen_sharing.open","args":{"profile":"Office Mac","placement":"floating"}},{"action":"client.browser.route","args":{"route":"wifi"}}]}"#.utf8)
        let queued = RexRunActionResult(raw: raw).queued(sessionID: "session:s", blockID: "block:b")
        XCTAssertEqual(queued.map(\.blockID), ["block:b", "block:b"])
        let args = try open.arguments(XCTUnwrap(queued.first).args)
        XCTAssertEqual(args.profile, "Office Mac")
        XCTAssertEqual(args.placement, .floating)
        let pane = UUID()
        let focus = try RexLocalPaneAction.focusScreen.arguments(JSONEncoder().encode(["pane": pane.uuidString]))
        XCTAssertThrowsError(try focus.target(in: [UUID()], focused: nil))
        XCTAssertThrowsError(try RexLocalPaneAction.closeScreen.arguments(Data(#"{"profile":"Desk"}"#.utf8)))
    }

    func testBrowserTargetNeverFallsBackFromAnExplicitPane() throws {
        let a = UUID(), b = UUID()
        let implicit = try RexLocalPaneAction.reload.arguments(nil)
        XCTAssertEqual(try implicit.target(in: [a, b], focused: b), b)
        XCTAssertEqual(try implicit.target(in: [a], focused: nil), a)
        XCTAssertThrowsError(try implicit.target(in: [], focused: nil))
        XCTAssertThrowsError(try implicit.target(in: [a, b], focused: nil))
        let explicit = try RexLocalPaneAction.close.arguments(JSONEncoder().encode(["pane": a.uuidString]))
        XCTAssertEqual(try explicit.target(in: [a, b], focused: b), a)
        XCTAssertThrowsError(try explicit.target(in: [b], focused: b))
    }

    func testLuaBrowserQueueRejectsScalarArgumentsInsteadOfClosingFocusedPane() throws {
        for scalar in [#""foo""#, "1"] {
            let raw = Data(#"{"client_actions":[{"action":"client.browser.close","args":\#(scalar)}]}"#.utf8)
            let item = try XCTUnwrap(RexRunActionResult(raw: raw).queued(sessionID: nil).first)
            XCTAssertThrowsError(try RexLocalPaneAction.close.arguments(item.args))
        }
    }

    func testQueuedFontActionsKeepOriginatingBlockAcrossFocusChanges() {
        let raw = Data(#"""
        {"client_actions":[
            {"action":"client.font.increase"},
            {"action":"pane.focus","args":{"direction":"right"}},
            {"action":"client.font.decrease"},
            {"action":"client.font.reset"}
        ]}
        """#.utf8)
        let result = RexRunActionResult(raw: raw)
        let queued = result.queued(sessionID: "session:s", blockID: "block:a")
        XCTAssertEqual(queued.map(\.blockID), ["block:a", nil, "block:a", "block:a"])

        let withoutBlock = result.queued(sessionID: "session:s")
        XCTAssertEqual(withoutBlock.map(\.action), queued.map(\.action))
        XCTAssertTrue(withoutBlock.allSatisfy { $0.blockID == nil && $0.sessionID == "session:s" })
    }

    func testLuaBrowserQueueKeepsOriginatingBlock() throws {
        let raw = Data(#"{"client_actions":[{"action":"client.browser.open","args":{"placement":"floating","url":"https://rootshell.com"}},{"action":"client.browser.reload"},{"action":"pane.split"}]}"#.utf8)
        let queued = RexRunActionResult(raw: raw).queued(sessionID: "session:s", blockID: "block:b")
        XCTAssertEqual(queued.map(\.blockID), ["block:b", "block:b", nil])
        let action = try XCTUnwrap(RexLocalPaneAction(rawValue: queued[0].action))
        XCTAssertEqual(try action.arguments(queued[0].args).placement, .floating)
        XCTAssertEqual(queued[1].action, "client.browser.reload")
    }

    func testFloatingLayersDecodeInStackOrder() throws {
        let window = #"{"window_id":"window:w","layers":[{"layer_id":"layer:t","kind":"tiled","bounds":[0,0,1,1],"layout":{"block_id":"block:a"},"blocks":[{"block_id":"block:a"}]},{"layer_id":"layer:f","kind":"floating","bounds":[0.1,0.2,0.5,0.4],"state":"minimized","layout":{"block_id":"block:b"},"blocks":[{"block_id":"block:b"}]},{"layer_id":"layer:g","kind":"floating","bounds":[0.3,0.3,0.6,0.6],"layout":{"block_id":"block:c"},"blocks":[{"block_id":"block:c"}]}]}"#
        let decoded = try Rex.decoder.decode(RexWindow.self, from: Data(window.utf8))
        XCTAssertEqual(decoded.tiledLayer?.layerId, "layer:t")
        XCTAssertEqual(decoded.floatingLayers.map(\.layerId), ["layer:f", "layer:g"])
        XCTAssertEqual(decoded.floatingLayers.map(\.isMinimized), [true, false])
        XCTAssertEqual(decoded.floatingLayers[0].bounds, RexRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
    }

    // MARK: - WebSocket and control channel

    func testControlChannelMatchesResponsesAndKeepsEventOrder() async throws {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(
            pipe: pipe, host: "rex", path: "/api/control", subprotocol: Rex.controlSubprotocol)
        var offset = try await acceptUpgrade(on: pipe, subprotocol: Rex.controlSubprotocol)
        let socket = try await opening

        let hello = RexHello(
            apiRevision: Rex.apiRevision, apiMinRevision: Rex.minimumRevision,
            client: RexClientInfo(platform: "ios", name: "rootshell", version: "1.0", label: nil))
        async let channelOpening = RexControlChannel.open(socket: socket, hello: hello, onClose: { _ in })
        try await pipe.waitForWritten(offset + 8)
        await pipe.feed(serverFrame(1, Data(#"{"type":"welcome","protocol":"rex.control.v1","limits":{"max_message_bytes":1048576},"client":{"id":"client:c","reconnect_token":"tok"},"api_revision":31}"#.utf8)))
        let channel = try await channelOpening
        XCTAssertEqual(channel.welcome.client?.id, "client:c")
        offset = await pipe.written.count

        // Two requests go out in call order; their answers come back swapped,
        // split across reads, with a ping and an event between them.
        let first = channel.send("session.list", RexEmptyPayload())
        let second = channel.send("server.status", RexEmptyPayload())
        try await pipe.waitForWritten(offset + 60)
        try await Task.sleep(for: .milliseconds(50))
        let sent = clientFrames(await pipe.written(from: offset)).filter { $0.opcode == 1 }
        XCTAssertEqual(sent.count, 2)
        let methods = try sent.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0.payload) as? [String: Any])["method"] as? String }
        XCTAssertEqual(methods, ["session.list", "server.status"])

        let answerTwo = serverFrame(1, Data(#"{"type":"response","id":"2","seq":3,"payload":{"instance_id":"i"}}"#.utf8))
        await pipe.feed(Data(answerTwo.prefix(10)))
        await pipe.feed(Data(answerTwo.dropFirst(10)) + serverFrame(9, Data("p".utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"event","seq":4,"payload":{"type":"keymap_changed","payload":{}}}"#.utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","seq":4,"error":{"code":"conflict","message":"busy","status":409}}"#.utf8)))

        let status = try await second.decoded(RexServerStatus.self)
        XCTAssertEqual(status.value.instanceId, "i")
        XCTAssertEqual(status.seq, 3)
        do {
            _ = try await first.value()
            XCTFail("expected an error")
        } catch let error as RexRemoteError {
            XCTAssertEqual(error.code, RexRemoteError.conflict)
        }
        var seen: [Int] = []
        for await (seq, _) in channel.events {
            seen.append(seq)
            break
        }
        XCTAssertEqual(seen, [4])
        // The ping was answered.
        let pongs = clientFrames(await pipe.written(from: offset)).filter { $0.opcode == 0xA }
        XCTAssertEqual(pongs.first?.payload, Data("p".utf8))
        channel.close()
    }

    func testARefusedUpgradeCarriesTheServersMessage() async throws {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(pipe: pipe, host: "rex", path: "/api/control", subprotocol: Rex.controlSubprotocol)
        try await pipe.waitForWritten(1)
        let body = #"{"error":"not allowed"}"#
        await pipe.feed(Data("HTTP/1.1 403 Forbidden\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8))
        do {
            _ = try await opening
            XCTFail("expected a refusal")
        } catch RexError.refused(let status, let message) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(message, "not allowed")
        }
    }

    func testDataTicketDecoding() {
        XCTAssertEqual(RexDataStream.decodeTicket("AAECAwQFBgcICQoLDA0ODw"), Data(0..<16))
        XCTAssertNil(RexDataStream.decodeTicket("short"))
    }
}

final class RexLinkTests: XCTestCase {

    private func waitUntil(_ limit: Duration = .seconds(3), _ condition: () async -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    private func openSocket() async throws -> (FakeRexPipe, RexWebSocket) {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(
            pipe: pipe, host: "rex", path: "/api/control", subprotocol: Rex.controlSubprotocol)
        _ = try await acceptUpgrade(on: pipe, subprotocol: Rex.controlSubprotocol)
        return (pipe, try await opening)
    }

    // MARK: - Policy

    func testSilenceLimitsFollowTheLinkAndTheOccasion() {
        let policy = RexLinkPolicy()
        let now = ContinuousClock.now
        for (roundTrip, returned, changed, inUse) in [
            (nil, 3.0, 5.0, 20.0), (0.05, 3, 5, 20), (0.8, 8, 8, 20), (1.5, 15, 15, 30), (9, 15, 15, 60)
        ] as [(TimeInterval?, Double, Double, Double)] {
            XCTAssertEqual(policy.limit(on: .returned, roundTrip: roundTrip, at: now), returned, accuracy: 0.001)
            XCTAssertEqual(policy.limit(on: .pathChanged, roundTrip: roundTrip, at: now), changed, accuracy: 0.001)
            XCTAssertEqual(policy.limit(on: .inUse, roundTrip: roundTrip, at: now), inUse, accuracy: 0.001)
        }
    }

    func testRedialsInARowNeedMoreSilenceUntilTheLinkSettles() {
        var policy = RexLinkPolicy()
        var now = ContinuousClock.now
        var limits: [TimeInterval] = []
        for _ in 0..<5 {
            limits.append(policy.limit(on: .inUse, roundTrip: nil, at: now))
            policy.noteRedial(at: now)
            now = now.advanced(by: .seconds(60))
        }
        XCTAssertEqual(limits, [20, 20, 40, 80, 120])
        // Coming back to the app never takes longer than on a slow link.
        XCTAssertEqual(policy.limit(on: .returned, roundTrip: nil, at: now), 15)
        now = now.advanced(by: .seconds(400))
        XCTAssertEqual(policy.limit(on: .inUse, roundTrip: nil, at: now), 20)
        policy.noteRedial(at: now)
        XCTAssertEqual(policy.limit(on: .inUse, roundTrip: nil, at: now), 20)
    }

    func testOnlyASilentConnectionIsRedialed() {
        let policy = RexLinkPolicy()
        let now = ContinuousClock.now
        func action(waiting: TimeInterval, silence: TimeInterval, stream: TimeInterval = 60, ssh: TimeInterval? = nil) -> RexLinkPolicy.Action {
            policy.action(on: .inUse, waiting: waiting, silence: silence, streamSilence: stream, sshAnswered: ssh, roundTrip: 1, at: now)
        }
        // The stalls that made a shorter limit redial over and over.
        XCTAssertEqual(action(waiting: 13, silence: 13), .wait)
        XCTAssertEqual(action(waiting: 20, silence: 20), .redial)
        // An answer queued behind a long download.
        XCTAssertEqual(action(waiting: 90, silence: 0.2), .wait)
        XCTAssertEqual(action(waiting: 12, silence: 5, ssh: 5), .wait)
        XCTAssertEqual(action(waiting: 14, silence: 11, ssh: 11), .reopenStream)
        // Its answer is queued behind a large message on the same stream.
        XCTAssertEqual(action(waiting: 60, silence: 0.1, stream: 0.1, ssh: 55), .wait)
    }

    // MARK: - Watch

    /// Looks every half second from `range.lowerBound` to its end, and tells
    /// when anything was to be done.
    private func run(
        _ watch: inout RexLinkWatch, _ start: ContinuousClock.Instant, _ range: ClosedRange<Double>,
        sshAnswersAfter: Double? = nil, _ sight: (inout RexLinkWatch.Sight, Double) -> Void
    ) -> [String] {
        var log: [String] = []
        for step in stride(from: range.lowerBound, through: range.upperBound, by: 0.5) {
            let now = start.advanced(by: .seconds(step))
            var seen = RexLinkWatch.Sight(now: now, isStream: true, streamHeard: start)
            sight(&seen, step)
            for action in watch.look(seen) {
                log.append("\(action)@\(step)")
                guard action == .ask else { continue }
                watch.asked(at: now)
                if let sshAnswersAfter { watch.answered(askedAt: now, at: now.advanced(by: .seconds(sshAnswersAfter))) }
            }
        }
        return log
    }

    func testADeadConnectionInUseIsShownAskedAndRedialed() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...21) { sight, _ in sight.waitingSince = start },
                       ["ask@2.0", "showWaiting@3.5", "redial@20.0"])
    }

    func testAStuckStreamIsReopenedOnceAndTheConnectionKept() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...13, sshAnswersAfter: 0.5) { sight, step in
            sight.waitingSince = start
            sight.streamHeard = start
            if step >= 2.5 { sight.sshHeard = start.advanced(by: .seconds(2.5)) }
        }, ["ask@2.0", "showWaiting@3.5", "reopenStream@12.5"])
        // In the backoff before the next connection there is nothing to hide.
        XCTAssertEqual(run(&watch, start, 13.5...16) { _, _ in }, [])
    }

    func testASlowStreamThatStillDeliversIsLeftAlone() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...90, sshAnswersAfter: 1) { sight, _ in
            sight.waitingSince = start
            sight.streamHeard = sight.now
            sight.sshHeard = sight.now
        }, ["ask@2.0"])
    }

    func testAPingUnansweredWhileTheReaderIsBusyIsNoSilence() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...60, sshAnswersAfter: 1) { sight, step in
            sight.waitingSince = start
            // Every other look finds the reader decoding what just came.
            sight.streamHeard = step.truncatingRemainder(dividingBy: 1) == 0 ? sight.now : nil
            sight.sshHeard = sight.now
        }, ["ask@2.0"])
    }

    func testStallsShorterThanTheLimitOnlyShow() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...15) { sight, step in if step < 13 { sight.waitingSince = start } },
                       // The question to SSH is still out: it was stalled as well.
                       ["ask@2.0", "showWaiting@3.5"])
        watch.answered(askedAt: start.advanced(by: .seconds(2)), at: start.advanced(by: .seconds(15)))
        XCTAssertEqual(run(&watch, start, 15.5...16) { _, _ in }, ["hideWaiting@15.5"])
    }

    func testComingBackAsksAtOnceAndAPathChangeDoesNotStartOver() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start.advanced(by: .seconds(-600)))
        XCTAssertTrue(watch.check(.returned, at: start))
        watch.asked(at: start)
        XCTAssertFalse(watch.check(.pathChanged, at: start.advanced(by: .seconds(1))))
        // A ping sent before the suspension does not count its ten minutes.
        XCTAssertEqual(run(&watch, start, 0...3) { sight, _ in sight.waitingSince = start.advanced(by: .seconds(-600)) },
                       ["redial@3.0"])
        // A second return soon after gets its full time again.
        watch = RexLinkWatch(at: start)
        XCTAssertTrue(watch.check(.returned, at: start))
        watch.asked(at: start)
        XCTAssertTrue(watch.check(.returned, at: start.advanced(by: .seconds(10))))
        XCTAssertEqual(run(&watch, start, 10...13) { _, _ in }, ["redial@13.0"])
    }

    func testAnAttemptOverADeadConnectionIsRedialedToo() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        XCTAssertEqual(run(&watch, start, 0...20) { sight, _ in
            sight.waitingSince = start
            sight.isStream = false
        }, ["ask@2.0", "redial@20.0"])
    }

    func testAnAbandonedConnectionResumesOnlyOnceItAnswers() {
        let start = ContinuousClock.now
        var watch = RexLinkWatch(at: start)
        _ = run(&watch, start, 0...20) { sight, _ in sight.waitingSince = start }
        watch.abandoned(at: start.advanced(by: .seconds(20)))
        XCTAssertEqual(run(&watch, start, 20.5...80) { sight, _ in
            sight.waitingSince = start
            sight.sshHeard = start
        }, [])
        XCTAssertEqual(run(&watch, start, 80.5...81) { sight, _ in sight.sshHeard = start.advanced(by: .seconds(80)) },
                       ["resume@80.5"])
    }

    // MARK: - Sockets

    func testClosingOverADeadLinkDoesNotWaitForTheCloseFrame() async throws {
        let (pipe, socket) = try await openSocket()
        await pipe.stallWrites()
        socket.close()
        let closed = await waitUntil(.seconds(8)) { await pipe.isClosed }
        XCTAssertTrue(closed)
    }

    func testAnUnansweredPingReportsSilenceOnce() async throws {
        let (pipe, socket) = try await openSocket()
        let reading = Task { while true { _ = try await socket.receive() } }
        let silences = OSAllocatedUnfairLock(initialState: 0)
        let pinger = RexPinger(socket: socket, every: 0.05, limit: 0.4) { silences.withLock { $0 += 1 } }
        // Other traffic is life as well, though the ping stays unanswered.
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(60))
            await pipe.feed(serverFrame(1, Data("{}".utf8)))
        }
        XCTAssertEqual(silences.withLock { $0 }, 0)
        XCTAssertNotNil(pinger.waitingSince)
        let reported = await waitUntil { silences.withLock { $0 } == 1 }
        XCTAssertTrue(reported)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(silences.withLock { $0 }, 1)
        reading.cancel()
        socket.abort()
    }

    func testAReaderThatIsBusyIsNotSilence() async throws {
        let (_, socket) = try await openSocket()
        let silences = OSAllocatedUnfairLock(initialState: 0)
        let pinger = RexPinger(socket: socket, every: 0.05, limit: 0.2) { silences.withLock { $0 += 1 } }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(pinger.silence(at: .now))
        XCTAssertEqual(silences.withLock { $0 }, 0)
        socket.abort()
    }

    func testAnAnsweredPingMeasuresTheRoundTrip() async throws {
        let (pipe, socket) = try await openSocket()
        let offset = await pipe.written.count
        let reading = Task { while true { _ = try await socket.receive() } }
        let pinger = RexPinger(socket: socket, every: 60, limit: nil)
        pinger.ask()
        pinger.ask()
        try await pipe.waitForWritten(offset + 7)
        try await Task.sleep(for: .milliseconds(100))
        let pings = clientFrames(await pipe.written(from: offset)).filter { $0.opcode == 9 }
        XCTAssertEqual(pings.count, 1)
        await pipe.feed(serverFrame(10, pings[0].payload))
        let answered = await waitUntil { pinger.waitingSince == nil }
        XCTAssertTrue(answered)
        XCTAssertGreaterThan(try XCTUnwrap(pinger.roundTrip), 0.09)
        reading.cancel()
        socket.abort()
    }

    func testManySmallFramesInOneReadKeepTheirOrder() async throws {
        let (pipe, socket) = try await openSocket()
        var bytes = Data()
        for index in 0..<20_000 { bytes.append(serverFrame(1, Data(String(index).utf8))) }
        await pipe.feed(bytes)
        let start = ContinuousClock.now
        for index in 0..<20_000 {
            guard case .text(let data) = try await socket.receive() else { return XCTFail("not text") }
            if data != Data(String(index).utf8) { return XCTFail("frame \(index)") }
        }
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        socket.abort()
    }

    func testBrokenControlFramesEndTheConnection() async throws {
        for frame in [serverFrame(9, Data("x".utf8), fin: false), serverFrame(9, Data(repeating: 1, count: 200))] {
            let (pipe, socket) = try await openSocket()
            await pipe.feed(frame)
            do {
                _ = try await socket.receive()
                XCTFail("accepted")
            } catch RexWebSocketError.protocolViolation {}
            let closed = await waitUntil { await pipe.isClosed }
            XCTAssertTrue(closed)
        }
    }

    // MARK: - Control channel

    func testAnEventThatCannotBeReadCountsAsLost() async throws {
        let (pipe, channel, _) = try await openControlChannel()
        await pipe.feed(serverFrame(1, Data(#"{"type":"event","seq":5,"payload":{"type":"client_prompt_requested","payload":{"call_id":"c","session_id":"s","prompt":{}}}}"#.utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"event","seq":6,"payload":{"type":"keymap_changed","payload":{}}}"#.utf8)))
        var seen: [Int] = []
        for await (seq, event) in channel.events {
            seen.append(seq)
            if seq == 5 {
                guard case .dropped(_, let session, _) = event else { return XCTFail("\(event)") }
                XCTAssertEqual(session, "s")
            } else {
                break
            }
        }
        XCTAssertEqual(seen, [5, 6])
        channel.close()
    }

    func testARefusalInAnUnknownShapeStillAnswersItsRequest() async throws {
        let (pipe, channel, _) = try await openControlChannel()
        let response = channel.send("session.list", RexEmptyPayload())
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","seq":1,"error":{"message":"no"}}"#.utf8)))
        do {
            _ = try await response.value()
            XCTFail("expected an error")
        } catch let error as RexRemoteError {
            XCTAssertEqual(error.message, "no")
        }
        channel.close()
    }

    func testTheServersCloseFrameIsAnsweredBeforeThePipeCloses() async throws {
        let (pipe, channel, offset) = try await openControlChannel()
        await pipe.slowWrites(.milliseconds(200))
        await pipe.feed(serverFrame(8, Data([0x03, 0xE9])))
        for await _ in channel.events {}
        let closed = await waitUntil { await pipe.isClosed }
        XCTAssertTrue(closed)
        let sent = clientFrames(await pipe.written(from: offset))
        XCTAssertEqual(sent.map(\.opcode), [8])
    }

    func testGarbageClosesTheSocketAsWell() async throws {
        let (pipe, channel, _) = try await openControlChannel()
        let response = channel.send("session.list", RexEmptyPayload())
        await pipe.feed(serverFrame(1, Data("not json".utf8)))
        do {
            _ = try await response.value()
            XCTFail("expected the connection to end")
        } catch RexError.closed {}
        let closed = await waitUntil { await pipe.isClosed }
        XCTAssertTrue(closed)
    }

    // MARK: - Opening

    func testOpeningEndsAtItsLimitAndClosesWhatComesLate() async throws {
        let pipe = FakeRexPipe()
        var transport = RexPipeTransport(isRemote: true, dial: {
            // A channel open on a dead link ignores cancellation.
            await withCheckedContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { done.resume() }
            }
            return pipe
        })
        transport.openTimeout = 0.2
        let start = ContinuousClock.now
        do {
            _ = try await transport.openSocket(path: "/api/control", subprotocol: Rex.controlSubprotocol)
            XCTFail("expected a timeout")
        } catch RexError.timedOut {}
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
        let closed = await waitUntil { await pipe.isClosed }
        XCTAssertTrue(closed)
    }

    func testADialWithLimitsOfItsOwnMayOutlastTheHandshakeLimit() async throws {
        let pipe = FakeRexPipe()
        var transport = RexPipeTransport(isRemote: true, dialLimitsItself: true, dial: {
            // Two relays that never answer, then one that does.
            try await Task.sleep(for: .milliseconds(500))
            return pipe
        })
        transport.openTimeout = 0.2
        async let opening = transport.openSocket(path: "/api/control", subprotocol: Rex.controlSubprotocol)
        _ = try await acceptUpgrade(on: pipe, subprotocol: Rex.controlSubprotocol)
        try await opening.abort()
    }

    func testOnlyRefusalsCountAgainstAStream() {
        let repeating: [Error] = [
            RexDataStreamError.rejected(reason: 0x06), RexDataStreamError.rejected(reason: 0x07),
            RexWebSocketError.handshake("x"), RexError.malformed("x"), RexError.refused(status: 500, message: ""), RexWebSocketError.tooLarge,
            RexRemoteError(code: "not_found", message: "", status: 404)
        ]
        for error in repeating { XCTAssertTrue(RexDataStreamError.isLikelyToRepeat(error), "\(error)") }
        let passing: [Error] = [
            RexDataStreamError.interrupted, RexDataStreamError.rejected(reason: 0x01), RexError.closed,
            RexError.timedOut(method: "x"), RexWebSocketError.closed(code: 1006, reason: ""), URLError(.timedOut)
        ]
        for error in passing { XCTAssertFalse(RexDataStreamError.isLikelyToRepeat(error), "\(error)") }
    }

    func testOpeningReturnsWhatFinishedBeforeAnyoneWaited() async throws {
        for _ in 0..<200 {
            let value = try await rexBounded(5, discard: { _ in XCTFail("discarded") }) { 7 }
            XCTAssertEqual(value, 7)
        }
    }

    func testAnUpgradeCutShortIsAnInterruptionAndAWrongOneIsNot() async throws {
        for (answer, isHandshake) in [
            (nil, false),
            ("HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: wrong\r\n\r\n", true)
        ] as [(String?, Bool)] {
            let pipe = FakeRexPipe()
            async let opening = RexWebSocket.connect(pipe: pipe, host: "rex", path: "/api/data", subprotocol: "x")
            try await pipe.waitForWritten(1)
            if let answer { await pipe.feed(Data(answer.utf8)) } else { await pipe.finish() }
            do {
                _ = try await opening
                XCTFail("opened")
            } catch {
                XCTAssertEqual(RexDataStreamError.isLikelyToRepeat(error), isHandshake, "\(error)")
            }
        }
    }

    func testAWelcomeThatNeverComesEndsTheAttempt() async throws {
        let (pipe, socket) = try await openSocket()
        let hello = RexHello(
            apiRevision: Rex.apiRevision, apiMinRevision: Rex.minimumRevision,
            client: RexClientInfo(platform: "ios", name: "rootshell", version: "1.0", label: nil))
        do {
            _ = try await RexControlChannel.open(socket: socket, hello: hello, timeout: 0.2, onClose: { _ in })
            XCTFail("opened")
        } catch RexWebSocketError.closed {}
        let closed = await waitUntil { await pipe.isClosed }
        XCTAssertTrue(closed)
    }

    func testADataHandshakeWithoutAnAnswerIsAnInterruption() async throws {
        let pipe = FakeRexPipe()
        var transport = RexPipeTransport(isRemote: true, dial: { pipe })
        transport.openTimeout = 0.3
        async let opening = RexDataStream.open(transport: transport, ticket: "AAECAwQFBgcICQoLDA0ODw")
        _ = try await acceptUpgrade(on: pipe, subprotocol: Rex.terminalSubprotocol)
        do {
            _ = try await opening
            XCTFail("expected an interruption")
        } catch RexDataStreamError.interrupted {}
    }
}

/// Hands the exchange one scripted connection per request.
private actor FakePairingServer {
    private var replies: [(status: String, body: String)]
    private(set) var requests: [String] = []

    init(_ replies: [(status: String, body: String)]) {
        self.replies = replies
    }

    func connect() async throws -> FakeRexPipe {
        guard !replies.isEmpty else { throw RexError.closed }
        let reply = replies.removeFirst()
        let pipe = FakeRexPipe()
        Task {
            try await pipe.waitForWritten(1)
            requests.append(String(decoding: await pipe.written(from: 0), as: UTF8.self))
            let head = "HTTP/1.1 \(reply.status)\r\nContent-Type: application/json\r\n"
                + "Content-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n\r\n"
            await pipe.feed(Data((head + reply.body).utf8))
            await pipe.finish()
        }
        return pipe
    }
}

final class RexPairingTests: XCTestCase {

    func testPairingLinkParses() {
        let parsed = RexScannedCode.parse("  rex://pair?a=rxAQID-_&n=My%20Studio&t=tok-_9\n")
        XCTAssertEqual(parsed, .pairing(RexPairingLink(address: "rxAQID-_", serverName: "My Studio", token: "tok-_9")))
        XCTAssertEqual(RexScannedCode.parse("rex://pair?a=rxAQID&t=t"),
                       .pairing(RexPairingLink(address: "rxAQID", serverName: "", token: "t")))
    }

    func testOtherTextIsNotAPairingLink() {
        for text in [
            "", "hello", "rex://pair", "rex://pair?a=rxAQID", "rex://pair?t=tok", "rex://pair?a=AQID&t=tok",
            "rex://pair?a=rxAQID&a=rxAQID&t=tok", "rex://pair?a=rxAQ ID&t=tok", "rex://open?a=rxAQID&t=tok",
            "http://studio.example.ts.net", "https://user@studio.example.ts.net",
            // Other pages: a server's code is its bare address.
            "https://apps.apple.com/us/app/some-app/id123", "https://studio.example.ts.net/some/path",
            "https://studio.example.ts.net?x=1", "https://localhost"
        ] {
            XCTAssertNil(RexScannedCode.parse(text), text)
        }
    }

    func testATailnetAddressIsABareHost() {
        XCTAssertEqual(RexScannedCode.parse("https://Studio.example.ts.net/"),
                       .tailnet(URL(string: "https://studio.example.ts.net")!))
        XCTAssertEqual(RexScannedCode.parse("https://studio.example.ts.net:8443"),
                       .tailnet(URL(string: "https://studio.example.ts.net:8443")!))
    }

    func testBundledRelaysPreservePairingOrder() throws {
        let relays = try RexRelayList.resolve([1028, 1024, 1001])
        XCTAssertEqual(relays.map(\.id), [1028, 1001])
        XCTAssertEqual(relays.map(\.host), ["derp28b.tailscale.com", "derp1f.tailscale.com"])
        XCTAssertEqual(try RexRelayList.resolve([901, 902]).map(\.host), ["derp27c.tailscale.com", "derp18c.tailscale.com"])
        XCTAssertEqual(try RexRelayList.resolve([901, 1001]).first?.id, 1001)
        XCTAssertThrowsError(try RexRelayList.resolve([9999]))
    }

    func testHTTPResponseBodies() throws {
        let plain = try RexHTTP.parse(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8))
        XCTAssertEqual(plain.status, 200)
        XCTAssertEqual(plain.body, Data("{}".utf8))
        let chunked = try RexHTTP.parse(Data(
            "HTTP/1.1 403 Forbidden\r\nTransfer-Encoding: chunked\r\n\r\n4\r\n{\"a\"\r\n3;x=1\r\n:1}\r\n0\r\n\r\n".utf8))
        XCTAssertEqual(chunked.status, 403)
        XCTAssertEqual(chunked.body, Data(#"{"a":1}"#.utf8))
        XCTAssertThrowsError(try RexHTTP.parse(Data("nonsense".utf8)))
    }

    func testAskingReturnsTheCodeToShow() async throws {
        let server = FakePairingServer([("200 OK", #"{"state":"waiting","code":"123456"}"#)])
        let code = try await RexPairingExchange.ask(token: "tok", deviceName: "Test Phone") { try await server.connect() }
        XCTAssertEqual(code, "123456")
        let request = await server.requests.first ?? ""
        XCTAssertTrue(request.hasPrefix("POST /pair HTTP/1.1\r\n"), request)
        XCTAssertTrue(request.contains(#""token":"tok""#))
        XCTAssertTrue(request.contains(#""name":"Test Phone""#))
    }

    func testAUsedLinkIsReported() async {
        let server = FakePairingServer([("403 Forbidden", #"{"reason":"not_pairing","error":"stopped"}"#)])
        do {
            _ = try await RexPairingExchange.ask(token: "old", deviceName: "x") { try await server.connect() }
            XCTFail("expected the link to be refused")
        } catch {
            XCTAssertEqual(error as? RexPairingError, .linkStopped)
        }
    }

    func testWaitingAsksAgainUntilAllowed() async throws {
        let server = FakePairingServer([
            ("200 OK", #"{"state":"waiting","code":"123456"}"#),
            ("200 OK", #"{"state":"allowed"}"#)
        ])
        try await RexPairingExchange.waitUntilAllowed { try await server.connect() }
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.hasPrefix("GET /pair HTTP/1.1\r\n") })
    }

    func testARefusalEndsTheWait() async {
        let server = FakePairingServer([("200 OK", #"{"state":"refused"}"#)])
        do {
            try await RexPairingExchange.waitUntilAllowed { try await server.connect() }
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? RexPairingError, .refused)
        }
    }
}

final class RexWindowingTests: XCTestCase {

    func testThemeSendsNamedColorsAndOnlyChangedOnesBeyond() throws {
        var palette: [RexTerminalMethod.SetTheme.RGB] = (0..<256).map { index in
            RexTerminalMethod.SetTheme.standardColor(index) ?? (UInt8(index), 0, 0)
        }
        palette[200] = (1, 2, 3)
        let theme = RexTerminalMethod.SetTheme(
            foreground: (0xd6, 0xde, 0xeb), background: (0x01, 0x16, 0x27), cursor: (0x80, 0xa4, 0xc2),
            palette: palette, isLight: false)
        XCTAssertEqual(theme.foreground, "#d6deeb")
        XCTAssertEqual(theme.background, "#011627")
        XCTAssertEqual(theme.cursor, "#80a4c2")
        XCTAssertEqual(theme.scheme, "dark")
        XCTAssertEqual(theme.palette.count, 17)
        XCTAssertEqual(theme.palette.first, "0=#000000")
        XCTAssertEqual(theme.palette[15], "15=#0f0000")
        XCTAssertEqual(theme.palette.last, "200=#010203")

        let call = RexBlockCall(sessionId: "s", blockId: "b", args: theme)
        let json = try JSONSerialization.jsonObject(with: Rex.encoder.encode(call)) as? [String: Any]
        XCTAssertEqual(json?["session_id"] as? String, "s")
        XCTAssertEqual((json?["args"] as? [String: Any])?["scheme"] as? String, "dark")
    }

    func testStandardPaletteMatchesTheColorCubeAndGrayRamp() {
        XCTAssertNil(RexTerminalMethod.SetTheme.standardColor(15))
        XCTAssertTrue(RexTerminalMethod.SetTheme.standardColor(16)! == (0, 0, 0))
        XCTAssertTrue(RexTerminalMethod.SetTheme.standardColor(196)! == (255, 0, 0))
        XCTAssertTrue(RexTerminalMethod.SetTheme.standardColor(231)! == (255, 255, 255))
        XCTAssertTrue(RexTerminalMethod.SetTheme.standardColor(232)! == (8, 8, 8))
        XCTAssertTrue(RexTerminalMethod.SetTheme.standardColor(255)! == (238, 238, 238))
    }

    func testEqualBordersGiveEveryPaneAlongADirectionTheSameShare() throws {
        // Three columns, the last split into two rows.
        let json = #"""
        {"rect":[0,0,1,1],"split":{"split_id":"s1","direction":"horizontal","ratio":0.2,
          "before":{"rect":[0,0,0.2,1],"block_id":"a"},
          "after":{"rect":[0.2,0,0.8,1],"split":{"split_id":"s2","direction":"horizontal","ratio":0.9,
            "before":{"rect":[0.2,0,0.7,1],"block_id":"b"},
            "after":{"rect":[0.9,0,0.1,1],"split":{"split_id":"s3","direction":"vertical","ratio":0.3,
              "before":{"rect":[0.9,0,0.1,0.3],"block_id":"c"},
              "after":{"rect":[0.9,0.3,0.1,0.7],"block_id":"d"}}}}}}}
        """#
        let layout = try Rex.decoder.decode(RexLayoutNode.self, from: Data(json.utf8))
        let borders = layout.equalBorders
        XCTAssertEqual(borders.count, 3)
        XCTAssertEqual(borders[0].before, "a")
        XCTAssertEqual(borders[0].after, "b")
        XCTAssertEqual(borders[0].ratio, 1.0 / 3, accuracy: 0.0001)
        XCTAssertEqual(borders[1], RexLayoutNode.Border(horizontal: true, before: "b", after: "c", ratio: 0.5))
        XCTAssertEqual(borders[2], RexLayoutNode.Border(horizontal: false, before: "c", after: "d", ratio: 0.5))
    }

    func testProcessResultPrefersTheForegroundDirectory() throws {
        let both = #"{"child":{"pid":1,"name":"zsh","cwd":"/Users/x"},"foreground":{"pid":2,"name":"vim","cwd":"/Users/x/project"}}"#
        XCTAssertEqual(try Rex.decoder.decode(RexProcessResult.self, from: Data(both.utf8)).workingDirectory, "/Users/x/project")
        let unreadable = #"{"child":{"pid":1,"name":"zsh","cwd":"/Users/x"},"foreground":{"pid":2,"name":"sudo"}}"#
        XCTAssertEqual(try Rex.decoder.decode(RexProcessResult.self, from: Data(unreadable.utf8)).workingDirectory, "/Users/x")
        XCTAssertNil(try Rex.decoder.decode(RexProcessResult.self, from: Data("{}".utf8)).workingDirectory)
    }
}

final class RexServerLocationTests: XCTestCase {

    func testAskingNeverStartsAServerUnlessTold() {
        let quiet = RexServerLocation.command(autostart: false, pathPrefix: "PATH=/x:$PATH; ")
        XCTAssertTrue(quiet.command.contains("--autostart=false"))
        XCTAssertTrue(quiet.command.hasPrefix("sh -lc 'PATH=/x:$PATH; "))
        XCTAssertTrue(quiet.command.contains("::REX_START_\(quiet.nonce)::"))
        // The script sits inside single quotes.
        XCTAssertEqual(quiet.command.filter { $0 == "'" }.count, 2)
        XCTAssertTrue(RexServerLocation.command(autostart: true, pathPrefix: "").command.contains("--autostart=true"))
    }

    func testRootplexIgnoresSavedServerAndRexNeverStartsRootplex() {
        let rp = RexServerLocation.command(autostart: true, pathPrefix: "", kind: .rootplex).command
        XCTAssertTrue(rp.contains("-S rootplex --autostart=true"))
        XCTAssertFalse(rp.contains("command -v rex "))
        XCTAssertFalse(rp.contains("Library/Application Support"))
        XCTAssertEqual(rp.filter { $0 == "'" }.count, 2)
        let rex = RexServerLocation.command(autostart: true, pathPrefix: "", kind: .rex).command
        XCTAssertFalse(rex.contains("rootplex"))
        XCTAssertTrue(rex.contains("Darwin"))
    }

    func testUnixEndpointsRespectRemoteStateDirectory() {
        for (endpoint, expected) in [
            ("unix:///home/u/.local/state/rex/server.sock", "/home/u/.local/state/rex/server.sock"),
            ("unix:///srv/state%20dir/100%25/rootplex/server.sock", "/srv/state dir/100%/rootplex/server.sock"),
            ("/run/user/502/test%20.sock", "/run/user/502/test%20.sock")
        ] {
            let output = """
            ::REX_START_n::
            ::REX:INSTALLED::
            {"endpoint":"\(endpoint)"}
            ::REX_END_n::
            """
            XCTAssertEqual(RexServerLocation.parse(output, nonce: "n"),
                           .server(.init(socketPath: expected, hostID: nil, version: nil)))
        }
    }

    func testIdentityFromPrimaryListenerOverPairingAndTailnet() throws {
        for product in ["rootplex", "rex"] {
            let json = """
            {"instance_id":"one","listeners":[{"primary":true,"endpoint":"unix:///srv/\(product)/server.sock"},
            {"primary":false,"endpoint":"unix:///srv/rootplex/server.sock"}]}
            """
            let status = try Rex.decoder.decode(RexServerStatus.self, from: Data(json.utf8))
            XCTAssertEqual(status.isRootplex, product == "rootplex")
        }
    }

    func testAnswerReadsTheSocketFromTheServersEndpoint() {
        let output = """
        motd noise
        ::REX_START_ab12::
        ::REX:INSTALLED::
        {"endpoint":"unix:///Users/x/Library/Application%20Support/rex/server.sock","host_id":"h1","rex_version":"1.0.1","session_count":2}
        ::REX_END_ab12::
        """
        XCTAssertEqual(RexServerLocation.parse(output, nonce: "ab12"), .server(RexServerLocation(
            socketPath: "/Users/x/Library/Application Support/rex/server.sock", hostID: "h1", version: "1.0.1")))
    }

    func testAnswerTellsNotInstalledFromNotRunning() {
        XCTAssertEqual(RexServerLocation.parse("::REX_START_n1::\n::REX_END_n1::", nonce: "n1"), .notInstalled)
        XCTAssertEqual(
            RexServerLocation.parse("::REX_START_n1::\n::REX:INSTALLED::\n::REX_END_n1::", nonce: "n1"), .notRunning)
        XCTAssertEqual(
            RexServerLocation.parse(
                "::REX_START_n1::\n::REX:INSTALLED::\n{\"endpoint\":\"https://rex.example.ts.net\"}\n::REX_END_n1::",
                nonce: "n1"),
            .notRunning)
        // Cut off, or another command's markers.
        XCTAssertNil(RexServerLocation.parse("::REX_START_n1::\n::REX:INSTALLED::", nonce: "n1"))
        XCTAssertNil(RexServerLocation.parse("::REX_START_n2::\n::REX_END_n2::", nonce: "n1"))
    }
}

final class RexDiscoveryTests: XCTestCase {

    func testEveryCallLeavesAStoppedServerStopped() {
        let section = RexDiscoveryCommand.section(nonce: "n1", skipCaptures: false)
        for kind in RexServerKind.allCases {
            let calls = section.components(separatedBy: kind.invocation + " --").dropFirst()
            XCTAssertEqual(calls.count, 5)
            XCTAssertFalse(section.contains("hosts list"))
            let directory = RexDiscoveryCommand.directory(kind, nonce: "n1")
            XCTAssertTrue(directory.contains(kind.invocation + " --autostart=false --timeout 3s hosts list --json"))
            XCTAssertTrue(calls.allSatisfy { $0.hasPrefix("autostart=false ") })
        }
        XCTAssertTrue(section.contains("command -v rootplex"))
        XCTAssertTrue(section.contains("command -v rex "))
        XCTAssertFalse(section.contains("'"))
        XCTAssertFalse(RexDiscoveryCommand.section(nonce: "n1", skipCaptures: true).contains("capture"))
    }

    private func section(_ kind: RexServerKind, instance: String) -> String {
        let tag = RexDiscoveryCommand.tag(kind, "n")
        return """
        \(RexDiscoveryCommand.startMarker(tag))
        ::REX_START_\(tag)::
        ::REX:INSTALLED::
        {"instance_id":"\(instance)","endpoint":"unix:///srv/\(kind.rawValue)/server.sock"}
        ::REX_END_\(tag)::
        {"sessions":[{"session_id":"same","label":"work"}]}
        ::REXD:CLIENTS::
        {"clients":[]}
        ::REXD:CAP:same::
        \(kind.name)
        \(RexDiscoveryCommand.endMarker(tag))
        """
    }

    func testCoexistingDaemonsKeepSeparateSocketsAndCaptures() {
        let output = section(.rex, instance: "r") + "\n" + section(.rootplex, instance: "p")
        let sessions = RexDiscoveryParser.parse(output: output, nonce: "n")
        XCTAssertEqual(sessions.map(\.kind), [.rootplex, .rex])
        XCTAssertEqual(sessions.map(\.socketPath), ["/srv/rootplex/server.sock", "/srv/rex/server.sock"])
        XCTAssertEqual(sessions.map(\.capturedContent), ["rootplex", "Rex"])
    }

    func testCompatibilityListenerIsShownOnceAndMissingServerDoesNotHideOther() {
        let rp = section(.rootplex, instance: "same")
        let rex = section(.rex, instance: "same")
        for output in [rp, rex + "\n" + rp, rp + "\n" + rex] {
            XCTAssertEqual(RexDiscoveryParser.parse(output: output, nonce: "n").map(\.kind), [.rootplex])
        }
        XCTAssertEqual(RexDiscoveryParser.parse(output: rex, nonce: "n").map(\.kind), [.rex])
    }

    func testSavedHostsOnlyUseLocalSocketPaths() {
        let output = """
        ::REX_NODE_n::host.example.org
        ::REX_HOSTS_rex_n::
        {"hosts":[null,{"label":"network","endpoints":["https://remote","host:1234"]},
        {"label":"bridge","endpoints":["unix:///tmp/a%20b%25","ssh://user@host/run/second.sock",
        "unix://relative","unix:///tmp/%00","unix:///tmp/%0A","ssh://elsewhere/tmp/wrong"]}]}
        ::REX_HOSTS_END_rex_n::
        ::REX_HOSTS_rootplex_n::
        {"hosts":[{"label":"native","endpoints":["/tmp/100%"]}],"hash":"v1"}
        ::REX_HOSTS_END_rootplex_n::
        """
        XCTAssertEqual(RexDiscoveryParser.hosts(output: output, nonce: "n"), [
            RexDiscoveryHost(kind: .rootplex, label: "native", paths: ["/tmp/100%"]),
            RexDiscoveryHost(kind: .rex, label: "bridge", paths: ["/tmp/a b%", "/run/second.sock"])
        ])
        XCTAssertTrue(RexDiscoveryParser.hosts(output: output, nonce: "other").isEmpty)
    }

    func testRexHomeWrapperAndForwardedSSHPorts() {
        let output = """
        ::REX_HOSTS_rex_n::
        {"home":{"this_machine":true},"hosts":[
          {"host":{"label":"bridge","endpoints":["ssh://user@localhost:22/tmp/local"]},"from":"home","held":false},
          {"host":{"label":"vm","endpoints":["ssh://localhost:2222/tmp/wrong","ssh://127.0.0.1:2200/tmp/wrong"]}}
        ]}
        ::REX_HOSTS_END_rex_n::
        """
        XCTAssertEqual(RexDiscoveryParser.hosts(output: output, nonce: "n"), [
            RexDiscoveryHost(kind: .rex, label: "bridge", paths: ["/tmp/local"])
        ])
    }

    func testLargeAliasesDoNotCostDistinctServersTheirSessions() {
        let preview = String(repeating: "x", count: 150 * 1024)
        for order in [[0, 1, 2], [2, 1, 0], [1, 0, 2]] {
            var results = RexSavedSessions(defaults: [], limit: 256 * 1024)
            for i in order {
                let host = RexDiscoveryHost(kind: .rex, label: "host-\(i)", paths: ["/tmp/\(i)"])
                let reply = section(.rex, instance: i < 2 ? "alias" : "other")
                    .replacingOccurrences(of: "/srv/rex/server.sock", with: host.paths[0])
                    .replacingOccurrences(of: "\nRex\n", with: "\n\(preview)\n")
                results.insert(host, index: i, reply: reply, nonce: "n")
            }
            XCTAssertEqual(results.sessions.map(\.hostLabel), ["host-0", "host-2"])
            XCTAssertEqual(results.sessions.map { $0.capturedContent?.utf8.count }, [preview.utf8.count, nil])
        }
    }

    func testSmallerPreferredAliasReleasesSpaceForOtherServers() {
        for padding in [600, 850] {
            for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
                var results = RexSavedSessions(defaults: [], limit: 1200)
                for i in order {
                    let host = RexDiscoveryHost(kind: .rex, label: "host-\(i)", paths: ["/tmp/\(i)"])
                    let metadata = String(repeating: " ", count: i == 1 ? padding : 0)
                    let preview = String(repeating: "x", count: i == 2 ? 300 : 10)
                    let reply = metadata + section(.rex, instance: i < 2 ? "alias" : "other")
                        .replacingOccurrences(of: "/srv/rex/server.sock", with: host.paths[0])
                        .replacingOccurrences(of: "\nRex\n", with: "\n\(preview)\n")
                    results.insert(host, index: i, reply: reply, nonce: "n")
                }
                XCTAssertEqual(results.sessions.map(\.hostLabel), ["host-0", "host-2"], "\(order)")
                XCTAssertEqual(results.sessions.map { $0.capturedContent?.utf8.count }, [10, 300], "\(order)")
            }
        }
    }

    @MainActor
    func testCancellationReleasesPickerWaitingForStalledDirectory() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            await RexSavedHostDiscovery.discover(
                output: "::REX_CLI_rex_n::", nonce: "n", defaults: [],
                skipCaptures: false, limit: 256 * 1024
            ) { _, _ in
                signal.yield()
                await Task.detached { try? await Task.sleep(for: .seconds(2)) }.value
                return ""
            }
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        let start = ContinuousClock.now
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    @MainActor
    func testOverflowRetryUsesRemainingHelperTimeout() async {
        let fast = section(.rex, instance: "fast")
        let rows = await RexSavedHostDiscovery.discover(
            output: "::REX_CLI_rex_n::", nonce: "n", defaults: [],
            skipCaptures: false, limit: 256 * 1024, timeout: .seconds(1)
        ) { command, remaining in
            if command.contains("hosts list") {
                return """
                ::REX_HOSTS_rex_n::
                {"hosts":[{"label":"fast","endpoints":["unix:///srv/rex/server.sock"]}]}
                ::REX_HOSTS_END_rex_n::
                """
            }
            if command.contains("capture") {
                try await Task.sleep(for: .milliseconds(50))
                throw DiscoveryOutputTooLarge()
            }
            XCTAssertGreaterThan(remaining, 0)
            XCTAssertLessThan(remaining, 0.96)
            return fast
        }
        XCTAssertEqual(rows.map(\.hostLabel), ["fast"])
    }

    @MainActor
    func testStalledDirectoryAndProbeCannotDelayCompletedHosts() async {
        let listing = """
        ::REX_HOSTS_rex_n::
        {"hosts":[{"label":"default","endpoints":["unix:///tmp/default"]},
                  {"label":"slow","endpoints":["unix:///tmp/slow"]},
                  {"label":"fast","endpoints":["unix:///srv/rex/server.sock"]}]}
        ::REX_HOSTS_END_rex_n::
        """
        let fast = section(.rex, instance: "fast")
        let start = ContinuousClock.now
        let rows = await RexSavedHostDiscovery.discover(
            output: "::REX_CLI_rex_n::::REX_CLI_rootplex_n::", nonce: "n",
            defaults: [RexSessionInfo(id: "one", label: "", isAttached: false, socketPath: "/tmp/default")],
            skipCaptures: false, limit: 256 * 1024, timeout: .milliseconds(150)
        ) { command, remaining in
            XCTAssertGreaterThan(remaining, 0)
            XCTAssertLessThanOrEqual(remaining, 0.15)
            if command.contains("hosts list") && !command.contains("-S rootplex") { return listing }
            XCTAssertFalse(command.contains("/tmp/default"))
            // Force both saved probes through their minimal retry. The slow
            // retry must share the original deadline with the stalled list.
            if command.contains("capture") { throw DiscoveryOutputTooLarge() }
            if command.contains("/srv/rex/server.sock") { return fast }
            // Model a channel read that doesn't observe cancellation.
            await Task.detached { try? await Task.sleep(for: .seconds(2)) }.value
            return ""
        }
        XCTAssertEqual(rows.map(\.hostLabel), ["fast"])
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    func testBrokenDirectoryDoesNotHideOtherCLIOrDefaultSessions() {
        let output = section(.rootplex, instance: "native") + """
        ::REX_HOSTS_rootplex_n::
        {"hosts":[
        ::REX_HOSTS_END_rootplex_n::
        ::REX_HOSTS_rex_n::
        {"hosts":[{"label":"bridge","endpoints":["unix:///tmp/test","ssh://localhost/tmp/test"]}]}
        ::REX_HOSTS_END_rex_n::
        """
        XCTAssertEqual(RexDiscoveryParser.hosts(output: output, nonce: "n"), [
            RexDiscoveryHost(kind: .rex, label: "bridge", paths: ["/tmp/test"])
        ])
        XCTAssertEqual(RexDiscoveryParser.parse(output: output, nonce: "n").map(\.instanceID), ["native"])
    }

    func testSavedProbeAddressesOnlyTheSocketAndDoesNotRecurse() {
        for kind in RexServerKind.allCases {
            let host = RexDiscoveryHost(kind: kind, label: "untrusted-label", paths: ["/tmp/a b%"])
            let command = RexDiscoveryCommand.savedHost(host, nonce: "n", skipCaptures: false)
            XCTAssertTrue(command.contains("[ -S "))
            XCTAssertTrue(command.contains("unix:///tmp/a%20b%25"))
            XCTAssertEqual(command.components(separatedBy: #"-S "$2" --autostart=false"#).count, 6)
            XCTAssertFalse(command.contains("-S rootplex"))
            XCTAssertFalse(command.contains("untrusted-label"))
            XCTAssertFalse(command.contains("hosts list"))
            XCTAssertFalse(RexDiscoveryCommand.savedHost(host, nonce: "n", skipCaptures: true).contains("capture"))
        }
    }

    func testHostAliasesAndRepeatedSessionIDs() {
        let host = RexDiscoveryHost(kind: .rex, label: "bridge", paths: ["/tmp/bridge"])
        func reply(_ instance: String) -> String {
            section(.rex, instance: instance).replacingOccurrences(of: "/srv/rex/server.sock", with: "/tmp/bridge")
        }
        let primary = section(.rex, instance: "default")
        let defaults = RexDiscoveryParser.parse(output: primary, nonce: "n")
        var saved = RexSavedSessions(defaults: defaults, limit: 256 * 1024)
        saved.insert(host, index: 0, reply: reply("other"), nonce: "n")
        saved.insert(host, index: 1, reply: reply("other"), nonce: "n")
        let sessions = defaults + saved.sessions
        XCTAssertEqual(sessions.map(\.hostLabel), [nil, "bridge"])
        XCTAssertEqual(sessions.map(\.socketPath), ["/srv/rex/server.sock", "/tmp/bridge"])
        var aliases = RexSavedSessions(defaults: defaults, limit: 256 * 1024)
        aliases.insert(host, index: 0, reply: reply("default"), nonce: "n")
        aliases.insert(host, index: 1, reply: section(.rex, instance: "wrong-path"), nonce: "n")
        XCTAssertTrue(aliases.sessions.isEmpty)
    }

    func testSessionsCarryTheirAttachedStateAndPreview() {
        let output = """
        {"sessions":[{"session_id":"session:a","label":"work"},{"session_id":"session:b","label":"logs"}]}

        ::REXD:CLIENTS::
        {"clients":[{"client_id":"c1","session_ids":["session:b"]},{"client_id":"c2","session_ids":[]}]}

        ::REXD:CAP:session:a::
        \u{1b}[1mprompt\u{1b}[0m $ ls
        file

        ::REXD:CAP:session:b::

        """
        let sessions = RexDiscoveryParser.parse(output: output)
        XCTAssertEqual(sessions.map(\.id), ["session:a", "session:b"])
        XCTAssertEqual(sessions.map(\.label), ["work", "logs"])
        XCTAssertEqual(sessions.map(\.isAttached), [false, true])
        XCTAssertEqual(sessions[0].capturedContent, "\u{1b}[1mprompt\u{1b}[0m $ ls\nfile")
        XCTAssertNil(sessions[1].capturedContent)
    }

    func testAHostWithNothingToReportHasNoSessions() {
        XCTAssertEqual(RexDiscoveryParser.parse(output: ""), [])
        XCTAssertEqual(RexDiscoveryParser.parse(output: "\n::REXD:CLIENTS::\n\n"), [])
        XCTAssertEqual(RexDiscoveryParser.parse(output: "rex: no server is running\n::REXD:CLIENTS::\n"), [])
        XCTAssertEqual(RexDiscoveryParser.parse(output: "{\"sessions\":[]}\n::REXD:CLIENTS::\n{\"clients\":[]}\n"), [])
        // Cut off mid-list.
        XCTAssertEqual(RexDiscoveryParser.parse(output: "{\"sessions\":[{\"session_id\":\"s"), [])
    }
}

@MainActor
final class RexInputQueueTests: XCTestCase {

    func testWheelDiscoveryIsScopedToEachConnection() async throws {
        let partial = #"""
        "payload":{"methods":[
          {"name":"other","input_schema":{"properties":{"key":{"properties":{"key":{"enum":[1]}}}}}},
          {"name":"client.key","input_schema":{"properties":{"key":{"properties":{"key":{"enum":["key_a","wheel_up","wheel_left","wheel_extra"]}}}}}}
        ]}
        """#
        // Identical revisions can have different support for wheel input.
        let cases: [(String, Set<String>)] = [
            (partial, ["wheel_up", "wheel_left"]),
            (#""payload":{"methods":[]}"#, []),
            (#""payload":{"methods":[{"name":"client.key","input_schema":{}}]}"#, []),
            (#""error":{"code":"unknown","message":"no help","status":404}"#, [])
        ]
        for (response, expected) in cases {
            let (pipe, channel, offset) = try await openControlChannel(revision: 57)
            defer { channel.close() }
            XCTAssertNil(channel.supportedWheelKeys)
            let discovery = Task { await channel.discoverWheelKeys() }
            try await pipe.waitForWritten(offset + 1)
            XCTAssertEqual(channel.supportedWheelKeys, [])
            await channel.discoverWheelKeys() // A refresh while the first request is pending.
            await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1",\#(response)}"#.utf8)))
            await discovery.value
            XCTAssertEqual(channel.supportedWheelKeys, expected, response)
            await channel.discoverWheelKeys()
            let requests = try await sentRequests(pipe, from: offset)
            XCTAssertEqual(requests.map { $0["method"] as? String }, ["help.all"])
        }
    }

    func testEachAnsweredKeyReportsWhenItWasTyped() async throws {
        let (pipe, channel, offset) = try await openControlChannel()
        defer { channel.close() }
        let queue = RexInputQueue()
        var received: [(block: String, sentAt: UInt64)] = []
        queue.onReceived = { block, sentAt, _ in received.append((block, sentAt)) }
        queue.attach(channel)
        queue.enqueue([.key(.text("a"))], sessionID: "s", blockID: "b1")
        let between = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        queue.enqueue([.key(.text("b"))], sessionID: "s", blockID: "b2")
        try await pipe.waitForWritten(offset + 1)
        XCTAssertTrue(received.isEmpty)

        // A refusal is an answer too: the server has had the key.
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","result":{}}"#.utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"2","error":{"code":"refused","message":"no","status":400}}"#.utf8)))
        for _ in 0..<100 where received.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(received.map(\.block), ["b1", "b2"])
        XCTAssertLessThanOrEqual(try XCTUnwrap(received.first).sentAt, between)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(received.last).sentAt, between)
    }

    func testTypedBytesReportOnceTheLastOfThemIsAnswered() async throws {
        // Each request carries about 170 bytes of text at this limit.
        let (pipe, channel, offset) = try await openControlChannel(maxMessageBytes: 2048)
        defer { channel.close() }
        let queue = RexInputQueue()
        var received = 0
        queue.onReceived = { _, _, _ in received += 1 }
        queue.attach(channel)
        queue.enqueue([.write(Data(repeating: UInt8(ascii: "a"), count: 300))], sessionID: "s", blockID: "b")
        try await pipe.waitForWritten(offset + 1)
        let cursor = await pipe.written.count
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","result":{}}"#.utf8)))
        try await pipe.waitForWritten(cursor + 1)
        XCTAssertEqual(received, 0)
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"2","result":{}}"#.utf8)))
        for _ in 0..<100 where received == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(received, 1)
    }

    func testInputTypedTogetherReportsOnceAllOfItIsAnswered() async throws {
        let (pipe, channel, offset) = try await openControlChannel()
        defer { channel.close() }
        let queue = RexInputQueue()
        var received: [UInt64] = []
        queue.onReceived = { _, sentAt, _ in received.append(sentAt) }
        queue.attach(channel)
        // Two keys, then bytes that wait for both to be answered.
        queue.enqueue(
            [.key(.text("ls")), .key(.named("enter")), .write(Data("\u{1b}x".utf8))], sessionID: "s", blockID: "b")
        try await pipe.waitForWritten(offset + 1)
        for _ in 0..<100 where try await sentRequests(pipe, from: offset).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let cursor = await pipe.written.count
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","result":{}}"#.utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"2","result":{}}"#.utf8)))
        try await pipe.waitForWritten(cursor + 1)
        XCTAssertEqual(received, [])
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"3","result":{}}"#.utf8)))
        for _ in 0..<100 where received.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(received.count, 1)
    }

    func testAPongInsideAMessageWaitsForAllOfIt() async throws {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(
            pipe: pipe, host: "rex", path: "/api/data", subprotocol: Rex.terminalSubprotocol)
        let offset = try await acceptUpgrade(on: pipe, subprotocol: Rex.terminalSubprotocol)
        let socket = try await opening
        let answered = OSAllocatedUnfairLock(initialState: false)
        socket.ping { answered.withLock { $0 = true } }
        try await pipe.waitForWritten(offset + 1)
        let written = await pipe.written(from: offset)
        let ping = try XCTUnwrap(clientFrames(written).first)

        await pipe.feed(serverFrame(2, Data("ec".utf8), fin: false))
        await pipe.feed(serverFrame(10, ping.payload))
        await pipe.feed(serverFrame(0, Data("ho".utf8)))
        await pipe.feed(serverFrame(2, Data("more".utf8)))
        let first = try await socket.receive()
        XCTAssertEqual(first, .binary(Data("echo".utf8)))
        XCTAssertFalse(answered.withLock { $0 })
        _ = try await socket.receive()
        XCTAssertTrue(answered.withLock { $0 })
        socket.abort()
    }

    func testAPingIsAnsweredBehindTheOutputSentBeforeIt() async throws {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(
            pipe: pipe, host: "rex", path: "/api/data", subprotocol: Rex.terminalSubprotocol)
        let offset = try await acceptUpgrade(on: pipe, subprotocol: Rex.terminalSubprotocol)
        let socket = try await opening
        let answered = OSAllocatedUnfairLock(initialState: [Int]())
        socket.ping { answered.withLock { $0.append(1) } }
        socket.ping { answered.withLock { $0.append(2) } }
        try await pipe.waitForWritten(offset + 1)
        for _ in 0..<100 where clientFrames(await pipe.written(from: offset)).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pings = clientFrames(await pipe.written(from: offset)).filter { $0.opcode == 9 }
        XCTAssertEqual(pings.count, 2)

        await pipe.feed(serverFrame(2, Data("echo".utf8)))
        await pipe.feed(serverFrame(10, try XCTUnwrap(pings.first).payload))
        await pipe.feed(serverFrame(10, Data()))
        await pipe.feed(serverFrame(2, Data("more".utf8)))
        let first = try await socket.receive()
        XCTAssertEqual(first, .binary(Data("echo".utf8)))
        XCTAssertEqual(answered.withLock { $0 }, [])
        let second = try await socket.receive()
        XCTAssertEqual(second, .binary(Data("more".utf8)))
        XCTAssertEqual(answered.withLock { $0 }, [1])
        socket.abort()
    }

    func testFailedAtomicPastePreservesNextWrite() async throws {
        let (pipe, channel, offset) = try await openControlChannel(revision: 57)
        defer { channel.close() }
        let queue = RexInputQueue()
        queue.attach(channel)
        XCTAssertTrue(queue.paste("paste", sessionID: "s", blockID: "b"))
        queue.enqueue([.write(Data("next".utf8)), .key(.named("enter"))], sessionID: "s", blockID: "b")
        try await pipe.waitForWritten(offset + 1)
        let cursor = await pipe.written.count
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","error":{"code":"refused","message":"failed","status":400}}"#.utf8)))
        try await pipe.waitForWritten(cursor + 1)
        let requests = try await sentRequests(pipe, from: cursor)
        let payload = try XCTUnwrap(requests.first?["payload"] as? [String: Any])
        XCTAssertEqual(payload["method"] as? String, "write")
        XCTAssertEqual(payload["args"] as? [String: String], ["data": "next"])
    }

    func testInputFollowsNegotiatedRevisionAfterReconnect() async throws {
        let queue = RexInputQueue()
        for revision in [34, 35, 57, 31] {
            let (pipe, channel, offset) = try await openControlChannel(revision: revision)
            queue.attach(channel)
            let accepted = queue.paste("bytes", sessionID: "s", blockID: "b")
            XCTAssertEqual(accepted, revision >= 35)
            if !accepted { queue.enqueue([.write(Data("bytes".utf8))], sessionID: "s", blockID: "b") }
            try await pipe.waitForWritten(offset + 1)
            let requests = try await sentRequests(pipe, from: offset)
            let message = try XCTUnwrap(requests.first)
            let direct = revision < 35 ? RexTerminalMethod.write : RexTerminalMethod.input
            XCTAssertEqual(message["method"] as? String, revision >= 47 ? "block.method" : direct)
            let payload = try XCTUnwrap(message["payload"] as? [String: Any])
            let args = try XCTUnwrap(payload["args"] as? [String: Any])
            XCTAssertEqual(payload["method"] as? String, revision >= 47 ? "input" : nil)
            if revision >= 35 {
                XCTAssertEqual(args["parts"] as? [[String: String]], [["paste": "bytes"]])
            } else {
                XCTAssertEqual(args["data"] as? String, "bytes")
            }
            queue.channelClosed()
            channel.close()
        }
    }

    func testInputTypedWithoutAConnectionGoesInOrderOnceOneIsThere() async throws {
        let queue = RexInputQueue()
        queue.enqueue([.key(.text("ls")), .key(.named("enter"))], sessionID: "session:s", blockID: "block:b")
        let (pipe, channel, offset) = try await openControlChannel()
        try await Task.sleep(for: .milliseconds(50))
        let writtenBefore = await pipe.written.count
        XCTAssertEqual(writtenBefore, offset)

        queue.attach(channel)
        queue.enqueue([.key(.text("x"))], sessionID: "session:s", blockID: "block:b")
        try await pipe.waitForWritten(offset + 1)
        try await Task.sleep(for: .milliseconds(50))
        let sent = try await sentRequests(pipe, from: offset)
        XCTAssertEqual(sent.map { $0["method"] as? String }, ["client.key", "client.key", "client.key"])
        let keys = sent.map { (($0["payload"] as? [String: Any])?["key"] as? [String: Any])?["key"] as? String }
        let texts = sent.map { (($0["payload"] as? [String: Any])?["key"] as? [String: Any])?["text"] as? String }
        XCTAssertEqual(keys, ["unidentified", "enter", "unidentified"])
        XCTAssertEqual(texts, ["ls", "", "x"])
        channel.close()
    }

    func testALostConnectionKeepsKeysNotSentAndDropsTheRest() async throws {
        let queue = RexInputQueue()
        let first = try await openControlChannel()
        queue.attach(first.channel)
        // The key goes out and is never answered. A wheel step and a
        // keyboard press both wait behind bytes that require its answer.
        queue.enqueue(
            [.key(.text("a")), .write(Data("paste".utf8)), .key(.named("wheel_up", mods: "ctrl")), .key(.text("c"))],
            sessionID: "session:s", blockID: "block:b")
        try await first.pipe.waitForWritten(first.offset + 1)
        try await Task.sleep(for: .milliseconds(50))
        let firstSent = try await sentRequests(first.pipe, from: first.offset)
        XCTAssertEqual(firstSent.count, 1)

        queue.channelClosed()
        first.channel.abort()
        queue.enqueue([.key(.text("b"))], sessionID: "session:s", blockID: "block:b")

        let second = try await openControlChannel()
        queue.attach(second.channel)
        try await second.pipe.waitForWritten(second.offset + 1)
        try await Task.sleep(for: .milliseconds(50))
        let sent = try await sentRequests(second.pipe, from: second.offset)
        // Pending wheel steps expire with the connection. The keyboard
        // presses that never went out follow in order.
        XCTAssertEqual(sent.map { $0["method"] as? String }, ["client.key", "client.key"])
        let texts = sent.map { (($0["payload"] as? [String: Any])?["key"] as? [String: Any])?["text"] as? String }
        XCTAssertEqual(texts, ["c", "b"])
        second.channel.close()
    }

    func testAPasteCaughtPartwayIsNotFinishedOnTheNextConnection() async throws {
        let queue = RexInputQueue()
        // Each request carries about 170 bytes of text at this limit.
        let first = try await openControlChannel(maxMessageBytes: 2048)
        queue.attach(first.channel)
        queue.enqueue([.write(Data(repeating: UInt8(ascii: "a"), count: 400))], sessionID: "session:s", blockID: "block:b")
        try await first.pipe.waitForWritten(first.offset + 1)
        try await Task.sleep(for: .milliseconds(50))
        let firstSent = try await sentRequests(first.pipe, from: first.offset)
        XCTAssertEqual(firstSent.count, 1)

        queue.channelClosed()
        first.channel.abort()
        queue.enqueue([.key(.text("b"))], sessionID: "session:s", blockID: "block:b")

        let second = try await openControlChannel()
        queue.attach(second.channel)
        try await second.pipe.waitForWritten(second.offset + 1)
        try await Task.sleep(for: .milliseconds(50))
        let sent = try await sentRequests(second.pipe, from: second.offset)
        XCTAssertEqual(sent.map { $0["method"] as? String }, ["client.key"])
        second.channel.close()
    }

    func testAFailedWriteEndsTheSocketsReads() async throws {
        let pipe = FakeRexPipe()
        async let opening = RexWebSocket.connect(pipe: pipe, host: "rex", path: "/api/control", subprotocol: Rex.controlSubprotocol)
        _ = try await acceptUpgrade(on: pipe, subprotocol: Rex.controlSubprotocol)
        let socket = try await opening
        await pipe.failWrites()
        socket.send(text: Data("{}".utf8))
        do {
            _ = try await socket.receive()
            XCTFail("expected the socket to end")
        } catch {}
    }
}

final class RexResizeQueueTests: XCTestCase {
    private let initial = RexTerminalMethod.Resize(columns: 80, rows: 24)
    private let finalSize = RexTerminalMethod.Resize(columns: 164, rows: 48, cellWidthPx: 16, cellHeightPx: 32)

    func testNewPaneWaitsForInitialResizeThenSendsOnlyLatestLayout() throws {
        var queue = RexResizeQueue()
        XCTAssertEqual(queue.enqueue(initial)?.columns, 80)
        XCTAssertNil(queue.enqueue(.init(columns: 120, rows: 40)))
        XCTAssertNil(queue.enqueue(finalSize))
        let next = try XCTUnwrap(queue.completed(success: true))
        XCTAssertEqual(next.columns, 164)
        XCTAssertEqual(next.rows, 48)
        XCTAssertEqual(next.cellWidthPx, 16)
        XCTAssertEqual(next.cellHeightPx, 32)
        XCTAssertNil(queue.completed(success: true))
        XCTAssertNil(queue.enqueue(finalSize))
    }

    func testReturningToInFlightGridCancelsIntermediateResize() {
        var queue = RexResizeQueue()
        XCTAssertNotNil(queue.enqueue(initial))
        XCTAssertNil(queue.enqueue(finalSize))
        XCTAssertNil(queue.enqueue(initial))
        XCTAssertNil(queue.completed(success: true))
    }

    func testDisplayScaleChangeWithSameGridUpdatesCellPixels() {
        var queue = RexResizeQueue()
        let smallerCells = RexTerminalMethod.Resize(columns: 164, rows: 48, cellWidthPx: 8, cellHeightPx: 16)
        XCTAssertEqual(queue.enqueue(smallerCells), smallerCells)
        XCTAssertNil(queue.enqueue(finalSize))
        XCTAssertEqual(queue.completed(success: true), finalSize)
        XCTAssertNil(queue.completed(success: true))
        XCTAssertNil(queue.enqueue(finalSize))
        XCTAssertEqual(queue.enqueue(smallerCells), smallerCells)
    }

    func testLostResizeReplyReleasesLatestLayoutAndLateReplyIsIgnored() async throws {
        let (pipe, channel, _) = try await openControlChannel()
        defer { channel.close() }
        func send(_ size: RexTerminalMethod.Resize) -> RexPendingResponse {
            channel.send(RexTerminalMethod.resize, RexBlockCall(sessionId: "s", blockId: "b", args: size))
        }
        var queue = RexResizeQueue()
        let first = send(try XCTUnwrap(queue.enqueue(initial)))
        XCTAssertNil(queue.enqueue(finalSize))
        do {
            _ = try await channel.reply(to: first, as: RexEmptyPayload.self, timeout: .milliseconds(10))
            XCTFail("Expected a timeout")
        } catch RexError.timedOut(let method) {
            XCTAssertEqual(method, RexTerminalMethod.resize)
        }
        let next = try XCTUnwrap(queue.completed(success: false))
        XCTAssertEqual(next, finalSize)
        let second = send(next)
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"1","seq":1}"#.utf8)))
        await pipe.feed(serverFrame(1, Data(#"{"type":"response","id":"2","seq":2}"#.utf8)))
        let reply = try await channel.reply(to: second, as: RexEmptyPayload.self, timeout: .seconds(2))
        XCTAssertEqual(reply.seq, 2)
        XCTAssertNil(queue.completed(success: true))
    }

    func testFailureDoesNotDropNewLayoutOrCacheFailedSize() {
        var queue = RexResizeQueue()
        XCTAssertNotNil(queue.enqueue(initial))
        XCTAssertNil(queue.enqueue(finalSize))
        XCTAssertEqual(queue.completed(success: false)?.columns, 164)
        XCTAssertNil(queue.completed(success: false))
        XCTAssertNotNil(queue.enqueue(finalSize))
    }
}

final class RexStreamRecoveryTests: XCTestCase {

    /// Output around one of the server's messages, as it follows a snapshot.
    private func stream(nonce: UInt64) -> Data {
        Data("hello \u{1B}_rex1;\(nonce);{\"type\":\"resize\",\"cols\":80,\"rows\":24} \u{1B}\\ world".utf8)
    }

    func testAParserCarriedAcrossACutReadsTheStreamAsIfUncut() throws {
        let bytes = stream(nonce: 7)
        var whole = RexTerminalStreamParser(nonce: 7)
        let expected = whole.feed(bytes)
        XCTAssertEqual(expected.count, 3)

        // Cut right after a lone ESC, and inside the message.
        let escape = bytes.firstIndex(of: 0x1B)!
        for cut in [escape + 1, escape + 9] {
            var parser = RexTerminalStreamParser(nonce: 7)
            var parts = parser.feed(Data(bytes.prefix(cut)))
            XCTAssertEqual(parser.isBetweenMessages, false, "cut at \(cut)")
            // What a resume does: the same parser takes the bytes after the count.
            var carried = parser
            parts += carried.feed(Data(bytes.dropFirst(cut)))
            XCTAssertEqual(Self.joined(parts), Self.joined(expected), "cut at \(cut)")
        }
    }

    func testAParserBetweenMessagesHoldsNothing() throws {
        let bytes = stream(nonce: 7)
        var parser = RexTerminalStreamParser(nonce: 7)
        _ = parser.feed(bytes)
        XCTAssertTrue(parser.isBetweenMessages)
        XCTAssertTrue(RexTerminalStreamParser(nonce: 7).isBetweenMessages)
        _ = parser.feed(Data([0x1B]))
        XCTAssertFalse(parser.isBetweenMessages)
    }

    /// Adjacent output joined, so chunking does not matter to the comparison.
    private static func joined(_ parts: [RexStreamPart]) -> [RexStreamPart] {
        var result: [RexStreamPart] = []
        for part in parts {
            if case .output(let data) = part, case .output(let last)? = result.last {
                result[result.count - 1] = .output(last + data)
            } else {
                result.append(part)
            }
        }
        return result
    }

    func testWritesAreCutToTheMessageLimitOnCharacterBoundaries() {
        let text = String(repeating: "é", count: 4000)
        let data = Data(text.utf8)
        let chunk = RexInputQueue.chunk(of: data, messageLimit: 4096)
        XCTAssertLessThanOrEqual(chunk.count, (4096 - 1024) / 6)
        XCTAssertEqual(chunk.count % 2, 0)
        XCTAssertNotNil(String(data: chunk, encoding: .utf8))
        XCTAssertEqual(RexInputQueue.chunk(of: Data("short".utf8), messageLimit: 4096), Data("short".utf8))
        // The worst case still fits: every byte escaped to six characters.
        let controls = Data(repeating: 0x01, count: 10_000)
        let worst = RexInputQueue.chunk(of: controls, messageLimit: 4096)
        let encoded = try? Rex.encoder.encode(RexBlockCall(
            sessionId: String(repeating: "s", count: 64), blockId: String(repeating: "b", count: 64),
            args: RexTerminalMethod.Write(data: String(decoding: worst, as: UTF8.self))))
        XCTAssertLessThan((encoded?.count ?? .max) + 200, 4096)
    }

    func testACharacterCutByAReadWaitsForItsRest() {
        let euro = Data("€".utf8)
        // A read that ends inside a character leaves its start out.
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data("ab".utf8) + euro.prefix(1)), 2)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data("ab".utf8) + euro.prefix(2)), 2)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: euro.prefix(1)), 0)
        // Whole characters, plain bytes and a slice all count in full.
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data("ab".utf8) + euro), 5)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data("abc".utf8)), 3)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data()), 0)
        let slice = (Data("xx".utf8) + euro + Data("é".utf8).prefix(1)).dropFirst(2)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: slice), 3)
        // Bytes that are not the start of a character are not held back.
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data([0x41, 0xFF])), 2)
        XCTAssertEqual(RexInputQueue.wholeCharacterCount(of: Data([0x80, 0x80])), 2)
    }

    // MARK: - Pane grid

    private func decide(_ stream: (Int, Int), own: (Int, Int)?, surface: (Int, Int)?, ownedHere: Bool) -> RexGridPolicy.Decision {
        RexGridPolicy.decide(
            stream: (stream.0, stream.1),
            own: own.map { (cols: $0.0, rows: $0.1) },
            surface: surface.map { (cols: $0.0, rows: $0.1) },
            ownedHere: ownedHere)
    }

    func testGridSnapshotAtAnotherGridPinsAndWaits() {
        // A replay after a reconnect, taken while another client sized the block.
        XCTAssertEqual(decide((120, 40), own: (80, 24), surface: (80, 24), ownedHere: false),
                       .init(pinned: (120, 40), releaseNow: false))
    }

    func testGridSnapshotAtOwnGridReleases() {
        XCTAssertEqual(decide((80, 24), own: (80, 24), surface: (80, 24), ownedHere: false),
                       .init(pinned: nil, releaseNow: true))
    }

    func testInitialSnapshotDoesNotLimitTheNewPanesOwnGrid() throws {
        let slot = CGSize(width: 1330, height: 790)
        let chrome = CGSize(width: 16, height: 16)
        var metrics = RexGridPolicy.PinnedMetrics()
        let own = try XCTUnwrap(metrics.resize(
            slot: slot, chrome: chrome, cellPixels: CGSize(width: 16, height: 32),
            scale: 2, fittingFont: false))
        XCTAssertEqual(own.columns, 164)
        XCTAssertEqual(own.rows, 48)
        XCTAssertEqual(decide((164, 48), own: (own.columns, own.rows), surface: (80, 24), ownedHere: true),
                       .init(pinned: nil, releaseNow: false))
        var unmeasured = RexGridPolicy.PinnedMetrics()
        XCTAssertNil(unmeasured.resize(
            slot: slot, chrome: chrome, cellPixels: CGSize(width: 8, height: 16),
            scale: 2, fittingFont: true))
    }

    func testResizingWhileFittedUsesNormalCellsForTheNewSlot() throws {
        var metrics = RexGridPolicy.PinnedMetrics()
        let chrome = CGSize(width: 16, height: 16)
        let slot = CGSize(width: 496, height: 656)
        _ = metrics.resize(slot: CGSize(width: 816, height: 816), chrome: chrome,
                           cellPixels: CGSize(width: 16, height: 32), scale: 2, fittingFont: false)
        for scale: CGFloat in [2, 1, 3, 2] {
            let resized = try XCTUnwrap(metrics.resize(
                slot: slot, chrome: chrome, cellPixels: CGSize(width: 4 * scale, height: 8 * scale),
                scale: scale, fittingFont: true))
            XCTAssertEqual(resized, .init(columns: 60, rows: 40, cellWidthPx: Int(8 * scale), cellHeightPx: Int(16 * scale)))
        }
    }

    func testFittedGridUsesRoundedCellPixelsAcrossDisplayScales() {
        var metrics = RexGridPolicy.PinnedMetrics()
        let slot = CGSize(width: 850, height: 825)
        let original = metrics.resize(slot: slot, chrome: .zero, cellPixels: CGSize(width: 17, height: 33),
                                      scale: 2, fittingFont: false)
        XCTAssertEqual(original, .init(columns: 100, rows: 50, cellWidthPx: 17, cellHeightPx: 33))
        let fitted = CGSize(width: 4, height: 8)
        XCTAssertEqual(metrics.resize(slot: slot, chrome: .zero, cellPixels: fitted, scale: 1, fittingFont: true),
                       .init(columns: 94, rows: 48, cellWidthPx: 9, cellHeightPx: 17))
        XCTAssertEqual(metrics.resize(slot: slot, chrome: .zero, cellPixels: fitted, scale: 3, fittingFont: true),
                       .init(columns: 98, rows: 49, cellWidthPx: 26, cellHeightPx: 50))
        XCTAssertEqual(metrics.resize(slot: slot, chrome: .zero, cellPixels: fitted, scale: 2, fittingFont: true),
                       original)
    }

    func testGridReturnToOwnWhilePinnedWaitsForParser() {
        // The block comes back to this client: output for it waits until the
        // surface has left the other client's grid.
        XCTAssertEqual(decide((80, 24), own: (80, 24), surface: (120, 40), ownedHere: true),
                       .init(pinned: nil, releaseNow: false))
    }

    func testGridAnotherClientsSizeAtSurfaceGridReleases() {
        XCTAssertEqual(decide((120, 40), own: (80, 24), surface: (120, 40), ownedHere: false),
                       .init(pinned: (120, 40), releaseNow: true))
    }

    func testGridStaleOwnSizeNeitherPinsNorStalls() {
        // A resize for a size this client has since left, mid-drag.
        XCTAssertEqual(decide((90, 24), own: (100, 24), surface: (100, 24), ownedHere: true),
                       .init(pinned: nil, releaseNow: true))
    }
}

// MARK: - File transfer

final class RexTransferTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("RexTransferTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func tar(_ plan: RexTarPlan) async throws -> Data {
        let collected = OSAllocatedUnfairLock(initialState: Data())
        try await RexTarWriter.write(plan, to: { chunk in
            XCTAssertLessThanOrEqual(chunk.count, RexTarWriter.messageSize)
            collected.withLock { $0.append(chunk) }
        })
        return collected.withLock { $0 }
    }

    func testDropRootsAndChangingFileSize() async throws {
        let folder = scratch.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("content")
        let bytes = Data(repeating: 65, count: 4096)
        try bytes.write(to: target)
        let link = scratch.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let plan = try RexTarPlan.make(sources: [link], recursive: false, rootName: "alias")
        XCTAssertEqual(plan.size, 4096)
        XCTAssertEqual(plan.entries.first?.name, "alias")
        let archive = try await tar(plan)
        XCTAssertEqual(archive[512..<(512 + bytes.count)], bytes)
        let directoryLink = scratch.appendingPathComponent("folder:link")
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: folder)
        let tree = try RexTarPlan.make(sources: [directoryLink], recursive: true, rootName: "folder_link")
        XCTAssertEqual(tree.entries.map(\.name), ["folder_link", "folder_link/content"])
        for length in [1, 8192] {
            try Data(count: length).write(to: target)
            do {
                _ = try await tar(plan)
                XCTFail("sent a file with a different size")
            } catch RexTarError.changed {}
        }
    }

    func testDropTarOfInMemoryAttachment() async throws {
        let bytes = Data(repeating: 65, count: 65537)
        let entry = RexTarEntry(name: "a.txt", kind: .data(bytes), mode: 0o600, modified: Date(), size: Int64(bytes.count))
        let archive = try await tar(RexTarPlan(entries: [entry], roots: 1))
        XCTAssertEqual(archive[512..<(512 + bytes.count)], bytes)
        XCTAssertEqual(archive.suffix(1024), Data(count: 1024))
        XCTAssertEqual(archive.count % 512, 0)
    }

    func testFileActionCapabilitiesAndDropLimit() throws {
        let terminal = try Rex.decoder.decode(RexBlock.self, from: Data(#"{"block_id":"b","creator_name":"com.superlogical.terminal"}"#.utf8))
        let browser = try Rex.decoder.decode(RexBlock.self, from: Data(#"{"block_id":"b","creator_name":"com.superlogical.fs","ui":["terminal"],"drop":["file"]}"#.utf8))
        XCTAssertTrue(terminal.supportsTerminalFiles)
        XCTAssertTrue(browser.isTerminal)
        XCTAssertFalse(browser.supportsTerminalFiles)
        XCTAssertTrue(try RexDrop.useDrop(count: 256, includesDirectory: true, supportsTerminalFiles: false))
        XCTAssertFalse(try RexDrop.useDrop(count: 257, includesDirectory: false, supportsTerminalFiles: true))
        XCTAssertThrowsError(try RexDrop.useDrop(count: 257, includesDirectory: false, supportsTerminalFiles: false))
        XCTAssertThrowsError(try RexDrop.useDrop(count: 257, includesDirectory: true, supportsTerminalFiles: true))
    }

    func testDropRequestsOnlyAdvertisedFiles() throws {
        let drop = RexDrop(items: [.init(name: "note.txt", size: 4)])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Rex.encoder.encode(drop)) as? [String: Any])
        let item = try XCTUnwrap((body["items"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(item.keys), ["kind", "name", "size"])
        XCTAssertEqual(item["kind"] as? String, "file")
        let ref = RexDropResult.Send(item: 0, ref: "drop:x")
        XCTAssertEqual(try RexDropResult(send: [ref]).references(count: 1), [0: "drop:x"])
        XCTAssertThrowsError(try RexDropResult(send: [ref, ref]).references(count: 1))
        XCTAssertThrowsError(try RexDropResult(send: [ref]).references(count: 0))
    }

    func testTarRoundTripKeepsLongNamesLinksAndModes() async throws {
        let tree = scratch.appendingPathComponent("tree")
        let deep = String(repeating: "d", count: 70) + "/" + String(repeating: "e", count: 70)
        try FileManager.default.createDirectory(at: tree.appendingPathComponent(deep), withIntermediateDirectories: true)
        let content = Data((0..<200_000).map { UInt8($0 % 251) })
        try content.write(to: tree.appendingPathComponent(deep + "/big.bin"))
        try Data("café".utf8).write(to: tree.appendingPathComponent("café.txt"))
        try Data().write(to: tree.appendingPathComponent("empty"))
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: tree.appendingPathComponent("empty").path)
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("link").path, withDestinationPath: "café.txt")

        let plan = try RexTarPlan.make(sources: [tree], recursive: true)
        XCTAssertEqual(plan.roots, 1)
        XCTAssertEqual(plan.size, Int64(content.count + 5))
        let data = try await tar(plan)

        let out = scratch.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let reader = RexTarReader(root: out, maxEntries: plan.entries.count, maxSize: plan.size)
        // Odd chunk sizes cross every header and padding boundary.
        var offset = 0
        while offset < data.count {
            let end = min(offset + 777, data.count)
            try reader.consume(data.subdata(in: offset..<end))
            offset = end
        }
        try reader.finish()
        XCTAssertEqual(reader.topLevel, ["tree"])
        let back = out.appendingPathComponent("tree")
        XCTAssertEqual(try Data(contentsOf: back.appendingPathComponent(deep + "/big.bin")), content)
        XCTAssertEqual(try String(contentsOf: back.appendingPathComponent("café.txt"), encoding: .utf8), "café")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: back.appendingPathComponent("link").path), "café.txt")
        let mode = try FileManager.default.attributesOfItem(atPath: back.appendingPathComponent("empty").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o750)
    }

    func testTarDirectoryNeedsRecursive() throws {
        XCTAssertThrowsError(try RexTarPlan.make(sources: [scratch], recursive: false)) { error in
            XCTAssertEqual(error as? RexTarError, .directoryNeedsRecursive(scratch.path))
        }
    }

    func testTarReaderNeedsEndMarker() async throws {
        let file = scratch.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)
        let data = try await tar(RexTarPlan.make(sources: [file], recursive: false))
        let out = scratch.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let reader = RexTarReader(root: out)
        // Cut exactly between the entry and the end marker.
        try reader.consume(data.prefix(1024))
        XCTAssertThrowsError(try reader.finish()) { XCTAssertEqual($0 as? RexTarError, .incomplete) }
    }

    func testTarReaderRefusesUnsafeNames() throws {
        // U+0301 and U+0D4E join a slash into one Character.
        for name in ["../escape", "/etc/passwd", "a/../../b", "../\u{301}escape", "/\u{301}etc", "a\u{D4E}/../../b"] {
            let entry = RexTarEntry(name: name, kind: .directory, mode: 0o755, modified: Date(), size: 0)
            let out = scratch.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let reader = RexTarReader(root: out)
            XCTAssertThrowsError(try reader.consume(RexTarWriter.headers(for: entry)), name) { error in
                guard case .unsafeName = error as? RexTarError else { return XCTFail("\(name): \(error)") }
            }
        }
    }

    func testTarReaderRefusesWritingThroughALinkFromTheSameTar() throws {
        let outside = scratch.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // U+0D4E and U+0301 join the slash into one Character.
        for (name, child) in [("link", "owned"), ("link\u{D4E}", "owned"), ("link", "\u{301}owned")] {
            let root = scratch.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let link = RexTarEntry(name: name, kind: .symlink(target: outside.path), mode: 0o755, modified: Date(), size: 0)
            let through = RexTarEntry(name: name + "/" + child, kind: .directory, mode: 0o755, modified: Date(), size: 0)
            let reader = RexTarReader(root: root)
            try reader.consume(RexTarWriter.headers(for: link))
            XCTAssertThrowsError(try reader.consume(RexTarWriter.headers(for: through)), through.name)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    func testTarReaderKeepsFoldersWhoseNameJoinsTheSlash() throws {
        let name = "a\u{D4E}/\u{301}b"
        let reader = RexTarReader(root: scratch)
        for entry in ["a\u{D4E}", name] {
            try reader.consume(RexTarWriter.headers(for: RexTarEntry(name: entry, kind: .directory, mode: 0o755, modified: Date(), size: 0)))
        }
        XCTAssertEqual(reader.topLevel, ["a\u{D4E}"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.path + "/" + name))
    }


    func testCopyExpandsOnlyUnquotedLocalWildcards() {
        XCTAssertEqual(RexCopyCommand.parse("rex cp *.log 'a*b.txt' c\\?d :"),
                       .copy(RexCopyCommand(direction: .upload(sources: [
                           .init(path: "*.log", pattern: "*.log"), .init(path: "a*b.txt"), .init(path: "c?d")
                       ], remote: ""))))
    }


    func testCopyEscapesQuotedPartsOfAPattern() {
        XCTAssertEqual(RexCopyCommand.parse("rex cp 'report[1]'*.txt :"),
                       .copy(RexCopyCommand(direction: .upload(sources: [
                           .init(path: "report[1]*.txt", pattern: "report\\[1\\]*.txt")
                       ], remote: ""))))
    }

    func testTarReaderRefusesAnAbsurdSize() {
        var header = [UInt8](repeating: 0, count: 512)
        header[0] = UInt8(ascii: "a")
        for index in 124..<136 { header[index] = 0xFF }
        header[156] = UInt8(ascii: "0")
        for index in 148..<156 { header[index] = 0x20 }
        let sum = String(header.reduce(0) { $0 + Int($1) }, radix: 8)
        for (offset, byte) in (String(repeating: "0", count: 6 - sum.count) + sum).utf8.enumerated() { header[148 + offset] = byte }
        header[154] = 0
        let reader = RexTarReader(root: scratch)
        XCTAssertThrowsError(try reader.consume(Data(header))) { error in
            XCTAssertEqual(error as? RexTarError, .malformed("an entry size"))
        }
    }

    func testTarReaderNeverWritesThroughALinkUnderAnotherCase() throws {
        // On a volume that ignores case, LINK/owned would go through link;
        // where case matters, LINK is a folder of its own.
        let outside = scratch.appendingPathComponent("outside")
        let root = scratch.appendingPathComponent("root")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let link = RexTarEntry(name: "link", kind: .symlink(target: outside.path), mode: 0o755, modified: Date(), size: 0)
        let through = RexTarEntry(name: "LINK/owned", kind: .directory, mode: 0o755, modified: Date(), size: 0)
        let reader = RexTarReader(root: root)
        try reader.consume(RexTarWriter.headers(for: link))
        let ignoresCase = (try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))
            .volumeSupportsCaseSensitiveNames != true
        if ignoresCase {
            XCTAssertThrowsError(try reader.consume(RexTarWriter.headers(for: through)))
        } else {
            XCTAssertNoThrow(try reader.consume(RexTarWriter.headers(for: through)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("owned").path))
    }

    func testCopyKeepsQuotedTildesAndBackslashes() {
        guard case .copy(let quoted) = RexCopyCommand.parse("rex cp '~/report' \"a\\b\" ~/notes :") else {
            return XCTFail("did not parse")
        }
        XCTAssertEqual(quoted.direction, .upload(sources: [
            .init(path: "~/report"), .init(path: "a\\b"), .init(path: "~/notes", expandsTilde: true)
        ], remote: ""))
    }

    func testMalformedPAXRecordsThrow() {
        for body in ["1 ", "3 a=b\n", "5 a=b\n", "99 a=b\n", "x a=b\n"] {
            XCTAssertThrowsError(try RexTarReader.parsePAX(Data(body.utf8)), body)
        }
    }

    func testPAXRecordLengthCountsItself() {
        // The length counts its own digits, also where they tip over to one more.
        XCTAssertEqual(String(decoding: RexTarWriter.paxBody([("a", "b")]), as: UTF8.self), "6 a=b\n")
        let long = String(repeating: "x", count: 93)
        let body = String(decoding: RexTarWriter.paxBody([("path", long)]), as: UTF8.self)
        XCTAssertEqual(body.utf8.count, Int(body.prefix { $0 != " " }))
    }

    // MARK: rex cp

    func testCopyParsesUploadAndDownload() {
        XCTAssertEqual(RexCopyCommand.parse("rex cp report.pdf :docs/"),
                       .copy(RexCopyCommand(direction: .upload(sources: [.init(path: "report.pdf")], remote: "docs/"))))
        XCTAssertEqual(RexCopyCommand.parse("rex -S build cp ':out/*.tar.gz' ."),
                       .copy(RexCopyCommand(server: "build", direction: .download(sources: ["out/*.tar.gz"], local: .init(path: ".")))))
        XCTAssertEqual(RexCopyCommand.parse("rex cp -r ./site web:/var/www/"),
                       .copy(RexCopyCommand(server: "web", recursive: true, direction: .upload(sources: [.init(path: "./site")], remote: "/var/www/"))))
        XCTAssertEqual(RexCopyCommand.parse("rex cp --progress -s work 'my file' :"),
                       .copy(RexCopyCommand(progress: true, session: "work", direction: .upload(sources: [.init(path: "my file")], remote: ""))))
    }

    func testCopyRefusesMixedSidesAndOtherCommands() {
        guard case .error = RexCopyCommand.parse("rex cp :a b :c") else { return XCTFail("both sides remote") }
        guard case .error = RexCopyCommand.parse("rex cp a b") else { return XCTFail("no remote side") }
        guard case .error = RexCopyCommand.parse("rex cp a:x b:y") else { return XCTFail("two servers") }
        guard case .error = RexCopyCommand.parse("rex ls") else { return XCTFail("only cp runs") }
        XCTAssertEqual(RexCopyCommand.parse("rex cp --help"), .help)
        // A path with a slash before its colon is local.
        XCTAssertNil(RexCopyCommand.remotePart("./a:b"))
    }

    // MARK: Paths on screen

    func testScreenPathCandidates() {
        let screen = """
        $ ls
        report.pdf  notes  build.log
        error: src/main.swift:42:7: missing return
        see file:///tmp/a%20b.png and https://example.com/x.png
        open ~/Downloads/photo.jpg, then (./run.sh)
        """
        XCTAssertEqual(RexScreenPaths.candidates(in: screen), [
            "report.pdf", "build.log", "src/main.swift", "/tmp/a b.png", "~/Downloads/photo.jpg", "./run.sh"
        ])
    }
}
