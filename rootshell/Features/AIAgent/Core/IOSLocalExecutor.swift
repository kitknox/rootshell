#if !CHINA_BUILD
//
//  IOSLocalExecutor.swift
//  rootshell
//
//  Executes commands locally via ios_system for the AI Agent
//  iOS and visionOS only
//

#if !targetEnvironment(macCatalyst)

import Foundation
import os.log

/// Errors during iOS local command execution
enum IOSLocalExecutorError: LocalizedError, Sendable {
    case notConnected
    case commandFailed(exitCode: Int32)
    case timeout
    case cancelled
    case pipeCreationFailed
    case streamCreationFailed

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "iOS local executor is not connected"
        case .commandFailed(let code):
            return "Command exited with code \(code)"
        case .timeout:
            return "Command execution timed out"
        case .cancelled:
            return "Command execution cancelled"
        case .pipeCreationFailed:
            return "Failed to create pipes for command I/O"
        case .streamCreationFailed:
            return "Failed to create FILE streams for command I/O"
        }
    }
}

/// Executes commands locally via ios_system for the AI Agent
/// Matches the interface of CatalystLocalExecutor for drop-in replacement
@MainActor
final class IOSLocalExecutor {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "IOSLocalExecutor")

    /// Default command timeout in seconds
    private nonisolated static let defaultTimeout: TimeInterval = 30

    /// Maximum output length to prevent memory issues (sent to AI)
    private nonisolated static let maxOutputLength = 100_000

    /// Maximum display length for UI (prevents SwiftUI slowdowns)
    private nonisolated static let maxDisplayLength = 10_000

    /// Minimum interval between UI updates during streaming (500ms)
    private nonisolated static let uiUpdateInterval: CFAbsoluteTime = 0.5

    /// Regex pattern for stripping ANSI escape sequences
    private nonisolated static let ansiPattern = try! NSRegularExpression(
        pattern: "\\x1b\\[[0-9;]*[a-zA-Z]|\\x1b\\][^\u{07}]*\u{07}|\\x1b\\[[0-9;]*[ -/]*[@-~]",
        options: []
    )

    /// Current execution task (for cancellation)
    private var currentTask: Task<CommandExecutionResult, Error>?

    /// Live ios_command handle, protected by handleLock. disconnect() kills
    /// it so the blocking ios_command_wait actually returns — Swift task
    /// cancellation alone never interrupts it.
    private nonisolated(unsafe) var currentCommandHandle: OpaquePointer?
    private nonisolated let handleLock = UnfairLock()

    /// Session identifier for ios_system session isolation
    private let sessionID = UUID()

    /// Session pointer derived from sessionID
    private var sessionPtr: UnsafeRawPointer? {
        IOSSystemSessionKey.key(for: sessionID)
    }

    /// User's login shell (for interface compatibility — always nil on iOS)
    var sessionShell: String?

    /// Whether the executor is "connected" (session is configured)
    private var isConnected = false
    /// Set while connect() waits on bookmark restoration; disconnect() clears it
    /// so a released session is never set up.
    private var isConnectPending = false

    /// Serial dispatch queue for blocking ios_system calls
    private let commandQueue = DispatchQueue(label: "com.rootshell.aiagent.ios-executor", qos: .userInitiated)

    init() {}

    deinit {
        // Cleanup happens via disconnect()
    }

    // MARK: - Connection Management

    /// Configure ios_system session for this executor
    /// - Parameter workingDirectory: Initial working directory (from terminal CWD), defaults to Documents
    func connect(workingDirectory: String? = nil) async throws {
        isConnectPending = true
        await BookmarkedLocationsManager.shared.waitUntilSynced()
        guard !isConnected else { return }
        guard isConnectPending else { throw CancellationError() }
        isConnectPending = false

        Self.logger.info("Connecting IOSLocalExecutor")

        IOSSystemCommand.configureNoninteractiveSession(sessionID, workingDirectory: workingDirectory)
        isConnected = true
        Self.logger.info("IOSLocalExecutor connected")
    }

    /// Disconnect and clean up the ios_system session
    func disconnect() async {
        isConnectPending = false
        Self.logger.debug("Disconnecting IOSLocalExecutor")
        currentTask?.cancel()
        currentTask = nil

        // Kill the running command — task cancellation never interrupts the
        // blocking ios_command_wait, so without this a long/wedged command
        // keeps the queue (and the deferred teardown below) hostage.
        handleLock.withLock {
            if let handle = currentCommandHandle {
                ios_command_kill(handle)
            }
        }

        // Drain commandQueue before closing: a blocking command closure may
        // still be running and holds the session pointer (task cancellation
        // doesn't interrupt it). Close and release only once the queue is
        // confirmed idle. On timeout, defer BOTH — closing a session a live
        // command is using is as unsafe as freeing its key — and let the
        // drained queue finish the teardown when the command eventually ends.
        let queueIdle = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let done = DispatchSemaphore(value: 0)
            commandQueue.async { done.signal() }
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: done.wait(timeout: .now() + 3.0) == .success)
            }
        }

        if queueIdle {
            ios_closeSession(sessionPtr)
            IOSSystemSessionKey.release(sessionID)
        } else {
            Self.logger.warning("disconnect: commandQueue busy after 3s — deferring session teardown")
            let sessionID = self.sessionID
            commandQueue.async {
                ios_closeSession(IOSSystemSessionKey.key(for: sessionID))
                IOSSystemSessionKey.release(sessionID)
            }
        }

        isConnected = false
    }

    // MARK: - Command Execution

    /// Execute a command and return the output
    func execute(command: String, timeout: TimeInterval = defaultTimeout) async throws -> CommandExecutionResult {
        return try await executeStreaming(command: command, timeout: timeout) { _ in }
    }

    /// Execute a command with streaming output
    func executeStreaming(
        command: String,
        timeout: TimeInterval = defaultTimeout,
        onOutput: @escaping @MainActor (String) -> Void
    ) async throws -> CommandExecutionResult {
        guard isConnected else {
            throw IOSLocalExecutorError.notConnected
        }

        let startTime = Date()
        // Opaque ios_system session handle; it carries no Sendable conformance
        // but is stable for the lifetime of this executor.
        nonisolated(unsafe) let capturedSessionPtr = sessionPtr

        Self.logger.info("Executing command: \(command.prefix(100))...")

        let task = Task<CommandExecutionResult, Error> {
            var accumulatedOutput = ""

            // Run ios_system on the serial command queue to avoid blocking main actor
            let (rawOutput, commandExitCode) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(String, Int32), Error>) in
                self.commandQueue.async {
                    // Create pipes
                    var stdoutPipe: [Int32] = [-1, -1]
                    var stderrPipe: [Int32] = [-1, -1]

                    guard pipe(&stdoutPipe) == 0 else {
                        continuation.resume(throwing: IOSLocalExecutorError.pipeCreationFailed)
                        return
                    }
                    guard pipe(&stderrPipe) == 0 else {
                        close(stdoutPipe[0]); close(stdoutPipe[1])
                        continuation.resume(throwing: IOSLocalExecutorError.pipeCreationFailed)
                        return
                    }
                    _ = fcntl(stdoutPipe[1], F_SETNOSIGPIPE, 1)
                    _ = fcntl(stderrPipe[1], F_SETNOSIGPIPE, 1)

                    let stdoutReadFd = stdoutPipe[0]
                    let stderrReadFd = stderrPipe[0]

                    // Create FILE* for ios_system
                    guard let stdoutFile = fdopen(stdoutPipe[1], "w") else {
                        close(stdoutPipe[0]); close(stdoutPipe[1])
                        close(stderrPipe[0]); close(stderrPipe[1])
                        continuation.resume(throwing: IOSLocalExecutorError.streamCreationFailed)
                        return
                    }

                    guard let stderrFile = fdopen(stderrPipe[1], "w") else {
                        fclose(stdoutFile); close(stdoutReadFd)
                        close(stderrPipe[0]); close(stderrPipe[1])
                        continuation.resume(throwing: IOSLocalExecutorError.streamCreationFailed)
                        return
                    }

                    // Set unbuffered
                    setvbuf(stdoutFile, nil, _IONBF, 0)
                    setvbuf(stderrFile, nil, _IONBF, 0)

                    // Drain the pipes concurrently while the command runs —
                    // reading only after ios_command_wait deadlocks the child
                    // once output exceeds the 64KB pipe buffer. The reader
                    // also streams throttled progress to the UI.
                    let outputLock = UnfairLock()
                    var streamedOutput = ""
                    let readerDone = DispatchSemaphore(value: 0)
                    let outputReader = IOSCommandOutputReader()
                    DispatchQueue.global(qos: .userInitiated).async {
                        var lastUIUpdate: CFAbsoluteTime = 0
                        // Each byte stream needs its own incomplete UTF-8 tail.
                        let decoders = [StreamingUTF8Decoder(), StreamingUTF8Decoder()]
                        outputReader.drain([stdoutReadFd, stderrReadFd]) { index, data in
                            let str = decoders[index].decode(data)
                            guard !str.isEmpty else { return }
                            let snapshot = outputLock.withLock { () -> String? in
                                streamedOutput += str
                                let now = CFAbsoluteTimeGetCurrent()
                                guard now - lastUIUpdate >= 0.3 else { return nil }
                                lastUIUpdate = now
                                return streamedOutput
                            }
                            if let snapshot {
                                let display = Self.truncateForDisplay(Self.stripANSI(snapshot))
                                Task { @MainActor in onOutput(display) }
                            }
                        }
                        for decoder in decoders {
                            let tail = decoder.flush()
                            if !tail.isEmpty {
                                outputLock.withLock { streamedOutput += tail }
                            }
                        }
                        readerDone.signal()
                    }

                    // Switch to our session
                    ios_switchSession(capturedSessionPtr)

                    // Set streams — use same file for stdout and stderr
                    ios_setStreams(stdin, stdoutFile, stdoutFile)

                    // Configure async execution. The caller's timeout bounds
                    // the C-side wait too, so a wedged command can't park
                    // this queue (and block disconnect) forever.
                    var options = ios_async_default_options()
                    options.output = stdoutFile
                    options.error = stdoutFile
                    options.session = UnsafeMutableRawPointer(mutating: capturedSessionPtr)
                    options.timeout_ms = timeout > 0 ? Int32(timeout * 1000) : -1

                    // Execute command
                    let cmdHandle = ios_system_async(command, &options)

                    // Wait for completion, exposing the handle so disconnect()
                    // can kill it (clear under lock before release)
                    var exitCode: Int32 = -1
                    if let handle = cmdHandle {
                        self.handleLock.withLock { self.currentCommandHandle = handle }
                        exitCode = ios_command_wait(handle)
                        self.handleLock.withLock { self.currentCommandHandle = nil }
                        ios_command_release(handle)
                    }

                    // Reset streams before closing
                    ios_setStreams(stdin, stdout, stderr)

                    // Flush and close write ends (signals EOF to the reader)
                    fflush(stdoutFile)
                    fflush(stderrFile)
                    fclose(stdoutFile)
                    fclose(stderrFile)

                    // A timeout/cancellation may leave a private writer alive
                    // during safe native cleanup. Drain the queued bytes, then
                    // stop without requiring EOF from that deferred worker.
                    outputReader.finish()
                    readerDone.wait()
                    let output = outputLock.withLock { streamedOutput }

                    continuation.resume(returning: (output, exitCode))
                }
            }

            // Strip ANSI escape sequences from output
            accumulatedOutput = Self.stripANSI(rawOutput)

            // Final UI update
            let displayOutput = Self.truncateForDisplay(accumulatedOutput)
            onOutput(displayOutput)

            // Truncate final output for AI context
            let finalOutput = String(accumulatedOutput.prefix(Self.maxOutputLength))
            let duration = Date().timeIntervalSince(startTime)

            return CommandExecutionResult(
                output: finalOutput,
                exitCode: Int(commandExitCode),
                duration: duration
            )
        }

        currentTask = task

        do {
            let result = try await task.value
            currentTask = nil

            let outputPreview = result.output.prefix(100)
            Self.logger.debug("Command completed in \(result.duration)s, output: \(outputPreview)...")
            return result
        } catch is CancellationError {
            currentTask = nil
            throw IOSLocalExecutorError.cancelled
        } catch {
            currentTask = nil
            throw error
        }
    }

    /// Cancel any currently executing command
    func cancel() {
        currentTask?.cancel()
        currentTask = nil

        // Task cancellation never interrupts the blocking ios_command_wait —
        // kill the command so the serial queue frees up for the next one.
        handleLock.withLock {
            if let handle = currentCommandHandle {
                ios_command_kill(handle)
            }
        }
    }

    // MARK: - Private Helpers

    /// Strip ANSI escape sequences from output
    private nonisolated static func stripANSI(_ input: String) -> String {
        let range = NSRange(input.startIndex..., in: input)
        return ansiPattern.stringByReplacingMatches(in: input, range: range, withTemplate: "")
    }

    /// Truncate output for display (keep most recent characters)
    private nonisolated static func truncateForDisplay(_ output: String) -> String {
        if output.count <= Self.maxDisplayLength {
            return output
        }
        return "... (truncated)\n" + String(output.suffix(Self.maxDisplayLength - 20))
    }
}

#endif // !targetEnvironment(macCatalyst)
#endif
