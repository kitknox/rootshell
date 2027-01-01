#if !targetEnvironment(macCatalyst)
import Darwin
import Foundation
import XCTest
import ios_system
import os
@testable import rootshell

// The registry is process-wide. Give the probe its own name so the real
// commands remain available to every other test in the bundle.
private nonisolated enum TransportProbe {
    static let started = DispatchSemaphore(value: 0)
    static let resume = DispatchSemaphore(value: 0)
    static let observedEOF = DispatchSemaphore(value: 0)

    static func register(in root: URL) throws {
        let url = root.appending(path: "probe.plist")
        let commands = ["transport-probe": ["MAIN", "transport_probe", "", "no"]]
        try PropertyListEncoder().encode(commands).write(to: url)
        if let error = addCommandList(url.path) { throw error }
        registerCommandFunction("transport-probe") { argc, argv in
            guard argc == 2, let argument = argv?[1] else { return 2 }
            return TransportProbe.run(String(cString: argument))
        }
    }

    static func run(_ mode: String) -> Int32 {
        switch mode {
        case "terminal":
            return ios_isatty(0) == 1 && ios_isatty(1) == 0 ? 0 : 1
        case "raw":
            var byte: UInt8 = 0
            return read(fileno(ios_stdin()), &byte, 1) == 1 && byte == 0x04 ? 0 : 1
        case "stall":
            started.signal()
            while !ios_sessionCancelRequested() { usleep(1000) }
            return 130
        case "producer":
            while !ios_sessionCancelRequested() {
                if fputs("producer output\n", ios_stdout()) < 0 { break }
            }
            return 130
        case "interactive", "eof":
            started.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { return 2 }
            // Bypass the cancellation-aware wrappers so only Ctrl-C or pipe
            // EOF can finish the read. Check the byte order after the paste.
            var buffer = [UInt8](repeating: 0, count: 8192)
            var interrupted = false
            while true {
                let count = read(fileno(ios_stdin()), &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { return 3 }
                if count == 0 {
                    guard mode == "eof" else { return 4 }
                    observedEOF.signal()
                    return 0
                }
                for byte in buffer.prefix(count) {
                    if interrupted { return byte == 0x42 ? 0 : 5 }
                    if mode == "interactive" && byte == 0x03 {
                        interrupted = true
                    } else if byte != 0x41 {
                        return 6
                    }
                }
            }
        default:
            return 2
        }
    }
}

@MainActor
final class IOSNativeShellTransportTests: XCTestCase {
    private let payload = Data([0, 65, 10, 66, 13, 10, 27, 91, 72, 255, 10])
    private let paste = Data(repeating: 0x41, count: 4 * 1024 * 1024)
    private let script = #"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#

    private func withSession(_ body: (LocalShellSession, URL) async throws -> Void) async throws {
        let root = URL.documentsDirectory.appending(path: "transport-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try TransportProbe.register(in: root)
        let host = LocalShellSession(pty: TerminalPTY())
        host.sessionMode = .scriptRunning
        IOSSystemCommand.configureNoninteractiveSession(host.sessionID, workingDirectory: root.path)
        ios_releaseCurrentSession()
        defer {
            // Queue teardown behind the worker, even if an assertion times out.
            host.commandQueue.async {
                let key = IOSSystemSessionKey.key(for: host.sessionID)
                ios_switchSession(key)
                ios_settty(nil)
                ios_closeSession(key)
                IOSSystemSessionKey.release(host.sessionID)
            }
        }
        try await body(host, root)
    }

    private func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw ShellError.ioError(message) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func execute(_ host: LocalShellSession, status: Int32,
                         command: @escaping @Sendable () throws -> Int32,
                         input: () async throws -> Void = {}) async throws {
        let result = OSAllocatedUnfairLock<Int32?>(initialState: nil)
        host.commandQueue.async {
            let code: Int32
            do {
                code = try command()
            } catch ShellError.cancelled {
                code = 130
            } catch {
                XCTFail("Unexpected shell error \(error)")
                code = -1
            }
            ios_releaseCurrentSession()
            result.withLock { $0 = code }
        }
        do {
            try await input()
            try await waitUntil("Command did not finish") { result.withLock { $0 != nil } }
        } catch {
            host.scriptCancellationToken.cancel()
            host.pidLock.withLock {
                if let handle = host.currentCommand { ios_command_kill(handle) }
            }
            throw error
        }
        XCTAssertEqual(result.withLock { $0 }, status)
        XCTAssertEqual(host.stdinLock.withLock { host.commandStdinWriteFd }, -1)
    }

    private func run(_ script: String, input: Data? = nil, status: Int32 = 0, foreground: Bool = true,
                     cancel: Bool = false, finish: Bool = true, interactive: Bool = false,
                     cooked: Data? = nil, chunkSize: Int? = nil, source: Data? = nil,
                     verify: (LocalShellSession, URL, Data) throws -> Void = { _, _, _ in }) async throws {
        try await withSession { host, root in
            try source?.write(to: root.appending(path: "source"))
            let output = OSAllocatedUnfairLock(initialState: Data())
            host.onOutputData = { chunk in output.withLock { $0.append(chunk) } }
            let environment = ShellEnvironment(sessionID: host.sessionID, allowProcessEnvWrites: false)
            environment.setVariable("FIXTURE", value: root.path)
            let engine: ShellInterpreter
            if foreground {
                engine = host.makeTerminalInterpreter(environment: environment)
            } else {
                engine = ShellInterpreter(
                    environment: environment, cancellationToken: host.scriptCancellationToken,
                    executeExternal: { _ in XCTFail("Headless command used the terminal"); return 127 },
                    streamExternal: { host.streamExternalCommand($0, inputProvider: $1, stdoutReaderClosed: $2, outputSink: $3) },
                    writeOutput: { host.outputBatcher.enqueue($0) }, readLine: { _, _ in nil }
                )
            }
            let ast = try ShellParser(tokenizer: ShellTokenizer(source: script)).parse()
            try await execute(host, status: status, command: { try engine.execute(ast) }) {
                guard input != nil || cancel else { return }
                try await waitUntil("Missing foreground input pipe") {
                    host.stdinLock.withLock { host.commandStdinWriteFd >= 0 }
                }
                if cancel {
                    try await waitUntil("Missing command handle") { host.pidLock.withLock { host.currentCommand != nil } }
                    host.handleScriptInput(Data([0x03]))
                    return
                }
                guard let input else { return }
                if interactive {
                    host.interactiveLock.withLock { host.isCurrentCommandInteractive = true }
                    host.fullScreenLock.withLock { host.isFullScreenCommand = true }
                }
                if let cooked {
                    host.stdinLock.withLock {
                        host.cookedStdinActive = true
                        host.cookedLineBuffer = cooked
                    }
                }
                if let chunkSize {
                    for offset in stride(from: input.startIndex, to: input.endIndex, by: chunkSize) {
                        host.handleScriptInput(input[offset..<min(offset + chunkSize, input.endIndex)])
                    }
                } else {
                    host.handleScriptInput(input)
                }
                if finish { host.handleScriptInput(Data([0x04])) }
                if finish || !interactive {
                    let fd = open("/dev/null", O_RDONLY)
                    guard fd >= 0 else { return XCTFail("Cannot open descriptor probe") }
                    defer { close(fd) }
                    host.handleScriptInput(Data([0x04]))
                    XCTAssertGreaterThanOrEqual(fcntl(fd, F_GETFD), 0)
                }
            }
            await withCheckedContinuation { done in
                host.outputBatcher.flush { done.resume() }
            }
            try verify(host, root, output.withLock { $0 })
        }
    }

    func testRepeatedShortGitPagerOutput() async throws {
        try await withSession { host, root in
            let content = "commit\n\n~\n"
            try Data(content.utf8).write(to: root.appending(path: "source"))
            let output = OSAllocatedUnfairLock(initialState: Data())
            host.onOutputData = { chunk in output.withLock { $0.append(chunk) } }
            // Exercise both the streaming and buffered Git paths in one process.
            for command in ["cat source | git-pager", "git-pager source", "cat source | git-pager"] {
                try await execute(host, status: 0, command: {
                    host.runExternalCommand(command)
                    return 0
                })
                await withCheckedContinuation { done in
                    host.outputBatcher.flush { done.resume() }
                }
                let text = output.withLock { bytes in
                    defer { bytes.removeAll() }
                    return String(decoding: bytes, as: UTF8.self)
                }
                XCTAssertEqual(text.replacingOccurrences(of: "\u{1b}[m", with: ""), "commit\r\n\r\n~\r\n")
            }
        }
    }

    func testBinaryInputAndNestedRedirections() async throws {
        for command in [#"cat > "$FIXTURE/inner""#, #"cat 2>&1 > "$FIXTURE/inner""#] {
            try await run("eval '\(command)' > \"$FIXTURE/outer\"", input: payload) { _, root, _ in
                XCTAssertEqual(try Data(contentsOf: root.appending(path: "inner")), payload)
                XCTAssertTrue(try Data(contentsOf: root.appending(path: "outer")).isEmpty)
            }
        }
        try await run(#"eval 'cat' > "$FIXTURE/outer""#, input: payload) { _, root, output in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "outer")), payload)
            XCTAssertTrue(output.isEmpty)
        }
        try await run(#"eval 'head -c 1' > "$FIXTURE/outer""#, input: payload) { _, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "outer")), payload.prefix(1))
        }
    }

    func testOrderedChunksAndEOF() async throws {
        let ordered = Data((0..<16).flatMap { [UInt8](repeating: UInt8(65 + $0), count: 65536) })
        try await run(script, input: ordered, chunkSize: 65536) { _, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "inner")), ordered)
        }
        try await run(script, input: Data()) { _, root, _ in
            XCTAssertTrue(try Data(contentsOf: root.appending(path: "inner")).isEmpty)
        }
        try await run(script, input: payload + Data([0x04, 0x78]), finish: false) { _, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "inner")), payload)
        }
    }

    func testCookedAndRawCtrlD() async throws {
        let pending = Data("pending line".utf8)
        try await run(script, input: Data(), interactive: true, cooked: pending) { host, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "inner")), pending)
            XCTAssertTrue(host.stdinLock.withLock { !host.cookedStdinActive && host.cookedLineBuffer.isEmpty })
        }
        try await run(#"eval 'transport-probe raw' > "$FIXTURE/outer""#, input: Data([0x04]),
                      finish: false, interactive: true)
    }

    func testInputSourcesAndTerminalDetection() async throws {
        try await run(#"eval 'cat' > "$FIXTURE/outer""#, foreground: false) { _, root, _ in
            XCTAssertTrue(try Data(contentsOf: root.appending(path: "outer")).isEmpty)
        }
        let source = Data("file input\n".utf8)
        try await run(#"eval 'cat' < "$FIXTURE/source" > "$FIXTURE/outer""#, source: source) { _, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "outer")), source)
        }
        try await run(#"eval 'transport-probe terminal' > "$FIXTURE/outer""#)
        try await run(#"printf 'pipe\n' | eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#) { _, root, _ in
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "inner")), Data("pipe\n".utf8))
        }
    }

    func testStderrDestination() async throws {
        try await run(#"eval 'cat "$FIXTURE/missing-file" 2>&1 > "$FIXTURE/inner"' > "$FIXTURE/outer""#, status: 1) {
            _, root, output in
            XCTAssertTrue(try String(contentsOf: root.appending(path: "outer"), encoding: .utf8).contains("missing-file"))
            XCTAssertTrue(output.isEmpty)
        }
    }

    func testCancellationAndRejectedSink() async throws {
        try await run(script, status: 130, cancel: true)
        try await withSession { host, _ in
            try await execute(host, status: 130, command: {
                host.runScriptExternalCommand("transport-probe producer", stdoutSink: { _ in false })
            })
        }
    }

    func testReadPromptEOF() {
        let host = LocalShellSession(pty: TerminalPTY())
        host.sessionMode = .scriptReadPrompt
        var calls = 0
        host.readLineContinuation = { line in
            calls += 1
            XCTAssertNil(line)
        }
        host.handleScriptInput(Data([0x04]))
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(host.scriptCancellationToken.isCancelled)
    }

    private func waitForReader(_ host: LocalShellSession) async throws {
        try await waitUntil("Reader did not start") { TransportProbe.started.wait(timeout: .now()) == .success }
        try await waitUntil("Command not registered") { host.pidLock.withLock { host.currentCommand != nil } }
    }

    func testPasteDoesNotBlockOrLeakIntoNextCommand() async throws {
        try await withSession { host, root in
            try await execute(host, status: 130, command: {
                host.runScriptExternalCommand("transport-probe stall", stdoutSink: { _ in true })
            }) {
                try await waitForReader(host)
                // A regression could park the main thread inside handleScriptInput.
                let finished = CancellationToken()
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) {
                    host.pidLock.withLock {
                        if !finished.isCancelled, let handle = host.currentCommand { ios_command_kill(handle) }
                    }
                }
                let start = ContinuousClock.now
                host.handleScriptInput(paste)
                let elapsed = start.duration(to: .now)
                finished.cancel()
                XCTAssertLessThan(elapsed, .milliseconds(300))
                let flags = host.stdinLock.withLock { fcntl(host.commandStdinWriteFd, F_GETFL) }
                XCTAssertGreaterThanOrEqual(flags, 0)
                XCTAssertNotEqual(flags & O_NONBLOCK, 0)
                host.handleScriptInput(Data([0x03]))
            }
            host.scriptCancellationToken.reset()
            let file = root.appending(path: "fresh")
            try await execute(host, status: 0, command: {
                host.runScriptExternalCommand("cat > '\(file.path)'", stdoutSink: { _ in true })
            }) {
                try await waitUntil("Missing replacement pipe") {
                    host.stdinLock.withLock { host.commandStdinWriteFd >= 0 }
                }
                host.handleScriptInput(Data("fresh input\n".utf8))
                host.handleScriptInput(Data([0x04]))
            }
            XCTAssertEqual(try Data(contentsOf: file), Data("fresh input\n".utf8))
        }
    }

    func testInterruptWithFullPipe() async throws {
        for interactive in [true, false] {
            try await withSession { host, _ in
                let command = interactive ? "transport-probe interactive" : "transport-probe eof"
                try await execute(host, status: interactive ? 0 : 130, command: {
                    host.runScriptExternalCommand(command, stdoutSink: { _ in true })
                }) {
                    try await waitForReader(host)
                    defer { TransportProbe.resume.signal() }
                    host.interactiveLock.withLock { host.isCurrentCommandInteractive = interactive }
                    host.handleScriptInput(paste)
                    try await waitUntil("Input pipe never filled") {
                        var item = pollfd(fd: host.stdinLock.withLock { host.commandStdinWriteFd },
                                          events: Int16(POLLOUT), revents: 0)
                        return item.fd >= 0 && poll(&item, 1, 0) == 0
                    }
                    host.handleScriptInput(Data([0x03]))
                    XCTAssertEqual(host.stdinLock.withLock { host.commandStdinWriteFd >= 0 }, interactive)
                    if interactive { host.handleScriptInput(Data([0x42])) }
                }
                if !interactive {
                    XCTAssertEqual(TransportProbe.observedEOF.wait(timeout: .now()), .success)
                }
            }
        }
    }
}
#endif
