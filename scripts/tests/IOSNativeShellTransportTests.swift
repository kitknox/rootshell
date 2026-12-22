import Foundation
import OSLog

// UI state only. The driver appends the production keyboard handler, command
// runner, pipe monitors and newline normalizer before compiling this fixture.
nonisolated final class LocalShellSession: @unchecked Sendable {
    static let logger = Logger(subsystem: "test", category: "transport")
    let sessionID = UUID()
    let scriptCancellationToken = CancellationToken()
    let nativeCommands = IOSSystemCommand()
    let stdinLock = UnfairLock(), pidLock = UnfairLock()
    let outputNormalizationLock = UnfairLock(), interactiveLock = UnfairLock(), fullScreenLock = UnfairLock()
    var shouldNormalizeOutput = true, isCurrentCommandInteractive = false, isFullScreenCommand = false
    var cookedStdinActive = false, cookedLineBuffer = Data()
    enum InputMode { case lineEditor, commandStdin }
    var inputMode = InputMode.lineEditor
    var commandStdinWriteFd: Int32 = -1
    var scriptInputWriter: ScriptInputWriter?
    var currentCommand: OpaquePointer?, currentPid: pid_t?
    var forceKillScheduled = false
    let outputBatcher = OutputBatcher()
    let outputSink = OutputBatcher()
    enum SessionMode { case localShell, scriptRunning, scriptReadPrompt }
    var sessionMode = SessionMode.scriptRunning
    var isRunning = true, scriptReadSilent = false, scriptReadBuffer = ""
    var readLineContinuation: ((String?) -> Void)?
    var onOutput: ((String) -> Void)?
    func interrupt() {
        scriptCancellationToken.cancel()
        precondition(interruptScriptInput())
    }
    static func commandContainsUnquotedShellOperator(_ command: String) -> Bool { false }
    func routeAppCommand(_ command: String) -> Int32? { preconditionFailure("Capture must bypass UI handlers") }
    func refreshTailnetProxyEnvironment() {}
    func notifyLocalTaskStateIfNeeded() {}
    // PRODUCTION_METHODS
}

nonisolated final class OutputBatcher: @unchecked Sendable {
    private let lock = UnfairLock()
    private var bytes = Data()
    func enqueue(_ data: Data) { lock.withLock { bytes.append(data) } }
    func emitString(_ string: String) { enqueue(Data(string.utf8)) }
    var data: Data { lock.withLock { bytes } }
}

@MainActor final class BookmarkedLocationsManager {
    static let shared = BookmarkedLocationsManager()
    func configureIOSSystem() {}
}
@MainActor final class CurlResourceManager {
    static let shared = CurlResourceManager()
    var cacertPath: String? { nil }
}

private final class Execution: @unchecked Sendable {
    private let lock = UnfairLock()
    private var value: Int32?
    var result: Int32? { lock.withLock { value } }
    func finish(_ status: Int32) { lock.withLock { value = status } }
}

private let stalledReaderStarted = DispatchSemaphore(value: 0)
private let blockedReaderStarted = DispatchSemaphore(value: 0)
private let resumeBlockedReader = DispatchSemaphore(value: 0)
private let unwrappedEOFObserved = DispatchSemaphore(value: 0)

