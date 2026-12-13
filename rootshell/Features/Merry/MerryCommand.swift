#if canImport(Merry) && !CHINA_BUILD && !targetEnvironment(macCatalyst)

import Foundation
import Merry
import OSLog

/// Runs one Merry TUI in a local shell pane. Merry renders into a virtual
/// terminal, so its output goes straight to the pane's sink.
@MainActor
final class MerryCommand {
    nonisolated static let logger = Logger(subsystem: "com.kk2.rootshell", category: "merry")

    private var session: TuiSession?
    private var waitTask: Task<Void, Never>?
    private let processRunner = MerryProcessRunner()
    private let onOutput: @Sendable (Data) -> Void
    private let onComplete: () -> Void

    init(onOutput: @escaping @Sendable (Data) -> Void, onComplete: @escaping () -> Void) {
        self.onOutput = onOutput
        self.onComplete = onComplete
    }

    /// Throws when Merry rejects the configuration; nothing is running then.
    func start(
        workspace: String,
        provider: Merry.Provider,
        launchMode: TuiSession.LaunchMode,
        cols: UInt16,
        rows: UInt16
    ) throws {
        var configuration = TuiSession.Configuration(
            workspaceRoot: workspace,
            stateDir: try Self.stateDirectory().path(percentEncoded: false),
            provider: provider,
            theme: .terminal,
            launchMode: launchMode,
            processMode: .hostCallback
        )
        var bearerTokenProvider: Merry.BearerTokenProvider?
        if case let .chatGPTPlan(model, _, _, _, _) = provider {
            configuration.generation = .init(
                reasoningEffort: ChatGPTReasoningSettings.effectiveEffort(for: model).rawValue
            )
            bearerTokenProvider = Self.chatGPTTokenProvider
        }
        let terminal = TuiSession.Terminal(
            cols: cols,
            rows: rows,
            colorSupport: .trueColor,
            emitProgramStatus: true
        )
        let session = try TuiSession(
            configuration: configuration,
            terminal: terminal,
            processRunner: processRunner,
            bearerTokenProvider: bearerTokenProvider,
            onOutput: onOutput
        )
        self.session = session
        Self.logger.info("Merry started: \(cols)x\(rows)")

        waitTask = Task { [weak self] in
            do {
                try await session.wait()
            } catch {
                Self.logger.error("Merry ended with error: \(error.localizedDescription, privacy: .public)")
                self?.onOutput(Data("\r\nmerry: \(error.localizedDescription)\r\n".utf8))
            }
            guard let self else { return }
            self.session = nil
            await self.processRunner.disconnect()
            self.onComplete()
        }
    }

    func sendInput(_ data: Data) {
        do {
            try session?.sendInput(data)
        } catch {
            Self.logger.error("Merry input dropped: \(error.localizedDescription, privacy: .public)")
        }
    }

    func resize(cols: UInt16, rows: UInt16) {
        session?.resize(cols: cols, rows: rows)
    }

    /// Requests shutdown; `onComplete` fires once Merry has torn down.
    func cancel() {
        session?.shutdown()
    }

    private nonisolated static let chatGPTTokenProvider: Merry.BearerTokenProvider = { rejectedToken in
        do {
            return try await ChatGPTCredentialStore.shared.validSession(rejecting: rejectedToken).accessToken
        } catch {
            switch error {
            case ChatGPTAuthError.notSignedIn, ChatGPTAuthError.planNotEnabled,
                 ChatGPTAuthError.sessionExpired, ChatGPTAuthError.invalidClient:
                throw Merry.BearerTokenProviderError.reauthRequired(error.localizedDescription)
            case is CancellationError, ChatGPTAuthError.cancelled:
                throw CancellationError()
            default:
                // Keep network and token endpoint details out of the terminal.
                throw Merry.BearerTokenProviderError.transient("Could not refresh your ChatGPT session. Try again.")
            }
        }
    }

    private static func stateDirectory() throws -> URL {
        let url = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: "merry", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Runs Merry's shell tool calls through ios_system via the AI agent's executor.
/// Commands run one at a time on the executor's serial queue.
nonisolated final class MerryProcessRunner: ProcessRunner {
    private static let timeout: TimeInterval = 600

    private let slot = ExecutorSlot()

    func run(_ request: ProcessRequest, output: ProcessOutputPipe) async throws -> ProcessOutput {
        let command = Self.shellCommand(for: request.argv)
        guard !command.isEmpty else { return .failedToStart }

        let executor = try await slot.connected(cwd: request.cwd)
        if let cwd = request.cwd {
            _ = try await executor.execute(command: "cd \(Self.quote(cwd))")
        }
        let result = try await withTaskCancellationHandler {
            try await executor.executeStreaming(command: command, timeout: Self.timeout) { _ in }
        } onCancel: {
            Task { @MainActor in executor.cancel() }
        }
        return .exited(Int32(result.exitCode ?? 0), stdout: result.output)
    }

    func disconnect() async {
        await slot.disconnect()
    }

    /// `sh -c CMD` and `bash -lc CMD` unwrap to CMD (ios_system has no login
    /// shell); any other argv is quoted back into one command line.
    private static func shellCommand(for argv: [String]) -> String {
        if argv.count == 3,
           ["sh", "bash", "zsh", "dash"].contains((argv[0] as NSString).lastPathComponent),
           ["-c", "-lc"].contains(argv[1]) {
            return argv[2]
        }
        return argv.map(quote).joined(separator: " ")
    }

    private static func quote(_ word: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@%+=:,./-_"))
        if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Lazily connected executor, created on the first tool call.
@MainActor
private final class ExecutorSlot {
    // A shared task so parallel tool calls connect once.
    private var connecting: Task<IOSLocalExecutor, Error>?

    nonisolated init() {}

    func connected(cwd: String?) async throws -> IOSLocalExecutor {
        let task = connecting ?? Task {
            let executor = IOSLocalExecutor()
            try await executor.connect(workingDirectory: cwd)
            return executor
        }
        connecting = task
        do {
            return try await task.value
        } catch {
            connecting = nil
            throw error
        }
    }

    func disconnect() async {
        guard let task = connecting else { return }
        connecting = nil
        task.cancel()
        await (try? task.value)?.disconnect()
    }
}

#endif
