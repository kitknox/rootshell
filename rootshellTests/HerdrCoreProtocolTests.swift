import Foundation
import XCTest

/// In-memory `hc connect` peer: the test feeds bytes the core would send and
/// reads back everything the client wrote.
private actor FakeCorePipe: AsyncBytePipe {
    private var inbound: [Data] = []
    private var readers: [CheckedContinuation<Data?, Error>] = []
    private var closed = false
    private(set) var written = Data()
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
        // Nothing more can be written: a test waiting for a write fails instead of hanging.
        for (_, waiter) in writeWaiters { waiter.resume(throwing: HerdrCoreError.closed) }
        writeWaiters.removeAll()
    }

    func read(maxBytes: Int) async throws -> Data? {
        if !inbound.isEmpty { return inbound.removeFirst() }
        if closed { return nil }
        return try await withCheckedThrowingContinuation { readers.append($0) }
    }

    func write(_ data: Data) async throws {
        guard !closed else { throw HerdrCoreError.closed }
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
        guard !closed else { throw HerdrCoreError.closed }
        try await withCheckedThrowingContinuation { writeWaiters.append((count, $0)) }
    }
}

private let helloReply = #"{"jsonrpc":"2.0","id":1,"result":{"generation":1,"version":"0.1.23","core":{"id":"c1","name":"box"},"framed":true,"methods":["terminal.attach","terminal.put"],"features":["framed","attach","events","automatic_input"]}}"#