private func transportProbe(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    if String(cString: argv![1]!) == "terminal" {
        precondition(ios_isatty(0) == 1 && ios_isatty(1) == 0)
        return 0
    }
    if String(cString: argv![1]!) == "raw" {
        var byte: UInt8 = 0
        precondition(read(fileno(ios_stdin()), &byte, 1) == 1 && byte == 0x04)
        return 0
    }
    let mode = String(cString: argv![1]!)
    if mode == "interactive-blocked" || mode == "unwrapped-eof" {
        blockedReaderStarted.signal()
        precondition(resumeBlockedReader.wait(timeout: .now() + 3) == .success)
        // Deliberately bypass ios_system's cancellation-aware wrappers. Only a
        // delivered Ctrl-C (interactive) or real pipe EOF can release this read.
        let fd = fileno(ios_stdin())
        var buffer = [UInt8](repeating: 0, count: 8192)
        var receivedControl = false
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            precondition(count >= 0)
            if count == 0 {
                precondition(mode == "unwrapped-eof", "Interactive Ctrl-C was dropped")
                unwrappedEOFObserved.signal()
                return 0
            }
            for byte in buffer.prefix(count) {
                if mode == "unwrapped-eof" {
                    precondition(byte == 0x41, "Cancelled paste was followed by unexpected input")
                } else if receivedControl {
                    precondition(byte == 0x42, "Later key overtook Ctrl-C")
                    return 0
                } else if byte == 0x03 {
                    receivedControl = true
                } else {
                    precondition(byte == 0x41, "Ctrl-C was dropped before a later key")
                }
            }
        }
    }
    if String(cString: argv![1]!) == "stall" {
        stalledReaderStarted.signal()
        while !ios_sessionCancelRequested() { usleep(1000) }
        return 130
    }
    while !ios_sessionCancelRequested() {
        if fputs("producer output\n", ios_stdout()) < 0 { break }
    }
    return 130
}

@main
struct IOSNativeShellTransportTests {
    static func interpreter(_ host: LocalShellSession, _ root: URL, foreground: Bool) -> ShellInterpreter {
        let environment = ShellEnvironment(sessionID: host.sessionID, allowProcessEnvWrites: false)
        environment.setVariable("FIXTURE", value: root.path)
        let stream: ShellInterpreter.StreamExternal = { command, input, closed, sink in
            host.nativeCommands.stream(command, session: IOSSystemSessionKey.key(for: host.sessionID),
                                       cancellationToken: host.scriptCancellationToken,
                                       stdoutReaderClosed: closed, inputProvider: input,
                                       outputSink: sink, errorSink: { host.outputBatcher.enqueue($0) })
        }
        let foregroundOutput: ShellInterpreter.CaptureExternal = { command, sink in
            host.runScriptExternalCommand(command, stdoutSink: sink)
        }
        return ShellInterpreter(
            environment: environment, cancellationToken: host.scriptCancellationToken,
            executeExternal: { host.runScriptExternalCommand($0) },
            executeExternalWithOutput: foreground ? foregroundOutput : nil,
            captureExternal: { stream($0, nil, nil, $1) }, streamExternal: stream,
            backgroundStreamExternal: stream,
            writeOutput: { host.outputBatcher.enqueue($0) }, readLine: { _, _ in nil }
        )
    }

