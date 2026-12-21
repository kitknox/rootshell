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
        rows: UInt16,
        onKeyboardInteractiveChallenge: @escaping @MainActor @Sendable (KeyboardInteractiveChallenge) async -> [String]?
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
            processRunner: MerryProcessRunner(workspace: workspace, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge),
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

/// Merry owns permission review, deadlines, background jobs and bounded
/// capture. Return empty buffers so Rust keeps the bytes already streamed.
nonisolated struct MerryProcessRunner: ProcessRunner {
    let workspace: String
    var onKeyboardInteractiveChallenge: (@MainActor @Sendable (KeyboardInteractiveChallenge) async -> [String]?)? = nil

    func run(_ request: ProcessRequest, output: ProcessOutputPipe) async throws -> ProcessOutput {
        try await run(request, stdout: { output.stdout($0) }, stderr: { output.stderr($0) })
    }

    func run(_ request: ProcessRequest, stdout: @escaping @Sendable (Data) -> Void,
             stderr: @escaping @Sendable (Data) -> Void) async throws -> ProcessOutput {
        guard let executable = request.argv.first, !executable.isEmpty else { return .failedToStart }
        let process = LocalShellProcess(workspace: workspace) { config, command, io in
            try await LocalShellProcess.runSSH(
                config, command: command, io: io, onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
            )
        }
        let status = try await process.run(
            argv: request.argv, cwd: request.cwd, stdin: request.stdinText.map { Data($0.utf8) },
            stdout: stdout, stderr: stderr
        )
        return .exited(status)
    }
}

#endif
