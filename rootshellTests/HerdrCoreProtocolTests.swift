import Foundation
import XCTest

/// In-memory `hc connect` peer: the test feeds bytes the core would send and
/// reads back everything the client wrote.
private actor FakeCorePipe: AsyncBytePipe {
    private var inbound: [Data] = []
    private var readers: [CheckedContinuation<Data?, Error>] = []
    private var closed = false
    private(set) var written = Data()
    private var writeWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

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

    /// Waits until at least `count` bytes were written.
    func waitForWritten(_ count: Int) async {
        if written.count >= count { return }
        await withCheckedContinuation { writeWaiters.append((count, $0)) }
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
        store.apply(try event(16, "foreground", terminal: "t1", data: "null"))
        XCTAssertNil(store.terminals["t1"]?.foreground)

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

final class HerdrCoreChannelTests: XCTestCase {

    private func open(_ pipe: FakeCorePipe, trailing: Data = Data()) async throws -> HerdrCoreChannel {
        let channel = HerdrCoreChannel(pipe: pipe, onClosed: { _ in })
        async let hello = channel.open()
        await pipe.waitForWritten(1)
        await pipe.feed(Data("Last login: today\n".utf8) + Data((helloReply + "\n").utf8) + trailing)
        let result = try await hello
        XCTAssertEqual(result.core.name, "box")
        return channel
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
        await pipe.waitForWritten(1)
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
        await pipe.waitForWritten(helloBytes + HerdrCoreWire.headerSize)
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
        await pipe.waitForWritten(helloBytes + HerdrCoreWire.headerSize)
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

    /// Stream bytes that arrive before the attach caller registers are
    /// replayed on registration, and consumed bytes are credited back.
    func testEarlyStreamBytesReplayAndEarnCredit() async throws {
        let pipe = FakeCorePipe()
        let paint = HerdrCoreWire.encode(channel: 5, kind: .data, payload: Data("\u{18}hello".utf8))
        let channel = try await open(pipe, trailing: paint)
        let received = OSAllocatedUnfairLockBox()
        await channel.register(channel: 5, handler: HerdrCoreStreamHandler(
            onData: { received.append($0) },
            onClose: { _ in }
        ))
        XCTAssertEqual(received.value, Data("\u{18}hello".utf8))
        let sent = await pipe.written
        let helloRequestBytes = try XCTUnwrap(sent.firstIndex(of: 0x0A)) + 1
        await pipe.waitForWritten(helloRequestBytes + HerdrCoreWire.headerSize + 4)
        var decoder = HerdrCoreWire.FrameDecoder()
        let written = await pipe.written
        let afterHello = written.startIndex + helloRequestBytes
        decoder.append(written[afterHello...])
        let credit = try XCTUnwrap(decoder.next())
        XCTAssertEqual(credit.knownKind, .credit)
        XCTAssertEqual(credit.channel, 5)
        XCTAssertEqual(HerdrCoreWire.creditBytes(credit.payload), 6)
    }
}

private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}