private func terminalJSON(_ address: String, parent: String? = nil, created: Int = 1, state: String = "live") -> String {
    let parentField = parent.map { #","parent":"\#($0)""# } ?? ""
    return #"{"address":"\#(address)","labels":{"team":"a=b"},"argv":["claude"],"cwd":"/srv/app","state":"\#(state)","created_ms":\#(created),"screen":"exact","cols":80,"rows":24,"pid":42\#(parentField)}"#
}

private func event(_ seq: Int, _ type: String, terminal: String?, data: String) throws -> HerdrCore.Notification {
    let terminalField = terminal.map { #","terminal":"\#($0)""# } ?? ""
    let json = #"{"jsonrpc":"2.0","method":"event","params":{"seq":\#(seq),"type":"\#(type)"\#(terminalField),"data":\#(data)}}"#
    return try XCTUnwrap(HerdrCore.decodeNotification(Data(json.utf8)))
}

final class HerdrCoreWireTests: XCTestCase {

    func testFrameRoundTripsAcrossEverySplit() throws {
        let frames = [
            HerdrCoreWire.encode(channel: 0, kind: .data, payload: Data(#"{"id":2}"#.utf8)),
            HerdrCoreWire.resize(channel: 7, cols: 132, rows: 43),
            HerdrCoreWire.credit(channel: 7, bytes: 65536),
            HerdrCoreWire.close(channel: 7),
        ]
        let wire = frames.reduce(Data(), +)
        for split in 0...wire.count {
            var decoder = HerdrCoreWire.FrameDecoder()
            var decoded: [HerdrCoreWire.Frame] = []
            decoder.append(wire.prefix(split))
            while let frame = try decoder.next() { decoded.append(frame) }
            decoder.append(wire.dropFirst(split))
            while let frame = try decoder.next() { decoded.append(frame) }
            XCTAssertEqual(decoded.count, 4, "split at \(split)")
            XCTAssertEqual(decoded[1].knownKind, .resize)
            XCTAssertEqual(HerdrCoreWire.resizeGrid(decoded[1].payload)?.cols, 132)
            XCTAssertEqual(HerdrCoreWire.resizeGrid(decoded[1].payload)?.rows, 43)
            XCTAssertEqual(HerdrCoreWire.creditBytes(decoded[2].payload), 65536)
            XCTAssertEqual(decoded[3].channel, 7)
            XCTAssertEqual(decoded[3].knownKind, .close)
            XCTAssertEqual(decoder.bufferedCount, 0)
        }
    }

    func testHeaderIsLittleEndian() {
        let frame = HerdrCoreWire.encode(channel: 0x01020304, kind: .focus, payload: Data([1]))
        XCTAssertEqual([UInt8](frame), [4, 3, 2, 1, 4, 1, 0, 0, 0, 1])
    }

    func testOversizedFrameIsRejected() {
        var decoder = HerdrCoreWire.FrameDecoder()
        decoder.append(Data([0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0x7F]))
        XCTAssertThrowsError(try decoder.next())
    }

    func testUnknownKindDecodesWithoutFailing() throws {
        var decoder = HerdrCoreWire.FrameDecoder()
        decoder.append(Data([1, 0, 0, 0, 9, 1, 0, 0, 0, 0x41]))
        let frame = try XCTUnwrap(decoder.next())
        XCTAssertNil(frame.knownKind)
        XCTAssertEqual(frame.kind, 9)
    }

    func testHandshakeSkipsBannersAndRecognizesMissingBinary() {
        XCTAssertEqual(HerdrCoreWire.classifyHandshakeLine(Data("Welcome to Ubuntu".utf8), helloID: 1),
                       .banner("Welcome to Ubuntu"))
        XCTAssertEqual(HerdrCoreWire.classifyHandshakeLine(Data(#"{"jsonrpc":"2.0","id":7,"result":{}}"#.utf8), helloID: 1),
                       .banner(#"{"jsonrpc":"2.0","id":7,"result":{}}"#))
        XCTAssertEqual(HerdrCoreWire.classifyHandshakeLine(Data(helloReply.utf8), helloID: 1), .reply)
        XCTAssertEqual(HerdrCoreWire.classifyHandshakeLine(Data(HerdrCoreWire.missingMarker.utf8), helloID: 1), .missing)
    }

    func testLineReaderKeepsFramedRemainder() throws {
        var reader = HerdrCoreWire.LineReader()
        let frame = HerdrCoreWire.encode(channel: 3, kind: .data, payload: Data("\n\n".utf8))
        reader.append(Data("banner\r\n".utf8) + Data((helloReply + "\n").utf8) + frame)
        XCTAssertEqual(try reader.nextLine(), Data("banner".utf8))
        XCTAssertEqual(try reader.nextLine(), Data(helloReply.utf8))
        // Binary after the reply must not be read as lines.
        XCTAssertEqual(reader.remainder(), frame)
    }

    func testLaunchLineFindsBinaryAndQuotesSession() {
        let line = HerdrCoreLaunchCommand.connectLine(session: "agents")
        XCTAssertTrue(line.hasPrefix("sh -c '"))
        XCTAssertTrue(line.contains("command -v herdr-core"))
        XCTAssertTrue(line.contains(".local/bin/herdr-core"))
        XCTAssertTrue(line.contains("connect --session agents"))
        XCTAssertTrue(line.contains(HerdrCoreWire.missingMarker))
        XCTAssertFalse(HerdrCoreLaunchCommand.connectLine(session: "x; rm -rf /").contains("rm"))
        XCTAssertFalse(HerdrCoreLaunchCommand.connectLine(session: nil).contains("--session"))
    }
}

final class HerdrCoreStoreTests: XCTestCase {

    private func snapshot(_ terminals: [String]) throws -> [HerdrCore.Terminal] {
        try terminals.map { try HerdrCore.decoder.decode(HerdrCore.Terminal.self, from: Data($0.utf8)) }
    }

    func testOnlyTitlesThatArePathsAreShortened() throws {
        let titles = [
            "~/w/d/d/.w/telemetry": "telemetry",
            "/srv/app/": "app",
            "nvim ~/w/d/eval": "nvim ~/w/d/eval",
            "π - auth": "π - auth",
            "feature/login": "feature/login",
            "~": "~",
            "~/": "~/",
            "/": "/",
            "/clear": "/clear",
        ]
        for (title, shown) in titles { XCTAssertEqual(HerdrCore.shortTitle(title), shown) }

        var terminal = try HerdrCore.decoder.decode(HerdrCore.Terminal.self, from: Data(terminalJSON("t1").utf8))
        terminal.title = "~/w/d/d/.w/telemetry"
        XCTAssertEqual(terminal.displayName, "telemetry")
        terminal.name = "~/w/given"
        XCTAssertEqual(terminal.displayName, "~/w/given")
    }

    func testRestoreOnlyReopensTheSameLiveTerminal() throws {
        let saved = SerializableHerdrCoreSelection(gatewayTerminalUUID: UUID(), coreID: "A",
                                                   address: "box/t7", createdMilliseconds: 1)
        let data = try JSONEncoder().encode(saved)
        let target = try JSONDecoder().decode(SerializableHerdrCoreSelection.self, from: data)
        XCTAssertEqual(target, saved)
        let candidates = try snapshot([terminalJSON("box/t7"), terminalJSON("box/t7", created: 2),
                                       terminalJSON("box/t7", state: "exited"), terminalJSON("t7")])
        XCTAssertTrue(target.matches(core: "A", terminal: candidates[0]))
        XCTAssertFalse(target.matches(core: "B", terminal: candidates[0]))
        XCTAssertFalse(target.matches(core: "A", terminal: nil))
        for other in candidates.dropFirst() {
            XCTAssertFalse(target.matches(core: "A", terminal: other))
        }
    }

    func testTerminalRecordDecodes() throws {
        let terminal = try snapshot([terminalJSON("box/t7", parent: "t3")])[0]
        XCTAssertEqual(terminal.machine, "box")
        XCTAssertEqual(terminal.labels["team"], "a=b")
        XCTAssertEqual(terminal.displayName, "claude")
        XCTAssertEqual(HerdrCoreTerminalStore.parentAddress(of: terminal), "box/t3")
    }

    func testEventsApplyInOrderAndStaleOnesAreDropped() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 10, terminals: try snapshot([terminalJSON("t1")]))

        XCTAssertEqual(store.apply(try event(10, "title", terminal: "t1", data: #"{"title":"stale"}"#)), .none)
        XCTAssertNil(store.terminals["t1"]?.title)

        XCTAssertEqual(store.apply(try event(11, "created", terminal: "t2", data: terminalJSON("t2", parent: "t1", created: 2))),
                       .added("t2"))
        XCTAssertEqual(store.apply(try event(12, "status", terminal: "t2",
                                             data: #"{"status":{"state":"blocked","app":"claude","msg":"Allow edit?"},"records":{},"reported":true,"status_ms":5}"#)),
                       .statusChanged("t2", previous: nil))
        XCTAssertEqual(store.terminals["t2"]?.status?.msg, "Allow edit?")
        // Present-but-null clears; absent keeps.
        store.apply(try event(13, "status", terminal: "t2", data: #"{"reported":true}"#))
        XCTAssertEqual(store.terminals["t2"]?.status?.state, "blocked")
        store.apply(try event(14, "status", terminal: "t2", data: #"{"status":null}"#))
        XCTAssertNil(store.terminals["t2"]?.status)

        store.apply(try event(15, "foreground", terminal: "t1", data: #"{"pid":9,"name":"vim","argv":["vim"],"cwd":"/tmp"}"#))
        XCTAssertEqual(store.terminals["t1"]?.foreground?.name, "vim")
        XCTAssertEqual(store.terminals["t1"]?.foregroundProgram?.name, "vim")
        XCTAssertEqual(store.terminals["t1"]?.foregroundProgram?.source, .herdrCore)
        store.apply(try event(16, "foreground", terminal: "t1", data: "null"))
        XCTAssertNil(store.terminals["t1"]?.foreground)
        XCTAssertNil(store.terminals["t1"]?.foregroundProgram)

        XCTAssertEqual(store.apply(try event(17, "size", terminal: "t1", data: #"{"cols":100,"rows":30}"#)), .updated("t1"))
        XCTAssertEqual(store.terminals["t1"]?.cols, 100)

        let rows = store.rows(includeFinished: false)
        XCTAssertEqual(rows.map(\.id), ["t1", "t2"])
        XCTAssertEqual(rows.map(\.depth), [0, 1])
    }

    func testLostKeepsRecordLiveUntilRestarted() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: try snapshot([terminalJSON("t1")]))
        XCTAssertEqual(store.apply(try event(2, "lost", terminal: "t1",
                                             data: #"{"reason":"signaled","exit_code":null,"signal":9,"finished_ms":null}"#)),
                       .ended("t1"))
        let lost = try XCTUnwrap(store.terminals["t1"])
        XCTAssertTrue(lost.isLive)
        XCTAssertTrue(lost.isAwaitingRestart)
        XCTAssertNil(lost.pid)
        XCTAssertEqual(store.apply(try event(3, "restarted", terminal: "t1", data: terminalJSON("t1"))), .restarted("t1"))
        XCTAssertFalse(try XCTUnwrap(store.terminals["t1"]).isAwaitingRestart)
    }

    func testFinishedHidesUnlessRequestedAndRemovedDrops() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: try snapshot([terminalJSON("t1"), terminalJSON("t2", created: 2)]))
        store.apply(try event(2, "finished", terminal: "t2",
                              data: #"{"reason":"exited","exit_code":0,"signal":null,"finished_ms":99}"#))
        XCTAssertEqual(store.rows(includeFinished: false).map(\.id), ["t1"])
        XCTAssertEqual(store.rows(includeFinished: true).map(\.id), ["t1", "t2"])
        XCTAssertEqual(store.apply(try event(3, "removed", terminal: "t2", data: "{}")), .removed("t2"))
        XCTAssertNil(store.terminals["t2"])
    }

    func testMissedReplacesSnapshot() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: try snapshot([terminalJSON("t1")]))
        let json = #"{"jsonrpc":"2.0","method":"missed","params":{"seq":57,"terminals":[\#(terminalJSON("t9"))]}}"#
        let missed = try XCTUnwrap(HerdrCore.decodeNotification(Data(json.utf8)))
        XCTAssertEqual(store.apply(missed), .reset)
        XCTAssertEqual(store.seq, 57)
        XCTAssertEqual(Array(store.terminals.keys), ["t9"])
        XCTAssertEqual(store.apply(try event(57, "title", terminal: "t9", data: #"{"title":"x"}"#)), .none)
    }

    func testLabelsEventCanIntroduceRecord() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: [])
        let data = #"{"labels":{"k":"v"},"record":\#(terminalJSON("t4"))}"#
        XCTAssertEqual(store.apply(try event(2, "labels", terminal: "t4", data: data)), .added("t4"))
        XCTAssertEqual(store.terminals["t4"]?.labels, ["k": "v"])
    }

    func testParentCyclesDoNotLoop() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: try snapshot([terminalJSON("t1", parent: "t2"), terminalJSON("t2", parent: "t1")]))
        // Neither is a root; both must still appear exactly once or not at all.
        XCTAssertLessThanOrEqual(store.rows(includeFinished: false).count, 2)
    }
}

final class HerdrCoreOutlineTests: XCTestCase {

    /// A live terminal; its address names the machine, as on the wire.
    private func terminal(
        _ address: String, cwd: String = "/srv/app", labels: [String: String] = [:],
        parent: String? = nil, created: Int = 1, state: String = "live"
    ) throws -> HerdrCore.Terminal {
        var record = try HerdrCore.decoder.decode(
            HerdrCore.Terminal.self, from: Data(terminalJSON(address, parent: parent, created: created, state: state).utf8))
        record.cwd = cwd
        record.labels = labels
        return record
    }

    private func document(_ spaces: String) throws -> HerdrCoreLayoutDocument {
        try HerdrCore.decoder.decode(HerdrCoreLayoutDocument.self, from: Data(#"{"spaces":[\#(spaces)]}"#.utf8))
    }

    private func space(_ id: String, name: String = "", tabs: [(id: String, terminals: [String])]) -> String {
        let tabs = tabs.map { tab in
            let panes = tab.terminals.map { #"{"id":"p-\#($0)","type":"block","content":{"terminal":"\#($0)"}}"# }
            return #"{"id":"\#(tab.id)","name":"","root":{"id":"r-\#(tab.id)","type":"row","children":[\#(panes.joined(separator: ","))]}}"#
        }
        return #"{"id":"\#(id)","name":"\#(name)","folder":"/srv","tabs":[\#(tabs.joined(separator: ","))]}"#
    }

    private func snapshot(_ terminals: [HerdrCore.Terminal]) -> HerdrCoreTerminalStore {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: terminals)
        return store
    }

    private func rows(
        _ terminals: [HerdrCore.Terminal], finished: Bool = false, includeMachines: Bool = true, keeping: Set<String> = []
    ) -> [HerdrCoreTerminalStore.Row] {
        snapshot(terminals).rows(includeFinished: finished, includeMachines: includeMachines, keeping: keeping)
    }

    /// `Title[tab: terminals]`, one line per space.
    private func summary(_ outline: HerdrCoreOutline) -> [String] {
        outline.spaces.map { space in
            let tabs = space.tabs.map { "\($0.id): \($0.entries.map(\.address).joined(separator: " "))" }
            return "\(space.displayTitle)[\(tabs.joined(separator: ", "))]"
        }
    }

    // MARK: Wire

    func testDocumentEventsNameTheirMachine() throws {
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: [])
        XCTAssertEqual(store.apply(try event(2, "doc", terminal: nil, data: #"{"name":"herdr-app","version":2}"#)),
                       .documentChanged(name: "herdr-app", machine: nil))
        let remote = #"{"jsonrpc":"2.0","method":"event","params":{"seq":3,"type":"doc","machine":"box","data":{"name":"herdr-app","version":7}}}"#
        XCTAssertEqual(store.apply(try XCTUnwrap(HerdrCore.decodeNotification(Data(remote.utf8)))),
                       .documentChanged(name: "herdr-app", machine: "box"))
        XCTAssertEqual(store.apply(try event(3, "doc", terminal: nil, data: #"{"name":"herdr-app","version":8}"#)), .none)
        // Without data the stream goes on, and the document counts as changed.
        let bare = #"{"jsonrpc":"2.0","method":"event","params":{"seq":4,"type":"doc"}}"#
        XCTAssertEqual(store.apply(try XCTUnwrap(HerdrCore.decodeNotification(Data(bare.utf8)))),
                       .documentChanged(name: nil, machine: nil))
        XCTAssertEqual(store.seq, 4)
    }

    func testDocumentAndMachineRepliesDecode() throws {
        typealias Reply = HerdrCore.DocumentResult<HerdrCoreLayoutDocument>
        let unwritten = try HerdrCore.decoder.decode(Reply.self, from: Data(#"{"value":null,"version":0}"#.utf8))
        XCTAssertNil(unwritten.value)
        let machines = try HerdrCore.decoder.decode(HerdrCore.MachinesResult.self, from: Data(
            #"{"machines":[{"name":"box","state":"connected","target":"box"},{"name":"tmp","state":"unreachable","temporary":true}]}"#.utf8))
        XCTAssertEqual(machines.machines.map(\.isConnected), [true, false])
        XCTAssertEqual(machines.machines.map(\.temporary), [nil, true])
    }

    func testRequestsOmitAbsentFields() throws {
        func json(_ value: some Encodable) throws -> NSDictionary {
            try XCTUnwrap(JSONSerialization.jsonObject(with: HerdrCore.encoder.encode(value)) as? NSDictionary)
        }
        XCTAssertEqual(try json(HerdrCore.DocumentParams(name: "herdr-app")), ["name": "herdr-app"])
        XCTAssertEqual(try json(HerdrCore.RunParams()), ["wait": false, "no_parent": true])
        XCTAssertEqual(try json(HerdrCore.RunParams(cwd: "/w", on: "box", labels: ["herdr.space": "sp1"], keep: true)),
                       ["wait": false, "no_parent": true, "cwd": "/w", "on": "box", "labels": ["herdr.space": "sp1"], "keep": true])
    }

    // MARK: Document

    func testUnknownFieldsAndPanesAreSkipped() throws {
        let document = try document(#"""
            {"id":"sp1","color":"red","tabs":[
              {"id":"tb1","name":"server","floating":[],"root":{"id":"r","type":"column","children":[
                {"id":"p1","type":"block","content":{"terminal":"t1"},"size":{"px":90}},
                {"id":"p2","type":"block","content":{"mod":"files","props":{}}},
                {"id":"s","type":"hologram","children":[{"id":"p3","type":"block","content":{"terminal":"t2"}}]}]}},
              {"id":"tb2"}]},
            {"id":"sp2"}
            """#)
        XCTAssertEqual(document.spaces.map(\.id), ["sp1", "sp2"])
        XCTAssertEqual(document.spaces[0].tabs.map(\.terminals), [["t1", "t2"], []])
        XCTAssertEqual(document.spaces[0].tabs.map(\.name), ["server", ""])
    }

    func testTabsAreGroupedInDocumentOrder() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(
            space("sp1", name: "api", tabs: [("tb2", ["t3"]), ("tb1", ["t1", "gone"])]) + "," + space("sp0", tabs: [("tb0", ["t2"])])
                + "," + space("dead", tabs: [("tb9", ["gone2"])]))
        let outline = topology.outline(rows: rows([
            try terminal("t1"), try terminal("t2", cwd: "/srv/web"), try terminal("t3"), try terminal("t4"),
        ]))
        XCTAssertEqual(summary(outline), ["api[tb2: t3, tb1: t1]", "web[tb0: t2]"])
        XCTAssertEqual(outline.loose.map(\.address), ["t4"])
        XCTAssertEqual(outline.space(of: "t1")?.id, "sp1")
        XCTAssertTrue(outline.showsSpaceHeaders)
    }

    func testBeforeReadingADocumentEveryTerminalIsLoose() throws {
        var topology = HerdrCoreTopology()
        let list = rows([
            try terminal("t1", labels: ["herdr.space": "sp1"]), try terminal("t2", parent: "t1", created: 2), try terminal("t3", created: 3),
        ])
        let outline = topology.outline(rows: list)
        XCTAssertEqual(outline.spaces, [])
        XCTAssertEqual(outline.loose, list.map { .init(address: $0.id, depth: $0.depth) })
        XCTAssertFalse(outline.showsSpaceHeaders)
    }

    func testNullDocumentAdoptsLabelsAndDropsOldLayout() throws {
        typealias Reply = HerdrCore.DocumentResult<HerdrCoreLayoutDocument>
        let empty = try HerdrCore.decoder.decode(Reply.self, from: Data(#"{"value":null,"version":0}"#.utf8))
        var topology = HerdrCoreTopology()
        let list = rows([
            try terminal("t1", labels: ["herdr.space": "s1"]),
            try terminal("box/t1", labels: ["herdr.space": "s1"]),
            try terminal("box/t2"),
        ])
        topology.received(empty, on: nil)
        topology.documents["box"] = try document(space("old", tabs: [("t", ["t2"])]))
        topology.received(empty, on: "box")
        let outline = topology.outline(rows: list)
        XCTAssertEqual(outline.space(of: "t1")?.id, "s1")
        XCTAssertEqual(outline.space(of: "box/t1")?.id, "box/s1")
        XCTAssertEqual(outline.loose.map(\.address), ["box/t2"])
    }

    func testHelpersFollowTheirParentUnlessPlaced() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", tabs: [("tb1", ["t1"]), ("tb2", ["t4"])]))
        let outline = topology.outline(rows: rows([
            try terminal("t1"), try terminal("t2", parent: "t1", created: 2), try terminal("t3", parent: "t2", created: 3),
            try terminal("t4", parent: "t2", created: 4), try terminal("t5", parent: "t4", created: 5),
            try terminal("t6", created: 6), try terminal("t7", parent: "t6", created: 7),
        ]))
        XCTAssertEqual(outline.spaces[0].tabs.map(\.entries), [
            [.init(address: "t1", depth: 0), .init(address: "t2", depth: 1), .init(address: "t3", depth: 2)],
            [.init(address: "t4", depth: 0), .init(address: "t5", depth: 1)],
        ])
        XCTAssertEqual(outline.loose, [.init(address: "t6", depth: 0), .init(address: "t7", depth: 1)])
    }

    func testFinishedTerminalsLeaveTheirSpace() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", tabs: [("tb1", ["t1", "t2"])]))
        let outline = topology.outline(rows: rows([try terminal("t1"), try terminal("t2", state: "finished")], finished: true))
        XCTAssertEqual(summary(outline), ["app[tb1: t1]"])
        XCTAssertEqual(outline.loose.map(\.address), ["t2"])
    }

    func testKeyboardSelectionFollowsLiveRowsThroughLayoutAndExit() throws {
        var topology = HerdrCoreTopology()
        let terminals = try [terminal("t1"), terminal("t2"), terminal("t3")]
        let initial = topology.outline(rows: rows(terminals))
        topology.documents[nil] = try document(space("s", tabs: [("tab", ["t3"])]))
        let grouped = topology.outline(rows: rows(terminals))
        XCTAssertEqual(grouped.liveAddresses, ["t3", "t1", "t2"])
        XCTAssertNil(grouped.selection(keeping: nil, from: initial))
        XCTAssertEqual(grouped.selection(keeping: "t1", from: initial), "t1")
        let ended = topology.outline(rows: rows([
            try terminal("t1", state: "finished"), terminals[1], terminals[2],
        ], finished: true))
        XCTAssertEqual(ended.addresses, grouped.addresses)
        XCTAssertEqual(ended.liveAddresses, ["t3", "t2"])
        XCTAssertEqual(ended.selection(keeping: "t1", from: grouped), "t2")
    }

    // MARK: Labels

    func testLabeledTerminalsMissingFromTheDocumentArePlaced() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", name: "api", tabs: [("tb1", ["t1"])]))
        topology.documents["box"] = try document(space("sp1", name: "api", tabs: [("tb1", ["t1"])]))
        let outline = topology.outline(rows: rows([
            try terminal("t1"), try terminal("box/t1"),
            try terminal("t2", labels: ["herdr.space": "sp1", "herdr.tab": "tb1"]),
            try terminal("t3", labels: ["herdr.space": "sp1", "herdr.tab": ""]),
            try terminal("t4", cwd: "/srv/new", labels: ["herdr.space": "sp9"]),
            try terminal("t5", labels: ["herdr.space": "sp9", "herdr.tab": "tb7"]),
            try terminal("t6", labels: ["herdr.space": ""]),
            try terminal("box/t2", labels: ["herdr.space": "sp1"]),
        ]))
        XCTAssertEqual(summary(outline), [
            "api[tb1: t1 t2, adopt:tb:t3: t3]",
            "new[adopt:tb:t4: t4, tb7: t5]",
            "api · box[box/tb1: box/t1, box/adopt:tb:t2: box/t2]",
        ])
        XCTAssertEqual(outline.loose.map(\.address), ["t6"])
    }

    func testATerminalIsListedOnceWhenAnotherMachinesDocumentHoldsIt() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", name: "api", tabs: [("tb1", ["t1", "box/t1"])]))
        topology.documents["box"] = try document(space("sp2", name: "web", tabs: [("tb2", ["t2"])]))
        let outline = topology.outline(rows: rows([
            try terminal("t1"), try terminal("box/t1", labels: ["herdr.space": "sp2"]), try terminal("box/t2"),
        ]))
        XCTAssertEqual(summary(outline), ["api[tb1: t1 box/t1]", "web · box[box/tb2: box/t2]"])
        XCTAssertEqual(outline.loose, [])
    }

    func testHidingOtherMachinesKeepsOnlyTheirOpenTerminals() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", name: "api", tabs: [("tb1", ["t1", "box/t3"])]))
        topology.documents["box"] = try document(space("sp2", name: "web", tabs: [("tb2", ["t1"]), ("tb3", ["t2"])]))
        let terminals = [
            try terminal("t1"), try terminal("t2", parent: "t1", created: 2), try terminal("t4", created: 3),
            try terminal("box/t1"), try terminal("box/t2"), try terminal("box/t3"), try terminal("box/t4"),
        ]
        let all = topology.outline(rows: rows(terminals))
        XCTAssertEqual(summary(all), ["api[tb1: t1 t2 box/t3]", "web · box[box/tb2: box/t1, box/tb3: box/t2]"])
        XCTAssertEqual(all.loose.map(\.address), ["box/t4", "t4"])

        let local = topology.outline(rows: rows(terminals, includeMachines: false))
        XCTAssertEqual(summary(local), ["api[tb1: t1 t2]"])
        XCTAssertEqual(local.loose.map(\.address), ["t4"])

        let open = topology.outline(rows: rows(terminals, includeMachines: false, keeping: ["box/t2"]))
        XCTAssertEqual(summary(open), ["api[tb1: t1 t2]", "web · box[box/tb3: box/t2]"])
    }

    func testHidingBackgroundTerminalsKeepsPlacedAndOpenOnes() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", tabs: [("tb1", ["t1"]), ("tb2", ["t4"])]))
        let list = rows([
            try terminal("t1"), try terminal("t2", parent: "t1", created: 2), try terminal("t3", parent: "t2", created: 3),
            try terminal("t4", parent: "t2", created: 4), try terminal("t5", labels: ["herdr.space": "sp1"], parent: "t2", created: 5),
            // Its parent ended, so nothing listed leads to it.
            try terminal("t6", parent: "t9", created: 6), try terminal("t7", parent: "t6", created: 7),
        ])
        let outline = topology.outline(rows: list, includeBackground: false)
        XCTAssertEqual(summary(outline), ["app[tb1: t1, tb2: t4, adopt:tb:t5: t5]"])
        XCTAssertEqual(outline.loose, [.init(address: "t6", depth: 0)])
        XCTAssertEqual(outline.liveAddresses, ["t1", "t4", "t5", "t6"])

        let open = topology.outline(rows: list, includeBackground: false, keeping: ["t3"])
        let tab = try XCTUnwrap(open.spaces.first?.tabs.first)
        XCTAssertEqual(tab.entries, [.init(address: "t1", depth: 0), .init(address: "t3", depth: 1)])
    }

    func testHidingBackgroundTerminalsKeepsHelpersOfEndedOnes() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        let list = rows([
            try terminal("t1", state: "finished"), try terminal("t2", parent: "t1", created: 2),
            try terminal("t3", parent: "t2", created: 3),
        ], finished: true)
        XCTAssertEqual(topology.outline(rows: list, includeBackground: false).addresses, ["t1", "t2"])
    }

    func testShowFinishedKeepsDocumentedAndLabeledChildrenOutsideLiveSpaces() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp", tabs: [("a", ["t1"]), ("b", ["box/t2"])]))
        topology.documents["box"] = try document("")
        let list = try [
            terminal("t1"), terminal("box/t1"),
            terminal("box/t2", parent: "t1", created: 2, state: "finished"),
            terminal("t3", labels: ["herdr.space": "sp"], parent: "t1", created: 3, state: "finished"),
            terminal("t4", parent: "t1", created: 4, state: "finished"),
        ]
        let shown = topology.outline(rows: rows(list, finished: true), includeBackground: false)
        XCTAssertEqual(shown.spaces.flatMap(\.addresses), ["t1"])
        XCTAssertEqual(shown.liveAddresses, ["t1", "box/t1"])
        XCTAssertEqual(shown.loose.map(\.address), ["box/t1", "box/t2", "t3"])
        XCTAssertEqual(topology.outline(rows: rows(list), includeBackground: false).addresses, shown.liveAddresses)
    }

    func testSnapshotStatusChangesUseReplacementVisibility() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        let parent = try terminal("t1")
        var helper = try terminal("t2", parent: "t1")
        var store = HerdrCoreTerminalStore()
        store.reset(seq: 1, terminals: [parent, helper])
        let before = store

        // Losing the parent reveals a blocked helper. A new terminal is not a change.
        helper.status = .init(state: "blocked")
        var new = try terminal("t3")
        new.status = .init(state: "done")
        store.apply(.missed(seq: 2, terminals: [helper, new]))
        func changes(from previous: HerdrCoreTerminalStore, includeBackground: Bool = false) -> [String] {
            var changes = HerdrCoreStatusChanges()
            changes.recordSnapshot(from: previous, to: store, machines: [:])
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: includeBackground)
            return changes.takeReady(store: store, outline: outline, machines: [:],
                                     readingMachines: false, readingDocuments: [], open: [])
        }
        XCTAssertEqual(changes(from: before), ["t2"])

        // Restoring the parent hides the next change unless helpers are shown.
        let orphaned = store
        helper.status = .init(state: "done")
        store.apply(.missed(seq: 3, terminals: [parent, helper, new]))
        XCTAssertEqual(changes(from: orphaned), [])
        XCTAssertEqual(changes(from: orphaned, includeBackground: true), ["t2"])
    }

    func testLiveDoneNotifiesBeforeTerminalFinishesDuringLayoutRefresh() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        var store = snapshot([try terminal("t1")])
        var changes = HerdrCoreStatusChanges()
        func take(_ reading: Set<String?>) -> [String] {
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
            return changes.takeReady(store: store, outline: outline, machines: [:],
                                     readingMachines: true, readingDocuments: reading, open: [])
        }
        let status = try event(2, "status", terminal: "t1", data: #"{"status":{"state":"done"}}"#)
        XCTAssertEqual(store.apply(status), .statusChanged("t1", previous: nil))
        changes.record(try XCTUnwrap(store.terminals["t1"]), machines: [:])
        XCTAssertEqual(take([nil]), ["t1"])
        store.apply(try event(3, "finished", terminal: "t1", data: #"{"reason":"exited","exit_code":0,"finished_ms":99}"#))
        XCTAssertTrue(store.rows(includeFinished: false).isEmpty)
        XCTAssertEqual(take([]), [])
    }

    func testOnlyUnlabeledChildrenOfRunningParentsWaitForLayout() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        var restarting = try terminal("t5")
        restarting.pid = nil
        restarting.reason = "lost"
        let records = try [
            terminal("t1"), terminal("t2", parent: "t1"),
            terminal("t3", labels: ["herdr.space": "sp"], parent: "t1"),
            terminal("t4", parent: "gone"), restarting, terminal("t6", parent: "t5"),
        ]
        for showBackground in [false, true] {
            var changes = HerdrCoreStatusChanges()
            var store = snapshot(records)
            for var item in records where item.parent != nil {
                item.status = .init(state: "blocked")
                store.upsert(item)
                changes.record(item, machines: [:])
            }
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: showBackground)
            let immediate = changes.takeReady(store: store, outline: outline, machines: [:],
                                              readingMachines: false, readingDocuments: [nil], open: [])
            XCTAssertEqual(Set(immediate), showBackground ? ["t2", "t3", "t4", "t6"] : ["t3", "t4", "t6"])
            XCTAssertEqual(changes.takeReady(store: store, outline: outline, machines: [:],
                                             readingMachines: false, readingDocuments: [], open: []), [])
        }
    }

    func testMissedStatusWaitsForReplacementLayoutInBothDirections() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp", tabs: [("tab", ["t2"])]))
        let parent = try terminal("t1")
        var oldTab = try terminal("t2", parent: "t1")
        var newTab = try terminal("t3", parent: "t1")
        let before = snapshot([parent, oldTab, newTab])
        oldTab.status = .init(state: "done")
        newTab.status = .init(state: "blocked")
        var store = before
        store.apply(.missed(seq: 2, terminals: [parent, oldTab, newTab]))
        var changes = HerdrCoreStatusChanges()
        changes.recordSnapshot(from: before, to: store, machines: [:])
        func take(reading: Set<String?>) -> [String] {
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
            return changes.takeReady(store: store, outline: outline, machines: [:],
                                     readingMachines: true, readingDocuments: reading, open: [])
        }
        XCTAssertEqual(take(reading: [nil]), [])
        topology.received(.init(value: try document(space("sp", tabs: [("tab", ["t3"])]))), on: nil)
        XCTAssertEqual(take(reading: ["box"]), ["t3"])
        topology.received(.init(value: nil), on: nil)
        XCTAssertEqual(take(reading: []), [])
    }

    func testRemoteStatusWaitsForMachineAndBothDocumentsAndUsesLatestChangeOnce() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        topology.documents["box"] = try document("")
        let parent = try terminal("box/t1")
        var child = try terminal("box/t2", parent: "t1")
        let before = snapshot([parent, child])
        child.status = .init(state: "blocked")
        var store = snapshot([parent, child])
        var changes = HerdrCoreStatusChanges()
        let machines = ["box": HerdrCore.Machine(id: "A", name: "box", state: "connected", temporary: false)]
        changes.recordSnapshot(from: before, to: store, machines: machines)
        func take(_ reading: Set<String?>, listing: Bool = false) -> [String] {
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
            return changes.takeReady(store: store, outline: outline, machines: machines,
                                     readingMachines: listing, readingDocuments: reading, open: [])
        }
        XCTAssertEqual(take([], listing: true), [])
        XCTAssertEqual(take(["box"]), [])
        child.status = .init(state: "done")
        store.upsert(child)
        changes.record(child, machines: machines)
        changes.recordSnapshot(from: store, to: store, machines: machines)
        topology.received(.init(value: nil), on: "box")
        XCTAssertEqual(take([nil]), [])
        topology.received(.init(value: try document(space("sp", tabs: [("tab", ["box/t2"])]))), on: nil)
        XCTAssertEqual(take(["other"]), ["box/t2"])
        XCTAssertEqual(take([]), [])
    }

    func testTemporaryMachineHelperNotifiesBeforeFinishingDuringGatewayRefresh() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        let machines = ["box": HerdrCore.Machine(id: "A", name: "box", state: "connected", temporary: true)]
        var child = try terminal("box/t2", parent: "t1")
        child.status = .init(state: "done")
        var store = snapshot([try terminal("box/t1"), child])
        for listing in [false, true] {
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
            XCTAssertTrue(outline.liveAddresses.contains(child.address))
            var changes = HerdrCoreStatusChanges()
            changes.record(child, machines: machines)
            let ready = changes.takeReady(store: store, outline: outline, machines: machines,
                                          readingMachines: listing, readingDocuments: [nil], open: [])
            XCTAssertEqual(ready, [child.address])
        }
        store.apply(try event(2, "finished", terminal: child.address, data: #"{"reason":"exited","exit_code":0,"finished_ms":99}"#))
        XCTAssertEqual(store.rows(includeFinished: false).map(\.id), ["box/t1"])
    }

    func testUnconfirmedLayoutKeepsHelperVisibleUnlessThatLayoutIsRefreshing() throws {
        let child = try terminal("box/t2", parent: "t1")
        let list = rows([try terminal("box/t1"), child])
        for unavailable: String? in [nil, "box"] {
            let other: String? = unavailable == nil ? "box" : nil
            var topology = HerdrCoreTopology()
            topology.documents[other] = try document("")
            for cached in [false, true] {
                if cached {
                    topology.documents[unavailable] = try document("")
                    topology.unconfirmed.insert(unavailable)
                }
                let outline = topology.outline(rows: list, includeBackground: false)
                XCTAssertTrue(outline.liveAddresses.contains(child.address))
                XCTAssertEqual(outline.helperVisibility(of: child, readingDocuments: [other]), .visible)
                XCTAssertEqual(outline.helperVisibility(of: child, readingDocuments: [unavailable]), .pending)
                XCTAssertEqual(outline.helperVisibility(of: child, readingDocuments: [nil, "box"]), .pending)
            }
            topology.received(.init(value: nil), on: unavailable)
            let confirmed = topology.outline(rows: list, includeBackground: false)
            XCTAssertFalse(confirmed.liveAddresses.contains(child.address))
            XCTAssertEqual(confirmed.helperVisibility(of: child, readingDocuments: [other]), .pending)
        }
    }

    /// A pending decision is justified only if the outstanding reads could
    /// produce both a visible and a hidden row. Compare with settled outlines.
    func testRemoteHelperDeferralMatchesPossibleLayoutOutcomes() throws {
        let child = try terminal("box/t2", parent: "t1")
        let list = rows([try terminal("box/t1"), child])
        enum Layout: CaseIterable {
            case missing, empty, placed, staleEmpty, stalePlaced
        }
        let empty = try document("")
        let gatewayTab = try document(space("gateway", tabs: [("a", ["box/t2"])]))
        let ownerTab = try document(space("owner", tabs: [("b", ["t2"])]))
        func outline(_ gateway: Layout, _ owner: Layout) -> HerdrCoreOutline {
            var topology = HerdrCoreTopology()
            func set(_ layout: Layout, on machine: String?, tab: HerdrCoreLayoutDocument) {
                if layout == .missing { return }
                topology.documents[machine] = layout == .placed || layout == .stalePlaced ? tab : empty
                if layout == .staleEmpty || layout == .stalePlaced { topology.unconfirmed.insert(machine) }
            }
            set(gateway, on: nil, tab: gatewayTab)
            set(owner, on: "box", tab: ownerTab)
            return topology.outline(rows: list, includeBackground: false)
        }
        let replies: [Layout] = [.empty, .placed, .staleEmpty, .stalePlaced]
        for gateway in Layout.allCases {
            for owner in Layout.allCases {
                let current = outline(gateway, owner)
                for reads: Set<String?> in [[], [nil], ["box"], [nil, "box"]] {
                    let gateways = reads.contains(nil) ? replies : [gateway]
                    let owners = reads.contains("box") ? replies : [owner]
                    let outcomes = Set(gateways.flatMap { g in
                        owners.map { o in outline(g, o).liveAddresses.contains(child.address) }
                    })
                    let expected: HerdrCoreOutline.Visibility = outcomes.count > 1 ? .pending
                        : (outcomes.contains(true) ? .visible : .hidden)
                    XCTAssertEqual(current.helperVisibility(of: child, readingDocuments: reads), expected,
                                   "gateway \(gateway), owner \(owner), reads \(reads)")
                }
            }
        }
    }

    func testRemoteChildWithStablePlacementNotifiesDuringOtherDocumentRead() throws {
        for placedOnGateway in [true, false] {
            var topology = HerdrCoreTopology()
            topology.documents[nil] = try document(placedOnGateway ? space("s", tabs: [("a", ["box/t2"])]) : "")
            topology.documents["box"] = try document(placedOnGateway ? "" : space("s", tabs: [("a", ["t2"])]))
            var child = try terminal("box/t2", parent: "t1")
            child.status = .init(state: "done")
            let store = snapshot([try terminal("box/t1"), child])
            let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
            var changes = HerdrCoreStatusChanges()
            changes.record(child, machines: [:])
            let ready = changes.takeReady(store: store, outline: outline, machines: [:], readingMachines: false,
                                          readingDocuments: placedOnGateway ? ["box"] : [nil], open: [])
            XCTAssertEqual(ready, ["box/t2"])
        }
    }

    func testDuplicatePlacementNotifiesBeforeRemoteHelperFinishesDuringRefresh() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("gateway", tabs: [("a", ["box/t2"])]))
        topology.documents["box"] = try document(space("remote", tabs: [("b", ["t2"])]))
        let parent = try terminal("box/t1")
        var child = try terminal("box/t2", parent: "t1")
        child.status = .init(state: "done")
        var store = snapshot([parent, child])
        let outline = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
        XCTAssertEqual(outline.spaces.map(\.id), ["gateway"])
        XCTAssertEqual(outline.addresses.filter { $0 == child.address }, [child.address])

        var changes = HerdrCoreStatusChanges()
        changes.record(child, machines: [:])
        XCTAssertEqual(changes.takeReady(store: store, outline: outline, machines: [:], readingMachines: false,
                                         readingDocuments: [nil, "box"], open: []), [])
        // The remote document has settled. Its tab counts even though the gateway won display order.
        XCTAssertEqual(changes.takeReady(store: store, outline: outline, machines: [:], readingMachines: false,
                                         readingDocuments: [nil], open: []), [child.address])
        store.apply(try event(2, "finished", terminal: child.address, data: #"{"reason":"exited","exit_code":0,"finished_ms":99}"#))
        let finished = topology.outline(rows: store.rows(includeFinished: false), includeBackground: false)
        XCTAssertEqual(finished.addresses, [parent.address])
        XCTAssertEqual(changes.takeReady(store: store, outline: finished, machines: [:], readingMachines: false,
                                         readingDocuments: [], open: []), [])
    }

    func testRemovingDuplicatePlacementChangesVisibilityDecisionWithoutMovingRows() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("gateway", tabs: [("a", ["box/t2"])]))
        topology.documents["box"] = try document(space("remote", tabs: [("b", ["t2"])]))
        let child = try terminal("box/t2", parent: "t1")
        let list = rows([try terminal("box/t1"), child])
        let both = topology.outline(rows: list, includeBackground: false)
        XCTAssertEqual(both.helperVisibility(of: child, readingDocuments: [nil]), .visible)
        XCTAssertEqual(both.helperVisibility(of: child, readingDocuments: ["box"]), .visible)

        topology.received(.init(value: nil), on: "box")
        let gatewayOnly = topology.outline(rows: list, includeBackground: false)
        XCTAssertEqual(gatewayOnly.spaces, both.spaces)
        XCTAssertEqual(gatewayOnly.loose, both.loose)
        // The controller skips assigning an equal outline, so the lost placement must affect equality.
        XCTAssertNotEqual(gatewayOnly, both)
        XCTAssertEqual(gatewayOnly.helperVisibility(of: child, readingDocuments: [nil]), .pending)
        XCTAssertEqual(gatewayOnly.helperVisibility(of: child, readingDocuments: ["box"]), .visible)
    }

    func testPendingStatusesDropOpenedRemovedReusedAndReassignedTerminals() throws {
        var changes = HerdrCoreStatusChanges()
        let machines = ["box": HerdrCore.Machine(id: "A", name: "box", state: "connected", temporary: false)]
        let parents = try [terminal("t0"), terminal("box/t0")]
        let records = try ["t1", "t2", "t3", "box/t4", "t5"].map { address in
            var item = try terminal(address, parent: "t0")
            item.status = .init(state: "blocked")
            changes.record(item, machines: machines)
            return item
        }
        var store = snapshot(parents + records)
        func take(_ reading: Set<String?>, open: Set<String> = []) -> [String] {
            let outline = HerdrCoreTopology().outline(rows: store.rows(includeFinished: false), includeBackground: false)
            return changes.takeReady(store: store, outline: outline,
                machines: ["box": .init(id: "B", name: "box", state: "connected", temporary: false)],
                readingMachines: false, readingDocuments: reading, open: open)
        }
        XCTAssertEqual(take([nil, "box"], open: ["t1"]), [])
        var reused = records[2]
        reused.created_ms += 1
        reused.status = .init(state: "error")
        var cleared = records[4]
        cleared.status = nil
        let before = store
        store.apply(.missed(seq: 2, terminals: parents + [records[0], reused, records[3], cleared]))
        changes.recordSnapshot(from: before, to: store, machines: machines)
        XCTAssertEqual(take([]), [])
    }

    func testHelperStaysVisibleWhileParentAwaitsRestart() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        var parent = try terminal("t1")
        let helper = try terminal("t2", parent: "t1")
        func listed() -> [String] {
            topology.outline(rows: rows([parent, helper]), includeBackground: false).addresses
        }
        parent.pid = nil
        parent.reason = "lost"
        XCTAssertEqual(listed(), ["t1", "t2"])
        parent.pid = 42
        parent.reason = nil
        XCTAssertEqual(listed(), ["t1"])
    }

    func testUnconfirmedLayoutsKeepPlacementButDoNotHideHelpers() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp1", tabs: [("tb1", ["t1"])]))
        topology.documents["box"] = try document("")
        let list = rows([try terminal("t1"), try terminal("t2", parent: "t1"),
                         try terminal("box/t1"), try terminal("box/t2", parent: "t1")])
        func outline() -> HerdrCoreOutline { topology.outline(rows: list, includeBackground: false) }
        XCTAssertEqual(Set(outline().addresses), ["t1", "box/t1"])

        topology.unconfirmed.insert("box")
        XCTAssertEqual(Set(outline().addresses), ["t1", "box/t1", "box/t2"])
        topology.unconfirmed = Set(topology.documents.keys)
        XCTAssertEqual(summary(outline()), ["app[tb1: t1 t2]"])
        topology.received(.init(value: nil), on: "box")
        XCTAssertEqual(Set(outline().addresses), ["t1", "t2", "box/t1", "box/t2"])
        topology.received(.init(value: nil), on: nil)
        XCTAssertEqual(Set(outline().addresses), ["t1", "box/t1"])
    }

    func testHidingBackgroundTerminalsWaitsForTheLayouts() throws {
        var topology = HerdrCoreTopology()
        let list = rows([
            try terminal("t1"), try terminal("t2", parent: "t1", created: 2),
            try terminal("box/t1", created: 3), try terminal("box/t2", parent: "t1", created: 4),
        ])
        func listed() -> Set<String> { Set(topology.outline(rows: list, includeBackground: false).addresses) }
        XCTAssertEqual(listed(), ["t1", "t2", "box/t1", "box/t2"])

        // This core's layout can hold another machine's terminal.
        topology.documents["box"] = try document("")
        XCTAssertEqual(listed(), ["t1", "t2", "box/t1", "box/t2"])

        topology.documents = [nil: try document("")]
        XCTAssertEqual(listed(), ["t1", "box/t1", "box/t2"])

        topology.documents["box"] = try document("")
        XCTAssertEqual(listed(), ["t1", "box/t1"])
    }

    // MARK: New terminals and names

    func testTerminalIdentityRejectsReusedAddressesAndMissingMachineIDs() throws {
        let t = try terminal("box/t1", created: 10)
        let target = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "gateway", terminal: t, machineID: "original"))
        XCTAssertEqual(target.routedAddress, "original/t1")
        XCTAssertTrue(target.matches(coreID: "gateway", terminal: t, machineID: "original"))
        XCTAssertFalse(target.matches(coreID: "gateway", terminal: t, machineID: "replacement"))
        XCTAssertFalse(target.matches(coreID: "gateway", terminal: t, machineID: nil))
        XCTAssertFalse(target.matches(coreID: "other", terminal: t, machineID: "original"))
        XCTAssertFalse(target.matches(coreID: "gateway", terminal: try terminal("box/t1", created: 11), machineID: "original"))
        XCTAssertFalse(target.matches(coreID: "gateway", terminal: try terminal("box/t1", created: 10, state: "finished"), machineID: "original"))
        XCTAssertNil(HerdrCore.TerminalIdentity(coreID: "gateway", terminal: t, machineID: nil))
        let local = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "gateway", terminal: terminal("t1"), machineID: nil))
        XCTAssertEqual(local.routedAddress, "t1")
        XCTAssertFalse(local.matches(coreID: "gateway", terminal: nil, machineID: nil))
    }

    func testMutationsRequireTheCapturedTerminalAndExpectedState() throws {
        let live = try terminal("box/t1", created: 10)
        let ended = try terminal("box/t1", created: 10, state: "finished")
        let running = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "G", terminal: live, machineID: "A"))
        XCTAssertNil(HerdrCore.TerminalIdentity(coreID: "G", terminal: ended, machineID: "A"))
        let finished = try XCTUnwrap(HerdrCore.TerminalIdentity(
            coreID: "G", terminal: ended, machineID: "A", allowFinished: true))
        XCTAssertTrue(HerdrCore.TerminalAction.remove.accepts(finished))
        XCTAssertFalse(HerdrCore.TerminalAction.remove.accepts(running))
        for action in [HerdrCore.TerminalAction.kill, .keep(false), .keep(true)] {
            XCTAssertTrue(action.accepts(running))
            XCTAssertFalse(action.accepts(finished))
        }
        XCTAssertEqual(finished.routedAddress, "A/t1")
        XCTAssertTrue(finished.matches(coreID: "G", terminal: ended, machineID: "A"))
        XCTAssertFalse(finished.matches(coreID: "G", terminal: live, machineID: "A"))
        XCTAssertFalse(finished.matches(coreID: "G", terminal: ended, machineID: "B"))
        XCTAssertFalse(finished.matches(coreID: "G2", terminal: ended, machineID: "A"))
        XCTAssertFalse(finished.matches(coreID: "G", terminal: try terminal("box/t1", created: 11, state: "finished"), machineID: "A"))
    }

    func testLaunchWaitsForPlacementBeforeComputingParameters() throws {
        let local = try terminal("t1", cwd: "/project", labels: ["herdr.space": "s"])
        let remote = try terminal("box/t2")
        let target = HerdrCoreLaunchTarget.terminal(try XCTUnwrap(
            HerdrCore.TerminalIdentity(coreID: "G", terminal: local, machineID: nil)))
        let other = HerdrCoreLaunchTarget.terminal(try XCTUnwrap(
            HerdrCore.TerminalIdentity(coreID: "G", terminal: remote, machineID: "A")))
        XCTAssertEqual(target.placement(readingMachines: false, reading: [nil], failed: []), .pending)
        XCTAssertEqual(target.placement(readingMachines: false, reading: [], failed: [nil]), .retry([nil]))
        XCTAssertEqual(target.placement(readingMachines: false, reading: [nil], failed: [nil], retried: true), .pending)
        XCTAssertEqual(target.placement(readingMachines: false, reading: [], failed: [nil], retried: true), .unavailable)
        XCTAssertEqual(target.placement(readingMachines: false, reading: [], failed: [], retried: true), .ready)
        XCTAssertEqual(other.placement(readingMachines: true, reading: [], failed: []), .pending)
        XCTAssertEqual(other.placement(readingMachines: false, reading: [nil], failed: []), .pending)
        XCTAssertEqual(other.placement(readingMachines: false, reading: ["box"], failed: []), .pending)
        XCTAssertEqual(other.placement(readingMachines: false, reading: [], failed: ["box"]), .retry(["box"]))
        XCTAssertEqual(other.placement(readingMachines: false, reading: [], failed: [nil, "box", "other"]), .retry([nil, "box"]))
        XCTAssertEqual(other.placement(readingMachines: false, reading: [], failed: ["box"], retried: true), .unavailable)
        XCTAssertEqual(HerdrCoreLaunchTarget.gateway.placement(readingMachines: true, reading: [nil], failed: []), .ready)
        var topology = HerdrCoreTopology()
        topology.received(.init(value: nil), on: nil)
        XCTAssertEqual(target.placement(readingMachines: false, reading: ["box"], failed: []), .ready)
        let params = try XCTUnwrap(target.parameters(coreID: "G", topology: topology, store: snapshot([local]), machines: [:]))
        XCTAssertEqual(params.cwd, "/project")
        XCTAssertEqual(params.labels?["herdr.space"], "s")
        XCTAssertEqual(params.keep, true)
    }

    func testCapturedLaunchNeverFallsBackToGateway() throws {
        let source = try terminal("box/t7")
        let target = HerdrCoreLaunchTarget.terminal(try XCTUnwrap(
            HerdrCore.TerminalIdentity(coreID: "gateway", terminal: source, machineID: "original")))
        func params(_ target: HerdrCoreLaunchTarget, _ record: HerdrCore.Terminal?, id: String = "original") -> HerdrCore.RunParams? {
            target.parameters(coreID: "gateway", topology: .init(), store: snapshot([record].compactMap { $0 }),
                              machines: ["box": .init(id: id, name: "box", state: "connected", temporary: false)])
        }
        XCTAssertNil(params(target, nil))
        XCTAssertNil(params(target, try terminal("box/t7", state: "finished")))
        XCTAssertNil(params(target, try terminal("box/t7", created: 2)))
        XCTAssertNil(params(target, source, id: "replacement"))
        XCTAssertNil(params(.space("gone"), source))
        XCTAssertNil(params(.unavailable, source))
        XCTAssertEqual(params(target, source)?.on, "original")
        XCTAssertNil(try XCTUnwrap(params(.gateway, nil)).on)
    }

    func testRemoteLaunchRequiresBothCurrentAliasAndPermanentID() throws {
        let a = HerdrCore.Machine(id: "A", name: "box", state: "connected", temporary: false)
        let b = HerdrCore.Machine(id: "B", name: "other", state: "connected", temporary: false)
        let renamed = HerdrCore.MachinesResult(machines: [
            .init(id: "A", name: "old", state: "connected", temporary: false),
            .init(id: "B", name: "box", state: "connected", temporary: false),
        ])
        let source = try terminal("box/t1")
        let stale = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "gateway", terminal: source, machineID: a.id))
        var topology = HerdrCoreTopology()
        topology.documents["box"] = try document(space("s", tabs: [("tab", ["t1"])]))
        let store = snapshot([source])
        let current = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "gateway", terminal: source, machineID: b.id))
        for target in [HerdrCoreLaunchTarget.terminal(stale), .space("box/s", owner: stale.route)] {
            let route = try XCTUnwrap(target.route)
            XCTAssertTrue(route.matches(.init(machines: [a, b])))
            XCTAssertFalse(route.matches(renamed))
            XCTAssertNil(target.parameters(coreID: "gateway", topology: topology, store: store,
                                           machines: ["box": renamed.machines[1]]))
        }
        for target in [HerdrCoreLaunchTarget.terminal(current), .space("box/s", owner: current.route)] {
            XCTAssertTrue(try XCTUnwrap(target.route).matches(renamed))
            let params = target.parameters(coreID: "gateway", topology: topology, store: store,
                                           machines: ["box": renamed.machines[1]])
            XCTAssertEqual(params?.on, "B")
        }
        XCTAssertFalse(try XCTUnwrap(current.route).matches(.init(machines: [
            .init(id: "B", name: "box", state: "unreachable", temporary: false),
        ])))
    }

    func testSpaceOwnerAndForeignTerminalHaveIndependentLaunchTargets() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("s", tabs: [("t", ["box/t1", "t1"])]))
        topology.documents["box"] = try document(space("s", tabs: [("u", ["t2"])]))
        let foreign = try terminal("box/t1", cwd: "/remote")
        let list = [foreign, try terminal("t1", cwd: "/local"), try terminal("box/t2", cwd: "/remote2")]
        let store = snapshot(list)
        func params(_ target: HerdrCoreLaunchTarget) throws -> HerdrCore.RunParams {
            try XCTUnwrap(target.parameters(coreID: "gateway", topology: topology, store: store,
                machines: ["box": .init(id: "original", name: "box", state: "connected", temporary: false)]))
        }
        let header = try params(.space("s"))
        XCTAssertNil(header.on)
        XCTAssertEqual(header.cwd, "/local")
        XCTAssertEqual(header.labels?["herdr.space"], "s")
        XCTAssertEqual(header.keep, true)
        let tab = try params(.terminal(XCTUnwrap(HerdrCore.TerminalIdentity(
            coreID: "gateway", terminal: foreign, machineID: "original"))))
        XCTAssertEqual(tab.on, "original")
        XCTAssertEqual(tab.cwd, "/remote")
        XCTAssertNil(tab.labels)
        let remote = try params(.space("box/s", owner: .init(name: "box", id: "original")))
        XCTAssertEqual(remote.on, "original")
        XCTAssertEqual(remote.cwd, "/remote2")
        XCTAssertEqual(remote.labels?["herdr.space"], "s")
    }

    func testSpaceWithOnlyForeignPanesUsesOwnersFolder() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("s", tabs: [("tab", ["box/t1"])]))
        let only = try terminal("box/t1", cwd: "/other-machine")
        let params = try XCTUnwrap(HerdrCoreLaunchTarget.space("s").parameters(
            coreID: "gateway", topology: topology, store: snapshot([only]), machines: [:]))
        XCTAssertNil(params.on)
        XCTAssertEqual(params.cwd, "/srv")
        XCTAssertEqual(params.labels?["herdr.space"], "s")
    }

    func testLaunchFollowsDisplayedSpaceThroughFinishedParent() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(space("sp", tabs: [("tab", ["t1"])]))
        let child = try terminal("t3", cwd: "/repo", parent: "t2")
        let store = snapshot([try terminal("t1"), try terminal("t2", parent: "t1", state: "finished"), child])
        let target = HerdrCoreLaunchTarget.terminal(try XCTUnwrap(
            HerdrCore.TerminalIdentity(coreID: "gateway", terminal: child, machineID: nil)))
        for showFinished in [true, false] {
            let displayed = topology.outline(rows: store.rows(includeFinished: showFinished), includeBackground: false)
            XCTAssertEqual(displayed.space(of: child.address)?.id, showFinished ? "sp" : nil)
            let params = try XCTUnwrap(target.parameters(coreID: "gateway", topology: topology, store: store,
                                                         machines: [:], includeFinished: showFinished))
            XCTAssertEqual(params.labels?["herdr.space"], displayed.space(of: child.address)?.id)
            XCTAssertEqual(params.cwd, showFinished ? "/repo" : nil)
            XCTAssertEqual(params.keep, showFinished ? true : nil)
        }
    }

    func testOpenRemoteHelperLaunchInheritsSpaceFromHiddenAncestor() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document("")
        topology.documents["box"] = try document(space("sp", tabs: [("tab", ["t1"])]))
        let child = try terminal("box/t3", cwd: "/repo", parent: "t2")
        let store = snapshot([try terminal("box/t1"), try terminal("box/t2", parent: "t1"), child])
        let open: Set<String> = [child.address]
        let visible = store.rows(includeFinished: false, includeMachines: false, keeping: open)
        let displayed = topology.outline(rows: visible, includeBackground: false, keeping: open)
        XCTAssertEqual(displayed.addresses, [child.address])
        XCTAssertNil(displayed.space(of: child.address))

        let target = HerdrCoreLaunchTarget.terminal(try XCTUnwrap(
            HerdrCore.TerminalIdentity(coreID: "gateway", terminal: child, machineID: "A")))
        let params = try XCTUnwrap(target.parameters(coreID: "gateway", topology: topology, store: store,
            machines: ["box": .init(id: "A", name: "box", state: "connected", temporary: false)]))
        XCTAssertEqual(params.on, "A")
        XCTAssertEqual(params.cwd, "/repo")
        XCTAssertEqual(params.labels?["herdr.space"], "sp")
        XCTAssertEqual(params.keep, true)
    }

    func testANewTerminalJoinsItsSpaceOnItsMachine() throws {
        var topology = HerdrCoreTopology()
        topology.documents = [
            nil: try document(space("s1", tabs: [("t", ["t1"])])),
            "mars": try document(space("s1", tabs: [("t", ["t1"])])),
        ]
        let outline = topology.outline(rows: rows([try terminal("t1"), try terminal("mars/t1")]))
        func params(near address: String, cwd: String? = nil) throws -> HerdrCore.RunParams {
            var params = HerdrCore.RunParams(argv: nil, cwd: cwd)
            params.place(near: try terminal(address), in: outline.space(of: address))
            return params
        }

        let local = try params(near: "t1")
        XCTAssertNil(local.on)
        XCTAssertEqual(local.cwd, "/srv/app")
        XCTAssertEqual(local.labels, ["herdr.space": "s1", "herdr.seen": "0"])
        XCTAssertEqual(local.keep, true)

        let remote = try params(near: "mars/t1", cwd: "/srv/other")
        XCTAssertEqual(remote.on, "mars")
        XCTAssertEqual(remote.cwd, "/srv/other")
        XCTAssertEqual(remote.labels, ["herdr.space": "s1", "herdr.seen": "0"])

        // Outside every space only the machine carries over.
        let loose = try params(near: "mars/t9")
        XCTAssertEqual(loose.on, "mars")
        XCTAssertNil(loose.cwd)
        XCTAssertNil(loose.labels)
        XCTAssertNil(loose.keep)
    }

    func testOnlyTheTabItselfTakesTheTabName() throws {
        var topology = HerdrCoreTopology()
        topology.documents[nil] = try document(
            #"{"id":"sp1","tabs":[{"id":"tb1","name":"server","root":{"id":"p","type":"block","content":{"terminal":"t1"}}}]}"#)
        let outline = topology.outline(rows: rows([try terminal("t1"), try terminal("t2", parent: "t1", created: 2)]))
        XCTAssertEqual(outline.tabName(of: "t1"), "server")
        XCTAssertNil(outline.tabName(of: "t2"))
    }
}

final class HerdrCoreChannelTests: XCTestCase {

    private func open(
        _ pipe: FakeCorePipe,
        trailing: Data = Data(),
        onClosed: @escaping @Sendable (Error?) -> Void = { _ in }
    ) async throws -> HerdrCoreChannel {
        let channel = HerdrCoreChannel(pipe: pipe, onClosed: onClosed)
        async let hello = channel.open()
        try await pipe.waitForWritten(1)
        await pipe.feed(Data("Last login: today\n".utf8) + Data((helloReply + "\n").utf8) + trailing)
        let result = try await hello
        XCTAssertEqual(result.core.name, "box")
        return channel
    }

    func testVerifyRunReplyRejectsReassignedAliasAndReusedAddress() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let json = terminalJSON("host/t1", created: 12)
        let record = try HerdrCore.decoder.decode(HerdrCore.Terminal.self, from: Data(json.utf8))
        let target = try XCTUnwrap(HerdrCore.TerminalIdentity(coreID: "c1", terminal: record, machineID: "A"))
        for aliasID in ["B", "A"] {
            let before = await pipe.written.count
            async let check = channel.verifiedTerminal(target)
            let getID = try await requestID(pipe, after: before)
            let written = await pipe.written
            var frames = HerdrCoreWire.FrameDecoder()
            frames.append(written.dropFirst(before))
            let request = try XCTUnwrap(frames.next())
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.payload) as? [String: Any])
            XCTAssertEqual(body["method"] as? String, "terminal.get")
            XCTAssertEqual((body["params"] as? [String: String])?["terminal"], "A/t1")
            await pipe.feed(answer(getID, result: json))
            let listID = try await requestID(pipe, after: written.count)
            await pipe.feed(answer(listID, result: #"{"machines":[{"name":"host","id":"\#(aliasID)","state":"connected"}]}"#))
            let verified = try await check
            XCTAssertEqual(verified, aliasID == "A" ? record : nil)
        }
        let offset = await pipe.written.count
        async let replaced = channel.verifiedTerminal(target)
        let getID = try await requestID(pipe, after: offset)
        await pipe.feed(answer(getID, result: terminalJSON("host/t1", created: 13)))
        let verified = try await replaced
        XCTAssertNil(verified)
        await channel.close()
    }

    func testHelloRequestsFramedModeAndSkipsBanner() async throws {
        let pipe = FakeCorePipe()
        _ = try await open(pipe)
        let line = await String(decoding: pipe.written, as: UTF8.self)
        XCTAssertTrue(line.hasSuffix("\n"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        XCTAssertEqual(object["method"] as? String, "hello")
        let params = try XCTUnwrap(object["params"] as? [String: Any])
        XCTAssertEqual(params["framed"] as? Bool, true)
        XCTAssertEqual(params["generation"] as? Int, 1)
    }

    func testMissingBinaryIsReported() async throws {
        let pipe = FakeCorePipe()
        let channel = HerdrCoreChannel(pipe: pipe, onClosed: { _ in })
        async let hello = channel.open()
        try await pipe.waitForWritten(1)
        await pipe.feed(Data("\(HerdrCoreWire.missingMarker)\n".utf8))
        do {
            _ = try await hello
            XCTFail("expected missing")
        } catch HerdrCoreError.missing {}
    }

    func testRequestsAreFramedAndRepliesMatched() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let helloBytes = await pipe.written.count
        async let reply = channel.request("terminal.list", HerdrCore.ListParams(), as: HerdrCore.ListResult.self)
        try await pipe.waitForWritten(helloBytes + HerdrCoreWire.headerSize)
        var decoder = HerdrCoreWire.FrameDecoder()
        await decoder.append(pipe.written.dropFirst(helloBytes))
        let frame = try XCTUnwrap(decoder.next())
        XCTAssertEqual(frame.channel, 0)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
        let id = try XCTUnwrap(request["id"] as? Int)
        let json = #"{"jsonrpc":"2.0","id":\#(id),"result":{"terminals":[\#(terminalJSON("t1"))],"hidden_finished":0,"machines":[]}}"#
        await pipe.feed(HerdrCoreWire.rpc(Data(json.utf8)))
        let result = try await reply
        XCTAssertEqual(result.terminals.map(\.address), ["t1"])
    }

    func testRemoteErrorCarriesKind() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let helloBytes = await pipe.written.count
        async let reply = channel.request("terminal.attach", HerdrCore.AttachParams(terminal: "t9", cols: 80, rows: 24))
        try await pipe.waitForWritten(helloBytes + HerdrCoreWire.headerSize)
        let json = #"{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"no terminal t9","data":{"kind":"not_found","hint":"hc ls"}}}"#
        await pipe.feed(HerdrCoreWire.rpc(Data(json.utf8)))
        do {
            _ = try await reply
            XCTFail("expected an error")
        } catch let error as HerdrCoreError {
            XCTAssertEqual(error.kind, "not_found")
        }
    }

    /// An attach that answers after its timeout still opened a viewer; the
    /// channel closes it rather than leaving it on the core.
    func testLateAttachSuccessIsClosed() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let helloBytes = await pipe.written.count
        do {
            try await channel.request("terminal.attach", HerdrCore.AttachParams(terminal: "t1", cols: 80, rows: 24),
                                      timeout: .milliseconds(10))
            XCTFail("expected a timeout")
        } catch HerdrCoreError.timedOut {}
        let late = #"{"jsonrpc":"2.0","id":2,"result":{"channel":9,"terminal":\#(terminalJSON("t1")),"resize_notifications":false,"automatic_input":true}}"#
        await pipe.feed(HerdrCoreWire.rpc(Data(late.utf8)))
        var closed = false
        for _ in 0..<200 where !closed {
            var decoder = HerdrCoreWire.FrameDecoder()
            await decoder.append(pipe.written.dropFirst(helloBytes))
            while let frame = try decoder.next() {
                if frame.channel == 9, frame.knownKind == .close { closed = true }
            }
            if !closed { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertTrue(closed)
    }

    /// The id of the first channel-0 request written after `offset`.
    private func requestID(_ pipe: FakeCorePipe, after offset: Int) async throws -> Int {
        try await requestIDs(pipe, after: offset, count: 1)[0]
    }

    /// The ids of the first `count` channel-0 requests written after
    /// `offset`. Other frames (CLOSE, CREDIT) can be written first, so this
    /// waits past them.
    private func requestIDs(_ pipe: FakeCorePipe, after offset: Int, count: Int) async throws -> [Int] {
        var needed = offset + HerdrCoreWire.headerSize
        while true {
            try await pipe.waitForWritten(needed)
            let written = await pipe.written
            var decoder = HerdrCoreWire.FrameDecoder()
            decoder.append(written.dropFirst(offset))
            var ids: [Int] = []
            while ids.count < count, let frame = try decoder.next() {
                guard frame.channel == HerdrCoreWire.rpcChannel else { continue }
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: frame.payload) as? [String: Any])
                ids.append(try XCTUnwrap(object["id"] as? Int))
            }
            if ids.count == count { return ids }
            needed = written.count + 1
        }
    }

    private func answer(_ id: Int, result: String) -> Data {
        HerdrCoreWire.rpc(Data(#"{"jsonrpc":"2.0","id":\#(id),"result":\#(result)}"#.utf8))
    }

    /// Feeds `trailing` ahead of a round trip's reply: once that returns,
    /// the reader has dispatched `trailing`.
    private func sync(_ channel: HerdrCoreChannel, _ pipe: FakeCorePipe, trailing: Data = Data()) async throws {
        let before = await pipe.written.count
        async let reply = channel.request("terminal.list", HerdrCore.ListParams())
        let id = try await requestID(pipe, after: before)
        await pipe.feed(trailing + answer(id, result: "{}"))
        _ = try await reply
    }

    /// Sends `terminal.attach` and answers it with `result`, between
    /// `leading` and `trailing` in one read. Returns once all are dispatched.
    private func call(
        _ channel: HerdrCoreChannel, _ pipe: FakeCorePipe, result: String,
        leading: Data = Data(), trailing: Data = Data()
    ) async throws {
        let before = await pipe.written.count
        async let reply = channel.request("terminal.attach", HerdrCore.AttachParams(terminal: "t1", cols: 80, rows: 24))
        let id = try await requestID(pipe, after: before)
        await pipe.feed(leading + answer(id, result: result) + trailing)
        _ = try await reply
        try await sync(channel, pipe)
    }

    /// Waits for this side to send a frame matching `predicate`.
    private func sentFrame(
        _ pipe: FakeCorePipe, attempts: Int = 200, where predicate: (HerdrCoreWire.Frame) -> Bool
    ) async throws -> HerdrCoreWire.Frame? {
        for attempt in 0..<attempts {
            let written = await pipe.written
            let helloRequestBytes = try XCTUnwrap(written.firstIndex(of: 0x0A)) + 1
            var decoder = HerdrCoreWire.FrameDecoder()
            decoder.append(written[(written.startIndex + helloRequestBytes)...])
            while let frame = try decoder.next() {
                if predicate(frame) { return frame }
            }
            if attempt + 1 < attempts { try await Task.sleep(for: .milliseconds(10)) }
        }
        return nil
    }

    private func register(_ channel: HerdrCoreChannel, _ stream: UInt32) async -> (data: OSAllocatedUnfairLockBox, closes: OSAllocatedUnfairLockBox) {
        let received = OSAllocatedUnfairLockBox()
        let closes = OSAllocatedUnfairLockBox()
        await channel.register(channel: stream, handler: HerdrCoreStreamHandler(
            onData: { received.append($0) },
            onClose: { _ in closes.append(Data([1])) }
        ))
        return (received, closes)
    }

    /// Stream bytes that follow the attach reply but arrive before the
    /// caller registers are replayed on registration and credited back.
    func testEarlyStreamBytesReplayAndEarnCredit() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let paint = HerdrCoreWire.encode(channel: 5, kind: .data, payload: Data("\u{18}hello".utf8))
        try await call(channel, pipe, result: #"{"channel":5}"#, trailing: paint)
        let stream = await register(channel, 5)
        XCTAssertEqual(stream.data.value, Data("\u{18}hello".utf8))
        let credit = try await sentFrame(pipe) { $0.knownKind == .credit && $0.channel == 5 }
        XCTAssertEqual(HerdrCoreWire.creditBytes(try XCTUnwrap(credit).payload), 6)
    }

    /// Event streams open unpaused, so events can beat the subscribe reply;
    /// they are kept for the channel the reply then names.
    func testEventsBeforeSubscribeReplyAreKept() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let before = await pipe.written.count
        async let reply = channel.request("events.subscribe", HerdrCore.SubscribeParams())
        let id = try await requestID(pipe, after: before)
        let event = HerdrCoreWire.encode(channel: 9, kind: .data, payload: Data("{\"seq\":2}\n".utf8))
        await pipe.feed(event + answer(id, result: #"{"seq":1,"terminals":[],"channel":9}"#))
        _ = try await reply
        try await sync(channel, pipe)
        let stream = await register(channel, 9)
        XCTAssertEqual(stream.data.value, Data("{\"seq\":2}\n".utf8))
    }

    /// Frames on a channel no reply named are not kept for a later claim,
    /// whether or not a stream request was in flight when they came.
    func testFramesOnUnnamedChannelAreDropped() async throws {
        let pipe = FakeCorePipe()
        let idle = HerdrCoreWire.encode(channel: 7, kind: .data, payload: Data("x".utf8))
        let channel = try await open(pipe, trailing: idle)
        let inFlight = HerdrCoreWire.encode(channel: 7, kind: .data, payload: Data("y".utf8))
        try await call(channel, pipe, result: #"{"channel":5}"#, leading: inFlight)
        let stream = await register(channel, 7)
        XCTAssertEqual(stream.data.value, Data())
    }

    /// Empty frames that cannot merge count against the unclaimed buffer: a
    /// flood ends the connection, and a later claim learns it closed.
    func testEmptyFrameFloodClosesConnection() async throws {
        let pipe = FakeCorePipe()
        let closedForLimit = expectation(description: "connection closed for the buffer limit")
        let channel = try await open(pipe, onClosed: { error in
            if error?.localizedDescription.contains("buffer limit") == true { closedForLimit.fulfill() }
        })
        let empty = HerdrCoreWire.encode(channel: 5, kind: .resize)
        var flood = Data(capacity: empty.count * (HerdrCoreChannel.unclaimedFramesPerStream + 1))
        for _ in 0...HerdrCoreChannel.unclaimedFramesPerStream { flood.append(empty) }
        let before = await pipe.written.count
        async let reply = channel.request("terminal.attach", HerdrCore.AttachParams(terminal: "t1", cols: 80, rows: 24))
        let id = try await requestID(pipe, after: before)
        await pipe.feed(answer(id, result: #"{"channel":5}"#) + flood)
        _ = try await reply
        await fulfillment(of: [closedForLimit], timeout: 5)
        let stream = await register(channel, 5)
        XCTAssertEqual(stream.closes.value.count, 1)
        XCTAssertEqual(stream.data.value, Data())
    }

    /// A reconnect reattaches every tab at once: each first paint fills its
    /// credit window before anyone registers, past any one fixed budget.
    func testReattachBurstFitsBeforeRegistration() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let count = 24
        let before = await pipe.written.count
        let attaches = (0..<count).map { index in
            Task {
                try await channel.request("terminal.attach", HerdrCore.AttachParams(terminal: "t\(index)", cols: 80, rows: 24))
            }
        }
        let ids = try await requestIDs(pipe, after: before, count: count)
        let window = 256 * 1024
        var replies = Data()
        for (index, id) in ids.enumerated() {
            let stream = UInt32(100 + index)
            replies.append(answer(id, result: #"{"channel":\#(stream)}"#))
            replies.append(HerdrCoreWire.encode(channel: stream, kind: .data, payload: Data(repeating: 0x61, count: window)))
        }
        await pipe.feed(replies)
        for attach in attaches { _ = try await attach.value }
        try await sync(channel, pipe)
        for index in 0..<count {
            let stream = await register(channel, UInt32(100 + index))
            XCTAssertEqual(stream.data.value.count, window)
            XCTAssertEqual(stream.closes.value.count, 0)
        }
    }

    /// Output a byte at a time arrives as many small DATA frames inside one
    /// credit window; they merge instead of running into the frame limit.
    func testByteAtATimeOutputFitsBeforeRegistration() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let count = HerdrCoreChannel.unclaimedFramesPerStream * 3
        var output = Data()
        for index in 0..<count {
            output.append(HerdrCoreWire.encode(channel: 5, kind: .data, payload: Data([UInt8(0x61 + index % 26)])))
        }
        try await call(channel, pipe, result: #"{"channel":5}"#, trailing: output)
        let stream = await register(channel, 5)
        XCTAssertEqual(stream.data.value, Data((0..<count).map { UInt8(0x61 + $0 % 26) }))
        XCTAssertEqual(stream.closes.value.count, 0)
    }

    /// A CLOSE that came before the claim is replayed once; the connection
    /// ending later does not report it again.
    func testEarlyCloseIsReportedOnce() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let close = HerdrCoreWire.encode(channel: 5, kind: .close, payload: Data(#"{"reason":"exited"}"#.utf8))
        try await call(channel, pipe, result: #"{"channel":5}"#, trailing: close)
        let stream = await register(channel, 5)
        XCTAssertEqual(stream.closes.value.count, 1)
        await channel.close()
        XCTAssertEqual(stream.closes.value.count, 1)
    }

    /// An attach reply the caller cannot decode closes the channel it
    /// claimed, since the caller never learns it.
    func testUndecodableAttachReplyClosesItsChannel() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        let before = await pipe.written.count
        async let reply = channel.request(
            "terminal.attach", HerdrCore.AttachParams(terminal: "t1", cols: 80, rows: 24), as: HerdrCore.AttachResult.self
        )
        let id = try await requestID(pipe, after: before)
        await pipe.feed(answer(id, result: #"{"channel":5}"#))
        do {
            _ = try await reply
            XCTFail("expected a decode failure")
        } catch HerdrCoreError.malformed {}
        let close = try await sentFrame(pipe) { $0.knownKind == .close && $0.channel == 5 }
        XCTAssertNotNil(close)
    }

    /// A second reply naming a channel another attach already claimed fails,
    /// even when it decodes, and leaves that stream with its owner.
    func testSecondReplyForAClaimedChannelIsRefused() async throws {
        let pipe = FakeCorePipe()
        let channel = try await open(pipe)
        var before = await pipe.written.count
        async let first = channel.request(
            "terminal.attach", HerdrCore.AttachParams(terminal: "t1", cols: 80, rows: 24), as: HerdrCore.AttachResult.self
        )
        let firstID = try await requestID(pipe, after: before)
        before = await pipe.written.count
        async let second = channel.request(
            "terminal.attach", HerdrCore.AttachParams(terminal: "t2", cols: 80, rows: 24), as: HerdrCore.AttachResult.self
        )
        let secondID = try await requestID(pipe, after: before)
        await pipe.feed(answer(firstID, result: #"{"channel":5,"terminal":\#(terminalJSON("t1"))}"#))
        let attached = try await first
        XCTAssertEqual(attached.channel, 5)
        await pipe.feed(answer(secondID, result: #"{"channel":5,"terminal":\#(terminalJSON("t2"))}"#))
        do {
            _ = try await second
            XCTFail("expected the claim to be refused")
        } catch HerdrCoreError.malformed {}
        // Writes are FIFO: once the sync request is out, any CLOSE is too.
        let paint = HerdrCoreWire.encode(channel: 5, kind: .data, payload: Data("ok".utf8))
        try await sync(channel, pipe, trailing: paint)
        let close = try await sentFrame(pipe, attempts: 1) { $0.knownKind == .close && $0.channel == 5 }
        XCTAssertNil(close)
        let stream = await register(channel, 5)
        XCTAssertEqual(stream.data.value, Data("ok".utf8))
    }
}

private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}