    static func run(_ script: String, root: URL, input: Data?, foreground: Bool = true,
                    cancel: Bool = false, finishInput: Bool = true, combinedEOF: Bool = false,
                    interactive: Bool = false, cookedPrefix: Data? = nil,
                    inputChunkSize: Int = 0) -> (LocalShellSession, Int32) {
        let host = LocalShellSession(), execution = Execution()
        ios_switchSession(IOSSystemSessionKey.key(for: host.sessionID))
        ios_setDirectoryURL(root)
        let engine = interpreter(host, root, foreground: foreground)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let ast = try! ShellParser(tokenizer: ShellTokenizer(source: script)).parse()
            let status = (try? engine.execute(ast)) ?? 130
            ios_releaseCurrentSession()
            execution.finish(status)
            done.signal()
        }
        if input != nil || cancel {
            let deadline = Date().addingTimeInterval(2)
            while host.stdinLock.withLock({ host.commandStdinWriteFd < 0 }) && execution.result == nil {
                precondition(Date() < deadline, "Foreground stdin was never installed")
                usleep(1000)
            }
            precondition(execution.result == nil, "Command received premature EOF before terminal input")
            if let input {
                if interactive {
                    host.interactiveLock.withLock { host.isCurrentCommandInteractive = true }
                    host.fullScreenLock.withLock { host.isFullScreenCommand = true }
                }
                if let cookedPrefix {
                    host.stdinLock.withLock {
                        host.cookedStdinActive = true
                        host.cookedLineBuffer = cookedPrefix
                    }
                }
                let bytes = combinedEOF ? input + Data([0x04, 0x78]) : input
                if inputChunkSize > 0 {
                    for offset in stride(from: bytes.startIndex, to: bytes.endIndex, by: inputChunkSize) {
                        host.sendInput(bytes[offset..<min(offset + inputChunkSize, bytes.endIndex)])
                    }
                } else {
                    host.sendInput(bytes)
                }
                if finishInput && !combinedEOF { host.sendInput(Data([0x04])) }
                // Repeated EOF must not close an unrelated descriptor if the
                // command cleanup or another open has already reused the fd.
                if finishInput {
                    let probe = open("/dev/null", O_RDONLY)
                    precondition(probe >= 0)
                    host.sendInput(Data([0x04]))
                    precondition(fcntl(probe, F_GETFD) >= 0)
                    close(probe)
                }
            }
            if cancel {
                while host.pidLock.withLock({ host.currentCommand == nil }) && execution.result == nil {
                    precondition(Date() < deadline, "Command handle was never installed")
                    usleep(1000)
                }
                host.sendInput(Data([0x03]))
            }
        }
        precondition(done.wait(timeout: .now() + 3) == .success, "Command did not finish")
        precondition(host.stdinLock.withLock { host.commandStdinWriteFd == -1 })
        ios_closeSession(IOSSystemSessionKey.key(for: host.sessionID))
        IOSSystemSessionKey.release(host.sessionID)
        return (host, execution.result!)
    }

    static func backpressure(root: URL) throws {
        precondition(Thread.isMainThread)
        let host = LocalShellSession(), firstDone = DispatchSemaphore(value: 0)
        ios_switchSession(IOSSystemSessionKey.key(for: host.sessionID)); ios_setDirectoryURL(root)
        DispatchQueue.global().async {
            precondition(host.runScriptExternalCommand("touch stall", stdoutSink: { _ in true }) == 130)
            ios_releaseCurrentSession()
            firstDone.signal()
        }
        precondition(stalledReaderStarted.wait(timeout: .now() + 2) == .success)
        let deadline = Date().addingTimeInterval(2)
        while host.pidLock.withLock({ host.currentCommand == nil }) {
            precondition(Date() < deadline)
            usleep(1000)
        }
        // Bound the old implementation's blocking write so this regression
        // reports a failure instead of leaving the test process wedged.
        let watchdogCancelled = CancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) {
            host.pidLock.withLock {
                if !watchdogCancelled.isCancelled, let handle = host.currentCommand {
                    ios_command_kill(handle)
                }
            }
        }
        let paste = Data(repeating: 0x41, count: 4 * 1024 * 1024)
        let start = Date()
        host.sendInput(paste)
        let elapsed = Date().timeIntervalSince(start)
        host.pidLock.withLock { watchdogCancelled.cancel() }
        print("Main-thread 4 MiB paste returned in \(Int(elapsed * 1000)) ms")
        precondition(elapsed < 0.3, "Large paste blocked the main thread")
        precondition(host.stdinLock.withLock { fcntl(host.commandStdinWriteFd, F_GETFL) & O_NONBLOCK != 0 })
        host.sendInput(Data([0x03]))
        precondition(firstDone.wait(timeout: .now() + 2) == .success, "Ctrl-C could not interrupt a full input pipe")
        precondition(host.stdinLock.withLock { host.commandStdinWriteFd == -1 })
        host.scriptCancellationToken.reset()
        // Reuse the session while the old input queue is being cancelled.
        // No stale paste or EOF may reach the replacement command.
        let nextDone = DispatchSemaphore(value: 0)
        let nextCommand = "cat > '\(root.appending(path: "fresh").path)'"
        DispatchQueue.global().async {
            precondition(host.runScriptExternalCommand(nextCommand, stdoutSink: { _ in true }) == 0)
            ios_releaseCurrentSession()
            nextDone.signal()
        }
        while host.stdinLock.withLock({ host.commandStdinWriteFd < 0 }) {
            precondition(Date() < deadline.addingTimeInterval(2))
            usleep(1000)
        }
        host.sendInput(Data("fresh input\n".utf8))
        host.sendInput(Data([0x04]))
        precondition(nextDone.wait(timeout: .now() + 2) == .success)
        precondition(try! Data(contentsOf: root.appending(path: "fresh")) == Data("fresh input\n".utf8))
        ios_closeSession(IOSSystemSessionKey.key(for: host.sessionID)); IOSSystemSessionKey.release(host.sessionID)
    }

    static func interruptBackpressure(root: URL, interactive: Bool) {
        precondition(Thread.isMainThread)
        let host = LocalShellSession(), done = DispatchSemaphore(value: 0), execution = Execution()
        ios_switchSession(IOSSystemSessionKey.key(for: host.sessionID)); ios_setDirectoryURL(root)
        let command = interactive ? "touch interactive-blocked" : "touch unwrapped-eof"
        DispatchQueue.global().async {
            execution.finish(host.runScriptExternalCommand(command, stdoutSink: { _ in true }))
            ios_releaseCurrentSession()
            done.signal()
        }
        precondition(blockedReaderStarted.wait(timeout: .now() + 2) == .success)
        let deadline = Date().addingTimeInterval(2)
        while host.pidLock.withLock({ host.currentCommand == nil }) {
            precondition(Date() < deadline)
            usleep(1000)
        }
        host.interactiveLock.withLock { host.isCurrentCommandInteractive = interactive }
        host.sendInput(Data(repeating: 0x41, count: 4 * 1024 * 1024))
        // Wait until the pipe actually applies backpressure, rather than racing
        // the asynchronous paste and accidentally testing an empty pipe.
        while true {
            var ready = pollfd(fd: host.stdinLock.withLock { host.commandStdinWriteFd },
                               events: Int16(POLLOUT), revents: 0)
            if poll(&ready, 1, 0) == 0 { break }
            precondition(Date() < deadline, "Input pipe never filled")
            usleep(1000)
        }
        host.sendInput(Data([0x03]))
        if interactive {
            precondition(host.stdinLock.withLock { host.commandStdinWriteFd >= 0 })
            host.sendInput(Data([0x42]))
        } else {
            precondition(host.stdinLock.withLock { host.commandStdinWriteFd == -1 })
        }
        resumeBlockedReader.signal()
        if !interactive {
            precondition(unwrappedEOFObserved.wait(timeout: .now() + 2) == .success,
                         "Ctrl-C kept the writer duplicate open, preventing native read EOF")
        }
        precondition(done.wait(timeout: .now() + 2) == .success,
                     "Ctrl-C was lost while the interactive input pipe was full")
        precondition(execution.result == (interactive ? 0 : 130))
        ios_closeSession(IOSSystemSessionKey.key(for: host.sessionID)); IOSSystemSessionKey.release(host.sessionID)
        print(interactive ? "Full-pipe interactive Ctrl-C and subsequent key delivered in order" :
                            "Non-interactive Ctrl-C delivered EOF to an unwrapped native read")
    }

    static func main() throws {
        alarm(30)
        registerCommandFunction("touch", transportProbe)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        ios_setMiniRoot(root.path)
        interruptBackpressure(root: root, interactive: true)
        interruptBackpressure(root: root, interactive: false)
        try backpressure(root: root)
        let payload = Data([0, 65, 10, 66, 13, 10, 27, 91, 72, 255, 10])
        for command in [#"cat > "$FIXTURE/inner""#, #"cat 2>&1 > "$FIXTURE/inner""#] {
            let script = "eval '\(command)' > \"$FIXTURE/outer\""
            let (_, status) = run(script, root: root, input: payload)
            precondition(status == 0)
            precondition(try! Data(contentsOf: root.appending(path: "inner")) == payload)
            precondition(try! Data(contentsOf: root.appending(path: "outer")).isEmpty)
        }
        let ordered = Data((0..<16).flatMap { [UInt8](repeating: UInt8(65 + $0), count: 65536) })
        let (_, orderedStatus) = run(#"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                                      root: root, input: ordered, inputChunkSize: 65536)
        precondition(orderedStatus == 0 && (try! Data(contentsOf: root.appending(path: "inner"))) == ordered)
        let (raw, status) = run(#"eval 'cat' > "$FIXTURE/outer""#, root: root, input: payload)
        precondition(status == 0)
        precondition(try! Data(contentsOf: root.appending(path: "outer")) == payload)
        precondition(raw.outputBatcher.data.isEmpty, "Redirected stdout leaked to the terminal")
        let (_, stopped) = run(#"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                               root: root, input: nil, cancel: true)
        precondition(stopped == 130)
        let (_, headless) = run(#"eval 'cat' > "$FIXTURE/outer""#, root: root,
                                input: nil, foreground: false)
        precondition(headless == 0)
        precondition(try! Data(contentsOf: root.appending(path: "outer")).isEmpty)
        try Data("file input\n".utf8).write(to: root.appending(path: "source"))
        let (_, redirected) = run(#"eval 'cat' < "$FIXTURE/source" > "$FIXTURE/outer""#,
                                  root: root, input: nil)
        precondition(redirected == 0)
        precondition(try! Data(contentsOf: root.appending(path: "outer")) == Data("file input\n".utf8))
        let (_, tty) = run(#"eval 'touch terminal' > "$FIXTURE/outer""#, root: root, input: nil)
        precondition(tty == 0)
        let (_, short) = run(#"eval 'head -c 1' > "$FIXTURE/outer""#, root: root, input: payload)
        precondition(short == 0)
        precondition(try! Data(contentsOf: root.appending(path: "outer")) == payload.prefix(1))
        let (_, piped) = run(#"printf 'pipe\n' | eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                             root: root, input: nil)
        precondition(piped == 0)
        precondition(try! Data(contentsOf: root.appending(path: "inner")) == Data("pipe\n".utf8))
        let (diagnostic, missing) = run(#"eval 'cat "$FIXTURE/missing-file" 2>&1 > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                                       root: root, input: nil)
        precondition(missing == 1)
        precondition(try! String(contentsOf: root.appending(path: "outer"), encoding: .utf8).contains("missing-file"))
        precondition(diagnostic.outputBatcher.data.isEmpty)
        // A rejected sink must stop a native producer even if its first write
        // races registration of the command handle.
        let rejected = LocalShellSession(), rejectedDone = DispatchSemaphore(value: 0)
        ios_switchSession(IOSSystemSessionKey.key(for: rejected.sessionID)); ios_setDirectoryURL(root)
        DispatchQueue.global().async {
            precondition(rejected.runScriptExternalCommand("touch producer", stdoutSink: { _ in false }) == 130)
            ios_releaseCurrentSession()
            rejectedDone.signal()
        }
        precondition(rejectedDone.wait(timeout: .now() + 3) == .success)
        precondition(rejected.stdinLock.withLock { rejected.commandStdinWriteFd == -1 })
        ios_closeSession(IOSSystemSessionKey.key(for: rejected.sessionID)); IOSSystemSessionKey.release(rejected.sessionID)
        let (_, emptyEOF) = run(#"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                                root: root, input: Data())
        precondition(emptyEOF == 0 && (try! Data(contentsOf: root.appending(path: "inner"))).isEmpty)
        let (_, combined) = run(#"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                                 root: root, input: payload, combinedEOF: true)
        precondition(combined == 0 && (try! Data(contentsOf: root.appending(path: "inner"))) == payload)
        let pending = Data("pending line".utf8)
        let (cooked, cookedEOF) = run(#"eval 'cat > "$FIXTURE/inner"' > "$FIXTURE/outer""#,
                                      root: root, input: Data(), interactive: true, cookedPrefix: pending)
        precondition(cookedEOF == 0 && (try! Data(contentsOf: root.appending(path: "inner"))) == pending)
        precondition(cooked.stdinLock.withLock { !cooked.cookedStdinActive && cooked.cookedLineBuffer.isEmpty })
        let (_, rawCtrlD) = run(#"eval 'touch raw' > "$FIXTURE/outer""#,
                                root: root, input: Data([0x04]), finishInput: false, interactive: true)
        precondition(rawCtrlD == 0)
        let prompt = LocalShellSession()
        prompt.sessionMode = .scriptReadPrompt
        var promptCalls = 0
        var promptResult: String? = "pending"
        prompt.readLineContinuation = { promptCalls += 1; promptResult = $0 }
        prompt.sendInput(Data([0x04]))
        precondition(promptCalls == 1 && promptResult == nil && !prompt.scriptCancellationToken.isCancelled)
        print("Main-thread paste, ordered EOF, keyboard input and cancellation regressions passed")
    }
}
