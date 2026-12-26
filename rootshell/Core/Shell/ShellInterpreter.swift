#if !targetEnvironment(macCatalyst)

import Foundation
import OSLog

/// Blocking byte streams for a noninteractive shell command. A nil input
/// means immediate EOF. Sinks can be redirected to files or the next stage.
nonisolated struct ShellCommandIO: Sendable {
    var stdin: ShellInput?
    let stdout: @Sendable (Data) -> Void
    let stderr: @Sendable (Data) -> Void
    let isCancelled: @Sendable () -> Bool
    /// A concurrent peer may need ios_system's process-wide cwd.
    var sharesNativeSession = false
    /// Wake a native producer blocked between writes when its pipe closes.
    /// This is distinct from cancelling the whole stage (e.g. echo >&2).
    var stdoutReaderClosed: CancellationToken?

    /// Native async handlers must not park the UI or the cooperative pool
    /// while a pipe is full. Await the write to preserve ordering and pressure.
    func deliver(_ data: Data, to sink: @escaping @Sendable (Data) -> Void) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                if !isCancelled() { sink(data) }
                continuation.resume()
            }
        }
    }
}

private extension SimpleCommand {
    nonisolated var hasRedirections: Bool { !redirections.isEmpty || heredocContent != nil }
    nonisolated var needsCommandContext: Bool { !assignments.isEmpty || hasRedirections }
}

/// Walks the shell AST and executes commands.
///
/// Runs entirely on `commandQueue` (never MainActor). Individual external commands
/// are delegated to ios_system via the `executeExternal` callback. Control flow,
/// variables, functions, and builtins are handled natively in Swift.
///
/// Cancellation is checked before every AST node and at every loop iteration.
/// Tight builtin-only loops also yield every 256 iterations.
nonisolated final class ShellInterpreter: @unchecked Sendable {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "ShellInterpreter")

    let environment: ShellEnvironment
    let cancellationToken: CancellationToken

    /// A process host receives fully expanded argv and already redirected
    /// streams. The interactive terminal uses the string callbacks below.
    typealias ProcessHost = @Sendable ([String], ShellEnvironment, ShellCommandIO) throws -> Int32
    private let processHost: ProcessHost?
    private let sharesNativeSession: Bool
    private let stdoutReaderClosed: CancellationToken?

    /// Execute an external command via ios_system. Returns exit code.
    let executeExternal: @Sendable (String) -> Int32

    /// Execute an external command with content piped to its stdin (for here-documents).
    let executeExternalWithStdin: @Sendable (String, String) -> Int32

    /// Stream external stdout directly into the caller's bounded capture.
    typealias CaptureExternal = @Sendable (String, @escaping @Sendable (Data) -> Bool) -> Int32
    let captureExternal: CaptureExternal

    /// Foreground capture with the host's normal terminal stdin forwarding.
    /// Pipeline, substitution and headless interpreters leave this unset.
    let executeExternalWithOutput: CaptureExternal?

    /// Write output to the terminal (→ OutputBatcher.enqueue).
    /// Swapped while a builtin's redirections are in effect.
    private(set) var writeOutput: @Sendable (Data) -> Void

    /// Stderr sink for builtin diagnostics; nil follows `writeOutput`.
    private var writeErrorOutput: (@Sendable (Data) -> Void)?

    /// Redirections of an enclosing builtin (`eval`, `source`) that external
    /// commands run inside it must also honour.
    private struct BuiltinRedirect {
        enum Stderr {
            /// `2>&1` / `2>&-`: ios_system handles these spellings itself.
            case native(String)
            /// A file: ios_system has no `2>>`, so the external writes a temp
            /// file that is copied into this sink when it exits.
            case sink(@Sendable (Data) -> Void)
        }
        var stdoutRedirected = false
        var stdin: ShellInput?
        var stderr: Stderr?
        var files: [RedirectFile] = []

        var isActive: Bool { stdoutRedirected || stdin != nil || stderr != nil }
    }
    private var activeRedirect = BuiltinRedirect()

    /// Read a line from the terminal for the `read` builtin.
    /// Parameters: prompt string (optional), silent flag (suppresses echo for `read -s`).
    /// Returns the line, or nil on EOF/cancellation.
    private(set) var readLine: @Sendable (String?, Bool) -> String?

    typealias StreamExternal = @Sendable (
        String, ShellInput?, CancellationToken?, @escaping @Sendable (Data) -> Bool
    ) -> Int32

    /// Execute an external command with streaming I/O for pipeline stages.
    /// Parameters: command string, optional stdin provider, output sink (returns false to stop/SIGPIPE).
    /// Returns exit code. When the sink returns false, the command should be killed.
    let streamExternal: StreamExternal?
    private let stdoutIsTerminal: Bool

    /// Reports whether a rendered external command can safely participate in a streamed pipeline.
    let canStreamExternalCommand: (@Sendable (String) -> Bool)?

    /// Reports whether a rendered external command must run as its own
    /// pipeline stage rather than being bundled with neighbouring externals.
    /// Defaults to nil (always bundleable). Used for commands whose host
    /// implementation can't honour ios_system's internal pipe handling — e.g.
    /// the WASM runtime, which would otherwise receive the joined-with-`|`
    /// string as its argv and pass `|` through to the wasm process.
    let requiresOwnExternalPipelineStage: (@Sendable (String) -> Bool)?

    /// Streaming executor for background jobs: same shape as `streamExternal`
    /// but with native app-command routing disabled and wasm refused, so a
    /// dynamically-named command (`c=ssh; $c host &`) can never reach an
    /// interactive handler from a detached job. nil = jobs can't run externals.
    let backgroundStreamExternal: StreamExternal?

    /// Additional stage-local cancellation signal used by concurrent shell-native pipelines.
    let isLocallyCancelled: (@Sendable () -> Bool)?

    /// Trap handlers: shared via the environment so they persist across interpreter instances.
    var trapRegistry: TrapRegistry { environment.trapRegistry }

    /// Reentrancy guard for ERR trap (prevents infinite recursion when trap body fails).
    private var inErrTrap = false

    /// Depth of `set -e`-exempt contexts: if/while/until conditions, the
    /// left arm of `&&`/`||`, and `!`-negated commands. Errexit only fires
    /// at depth zero, matching bash.
    private var errexitSuppressionDepth = 0

    private func withErrexitSuppressed<T>(_ body: () throws -> T) rethrows -> T {
        errexitSuppressionDepth += 1
        defer { errexitSuppressionDepth -= 1 }
        return try body()
    }

    /// Fire `set -e` for a failed leaf command (simple/pipeline/[[ ]]) when
    /// not in an exempt context.
    private func errexitCheck(_ code: Int32) throws {
        if code != 0, errexitSuppressionDepth == 0, environment.options.errexit {
            throw ShellError.exitSignal(code)
        }
    }

    /// Output throttle for flood protection.
    private let outputThrottle = OutputThrottle()

    /// Budget: check cancellation every N builtin-only loop iterations.
    private static let builtinCheckInterval = 256

    /// Cap on items produced by a single top-level brace expansion. Bounds
    /// crafted scripts like `for i in {1..100000000}` from exhausting memory.
    private static let maxBraceExpansionCount = 65_536

    /// Cap on nested `{...}` recursion depth. Defends against pathological
    /// input like `{{{{...}}}}` blowing the stack.
    private static let maxBraceRecursionDepth = 16

    init(environment: ShellEnvironment,
         cancellationToken: CancellationToken,
         executeExternal: @escaping @Sendable (String) -> Int32,
         executeExternalWithStdin: (@Sendable (String, String) -> Int32)? = nil,
         executeExternalWithOutput: CaptureExternal? = nil,
         captureExternal: CaptureExternal? = nil,
         streamExternal: StreamExternal? = nil,
         stdoutIsTerminal: Bool = false,
         canStreamExternalCommand: (@Sendable (String) -> Bool)? = nil,
         requiresOwnExternalPipelineStage: (@Sendable (String) -> Bool)? = nil,
         backgroundStreamExternal: StreamExternal? = nil,
         isLocallyCancelled: (@Sendable () -> Bool)? = nil,
         processHost: ProcessHost? = nil,
         sharesNativeSession: Bool = false,
         stdoutReaderClosed: CancellationToken? = nil,
         stdin: ShellInput? = nil,
         writeErrorOutput: (@Sendable (Data) -> Void)? = nil,
         writeOutput: @escaping @Sendable (Data) -> Void,
         readLine: @escaping @Sendable (String?, Bool) -> String?) {
        self.environment = environment
        self.cancellationToken = cancellationToken
        self.executeExternal = executeExternal
        self.executeExternalWithOutput = executeExternalWithOutput
        // Default: write stdin content to a temp file and use shell redirection
        self.executeExternalWithStdin = executeExternalWithStdin ?? { command, stdinContent in
            // Fallback: write here-doc to temp file, redirect stdin from it
            let tempFile = NSTemporaryDirectory() + "heredoc_\(ProcessInfo.processInfo.processIdentifier)_\(Int.random(in: 0...999999))"
            do {
                try stdinContent.write(toFile: tempFile, atomically: true, encoding: .utf8)
            } catch {
                return 1
            }
            defer { try? FileManager.default.removeItem(atPath: tempFile) }
            let fullCommand = "\(command) < \(tempFile)"
            return executeExternal(fullCommand)
        }
        // Default: fall back to executeExternal (output goes to terminal, returns empty)
        self.captureExternal = captureExternal ?? { command, _ in executeExternal(command) }
        self.streamExternal = streamExternal
        self.stdoutIsTerminal = stdoutIsTerminal
        self.canStreamExternalCommand = canStreamExternalCommand
        self.requiresOwnExternalPipelineStage = requiresOwnExternalPipelineStage
        self.backgroundStreamExternal = backgroundStreamExternal
        self.isLocallyCancelled = isLocallyCancelled
        self.writeOutput = writeOutput
        self.processHost = processHost
        self.sharesNativeSession = sharesNativeSession
        self.stdoutReaderClosed = stdoutReaderClosed
        self.writeErrorOutput = writeErrorOutput
        self.readLine = readLine
        if let stdin { installInput(stdin) }
    }

    /// Process hosts have no terminal input or string command fallback.
    convenience init(environment: ShellEnvironment, cancellationToken: CancellationToken,
                     io: ShellCommandIO, host: @escaping ProcessHost) {
        self.init(environment: environment, cancellationToken: cancellationToken,
                  executeExternal: { _ in 127 }, isLocallyCancelled: io.isCancelled,
                  processHost: host, sharesNativeSession: io.sharesNativeSession,
                  stdoutReaderClosed: io.stdoutReaderClosed, stdin: io.stdin, writeErrorOutput: io.stderr,
                  writeOutput: io.stdout, readLine: { _, _ in nil })
    }

    /// Swift opens process redirects and scripts itself. Apply the same
    /// Documents/bookmark checks that ios_system uses for checked opens.
    func canOpenFile(_ path: String) -> Bool {
        guard processHost != nil else { return true }
        ios_switchSession(IOSSystemSessionKey.key(for: environment.sessionID))
        return !path.utf8.contains(0) && ios_command_path_allowed(path)
    }

    // MARK: - Cancellation

    /// Check if the script has been cancelled. Throws `.cancelled` if so.
    func checkCancelled() throws {
        if cancellationToken.isCancelled || (isLocallyCancelled?() ?? false) {
            throw ShellError.cancelled
        }
    }

    // MARK: - Output Helpers

    func writeString(_ s: String) {
        emit(Data(s.utf8), to: writeOutput)
    }

    /// Raw bytes, for escapes like `\342` that build UTF-8 one byte at a time.
    func writeData(_ data: Data) {
        emit(data, to: writeOutput)
    }

    func writeLine(_ s: String) {
        // Pure LF: the terminal-bound writeOutput sink converts lone LF to
        // CRLF at the boundary, so captures/pipes/files receive clean LF.
        writeString(s + "\n")
    }

    /// Builtin diagnostics: honours `2>` / `2>&1` on the builtin.
    func writeErrorLine(_ s: String) {
        emit(Data((s + "\n").utf8), to: writeErrorOutput ?? writeOutput)
    }

    private func emit(_ data: Data, to sink: @Sendable (Data) -> Void) {
        sink(data)
        if outputThrottle.recordOutput(bytes: data.count) {
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    // MARK: - Command Substitution

    /// An assignment-only command returns its last substitution's status.
    private var lastSubstitutionStatus: Int32?

    /// Execute a command and capture its stdout as a string.
    /// Used for `$(cmd)` expansion.
    ///
    /// The substitution command is parsed and executed through the interpreter so
    /// that shell functions, variables, builtins, and compound constructs work
    /// inside `$(...)`.  External commands are routed through `captureExternal`
    /// so their output is also captured into the buffer.
    func executeCommandSubstitution(_ command: String) throws -> String {
        try checkCancelled()

        let tokenizer = ShellTokenizer(source: command)
        let parser = ShellParser(tokenizer: tokenizer)

        let capture = ShellCommandCapture()
        let inherited = isLocallyCancelled
        let stopped: @Sendable () -> Bool = { capture.exceededLimit || inherited?() == true }
        let collect: @Sendable (Data) -> Bool = { data in
            !stopped() && capture.append(data)
        }
        let captureCallback = captureExternal
        let ast: ShellCommand
        do {
            ast = try parser.parse()
        } catch {
            // A malformed quote must never fall through to a different parser.
            if processHost != nil || tokenizer.syntaxError != nil { throw error }
            if case ShellError.stackExhausted = error { throw error }
            let exitCode = captureCallback(command, collect)
            lastSubstitutionStatus = exitCode
            environment.setLastExitCode(exitCode)
            var result = normalizeCommandSubstitutionOutput(try capture.text())
            while result.hasSuffix("\n") { result.removeLast() }
            return result
        }

        let subInterp = ShellInterpreter(
            environment: environment,
            cancellationToken: cancellationToken,
            executeExternal: { cmd in captureCallback(cmd, collect) },
            captureExternal: captureExternal,
            canStreamExternalCommand: canStreamExternalCommand,
            requiresOwnExternalPipelineStage: requiresOwnExternalPipelineStage,
            isLocallyCancelled: stopped,
            processHost: processHost,
            sharesNativeSession: sharesNativeSession,
            stdin: activeRedirect.stdin,
            writeErrorOutput: writeErrorOutput,
            writeOutput: { data in _ = collect(data) },
            readLine: { _, _ -> String? in nil }
        )

        let exitCode = try environment.withSubshellState {
            do {
                return try subInterp.execute(ast)
            } catch ShellError.exitSignal(let status) {
                return status
            } catch ShellError.cancelled where capture.exceededLimit {
                throw ShellCommandCapture.overflow
            }
        }
        var result = normalizeCommandSubstitutionOutput(try capture.text())
        environment.setLastExitCode(exitCode)
        lastSubstitutionStatus = exitCode
        // POSIX: strip trailing newlines from command substitution
        while result.hasSuffix("\r\n") { result.removeLast(2) }
        while result.hasSuffix("\n") { result.removeLast() }
        return result
    }

    /// Evaluate an arithmetic expression.
    func evaluateArithmetic(_ expr: String) throws -> Int64 {
        try checkCancelled()
        return try ShellArithmeticEvaluator.evaluate(expr, environment: environment)
    }

    // MARK: - Pre-Routing Expansion

    /// Expand a simple command's words into final argv via the full AST path
    /// (`$()`, `$((...))`, backticks, variable/parameter expansion, POSIX
    /// field splitting, pathname expansion). Callers inspect argv[0] to decide
    /// whether it is safe to route the rebuilt command to a native handler,
    /// or whether execution should stay in the interpreter (shell functions,
    /// unknown commands, entries needing shell quoting).
    ///
    /// Returns nil for simple commands that should not be rebuilt (pre-command
    /// assignments, redirections, here-docs, or empty argv) — callers should
    /// fall back to full interpreter execution for those.
    func expandSimpleCommandArgv(_ simple: SimpleCommand) throws -> [String]? {
        guard !simple.needsCommandContext else { return nil }
        let argv = try expandCommandWords(simple.words)
        guard !argv.isEmpty else { return nil }
        return argv
    }

    // MARK: - Main Execution

    /// Execute an AST node and return its exit code.
    func execute(_ command: ShellCommand) throws -> Int32 {
        try checkCancelled()
        try ShellStack.check("command")

        switch command {
        case .simple(let cmd):
            let code = try executeSimple(cmd)
            try errexitCheck(code)
            return code

        case .pipeline(let commands):
            let code = try executePipeline(commands)
            try errexitCheck(code)
            return code

        case .andOr(let first, let links):
            return try executeAndOr(first, links)

        case .sequence(let commands):
            return try executeSequence(commands)

        case .ifCmd(let clause):
            guard let body = try selectedBranch(of: clause) else { return 0 }
            return try execute(body)

        case .forCmd(let clause):
            return try executeFor(clause)

        case .whileCmd(let clause):
            return try executeWhile(clause)

        case .untilCmd(let clause):
            return try executeUntil(clause)

        case .caseCmd(let clause):
            return try executeCase(clause)

        case .functionDef(let name, let body):
            environment.defineFunction(name, body: body)
            return 0

        case .subshell(let cmd):
            return try executeSubshell(cmd)

        case .braceGroup(let cmd):
            return try execute(cmd)

        case .negation(let cmd):
            let code = try withErrexitSuppressed { try execute(cmd) }
            let result: Int32 = code == 0 ? 1 : 0
            environment.setLastExitCode(result)
            return result

        case .doubleBracket(let tokens):
            let code = try executeDoubleBracket(tokens)
            environment.setLastExitCode(code)
            try errexitCheck(code)
            return code

        case .background(let cmd):
            if processHost != nil {
                throw ShellError.unsupported("detached jobs in a process request. Use the host's background option instead of &")
            }
            return try launchBackgroundJob(cmd)
        }
    }

    private func executeSubshell(_ cmd: ShellCommand) throws -> Int32 {
        let status = try environment.withSubshellState {
            environment.pushScope()
            do {
                return try execute(cmd)
            } catch ShellError.exitSignal(let code) {
                return code
            }
        }
        environment.setLastExitCode(status)
        try errexitCheck(status)
        return status
    }

    // MARK: - Simple Command Execution

    private func expandAssignment(_ rawValue: String) throws -> String {
        try environment.expandScalarWord(
            ShellParser(tokenizer: ShellTokenizer(source: "")).parseShellWord(from: rawValue),
            interpreter: self
        )
    }

    private func executeAssignments(_ assignments: [(String, String)]) throws -> Int32 {
        lastSubstitutionStatus = nil
        for (name, rawValue) in assignments {
            environment.setVariable(name, value: try expandAssignment(rawValue))
        }
        let status = lastSubstitutionStatus ?? 0
        environment.setLastExitCode(status)
        return status
    }

    /// Later assignments can refer to earlier ones. Restore the outer
    /// bindings even when expansion or a builtin throws.
    private func withCommandAssignments<T>(
        _ assignments: [(String, String)],
        _ body: () throws -> T
    ) throws -> T {
        guard !assignments.isEmpty else { return try body() }
        let saved = environment.snapshotCommandAssignments()
        defer { environment.setCommandAssignments(saved) }
        var current = saved
        for (name, rawValue) in assignments {
            current[name] = try expandAssignment(rawValue)
            environment.setCommandAssignments(current)
        }
        return try body()
    }

    static func commandPrefix(_ values: [String: String]) throws -> String {
        var prefix = ""
        for name in values.keys.sorted() {
            guard Self.isValidShellIdentifier(name), let value = values[name] else {
                throw ShellError.unsupported("invalid environment variable name")
            }
            prefix += "\(name)=\(posixShellEscapeForIOSSystem(value)) "
        }
        return prefix
    }

    private func executeSimple(_ cmd: SimpleCommand) throws -> Int32 {
        try checkCancelled()

        // If no words, just process assignments
        if cmd.words.isEmpty {
            return try executeAssignments(cmd.assignments)
        }

        let expandedWords = try expandCommandWords(cmd.words)

        guard let commandName = expandedWords.first, !commandName.isEmpty else {
            environment.setLastExitCode(0)
            return 0
        }

        // `set -x` trace
        if environment.options.xtrace {
            writeErrorLine("+ " + expandedWords.joined(separator: " "))
        }

        // Check for shell functions
        if let funcBody = environment.getFunction(commandName) {
            func call() throws -> Int32 {
                try executeFunction(commandName, args: Array(expandedWords.dropFirst()), body: funcBody)
            }
            // Keep the context wrapper off the stack during plain recursion.
            let status = try cmd.needsCommandContext
                ? withCommandContext(cmd, commandName: commandName, call) : call()
            environment.setLastExitCode(status)
            return status
        }

        return try dispatchCommand(cmd, name: commandName, words: expandedWords)
    }

    // Keep the process, redirect and external command setup off the stack
    // during recursive shell function calls.
    private func dispatchCommand(_ cmd: SimpleCommand, name: String, words: [String]) throws -> Int32 {
        var expandedWords = words
        var commandName = name
        // command bypasses functions but still uses the current interpreter
        // for builtins (notably cd and read). -v is a host discovery query.
        if processHost != nil {
            while commandName == "command", expandedWords.dropFirst().first != "-v" {
                let args = expandedWords.dropFirst()
                let words = args.first == "--" ? args.dropFirst() : args
                guard let name = words.first, !name.isEmpty, !name.hasPrefix("-") else {
                    environment.setLastExitCode(2)
                    return 2
                }
                expandedWords = Array(words)
                commandName = name
            }
        }

        // A byte-stream host can use the same redirects as builtins, even
        // for commands that never pass through ios_system (e.g. SSH).
        let builtin = ShellBuiltins.lookup(commandName)
        var processHost = self.processHost
        #if !CHINA_BUILD
        if processHost == nil, commandName == "ssh" || commandName == "scp",
           !stdoutIsTerminal || activeRedirect.isActive || cmd.hasRedirections {
            processHost = LocalShellProcess.dispatchClient
        }
        #endif
        #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
        if processHost == nil, WasmToolRunner.handles(expandedWords) { processHost = WasmToolRunner.dispatch }
        #endif
        if builtin != nil || processHost != nil {
            let args = Array(expandedWords.dropFirst())

            let exitCode = try withCommandContext(cmd, commandName: commandName) {
                if let builtin { return try builtin(args, environment, self) }
                guard let processHost else { return 127 }
                let token = cancellationToken
                let local = isLocallyCancelled
                let io = ShellCommandIO(
                    stdin: activeRedirect.stdin, stdout: writeOutput, stderr: writeErrorOutput ?? writeOutput,
                    isCancelled: { token.isCancelled || local?() == true }, sharesNativeSession: sharesNativeSession,
                    stdoutReaderClosed: activeRedirect.stdoutRedirected ? nil : stdoutReaderClosed
                )
                return try processHost(expandedWords, environment, io)
            }

            environment.setLastExitCode(exitCode)

            // Fire ERR trap on non-zero exit (with reentrancy guard)
            if exitCode != 0, !inErrTrap, let errTrap = trapRegistry.getHandler(for: .err) {
                inErrTrap = true
                _ = try? execute(errTrap)
                inErrTrap = false
            }

            return exitCode
        }

        // Isolated externals (e.g. WASM) with redirections must have their
        // redirections handled at the interpreter level. ios_system can't run
        // the underlying binary, so the usual path — appending `> file` to the
        // command and letting ios_system parse it — fails with "command not
        // found". Open the files here and wire them into `streamExternal`,
        // which the host routes to its in-app runtime.
        if !cmd.redirections.isEmpty,
           let streamExternalImpl = streamExternal,
           let requiresOwnStage = requiresOwnExternalPipelineStage {
            let bareCommand = expandedWords.map { shellEscape($0) }.joined(separator: " ")
            if requiresOwnStage(bareCommand) {
                return try executeIsolatedExternalWithRedirections(
                    bareCommand: bareCommand,
                    assignments: cmd.assignments,
                    redirections: cmd.redirections,
                    heredocContent: cmd.heredocContent,
                    heredocQuoted: cmd.heredocQuoted,
                    streamExternal: streamExternalImpl
                )
            }
        }

        // A logical `cd` in an isolated context (background job, pipeline
        // stage) can't move the child's physical cwd — ios_system's working
        // directory is process-wide, so running the command would silently
        // use the foreground directory. Refuse with a clear error instead.
        if environment.isIsolatedContext,
           let logicalPwd = environment.getVariable("PWD"),
           let physicalNS = ios_getLogicalPWD(IOSSystemSessionKey.key(for: environment.sessionID)),
           (physicalNS as String) != logicalPwd {
            writeLine("sh: \(commandName): external commands cannot run after cd in a background job or pipeline stage (working directory is process-wide on iOS)")
            environment.setLastExitCode(1)
            return 1
        }

        // External command: reconstruct command string with redirections
        var fullCommand = expandedWords.map { shellEscape($0) }.joined(separator: " ")

        // Append redirections (skip heredoc ops — handled via stdin pipe)
        for redir in cmd.redirections {
            if redir.op == .heredocOp || redir.op == .heredocStripOp { continue }
            fullCommand += " " + reconstructRedirection(redir)
        }

        // Foreground exports already live in this tab. Isolated jobs pass
        // their own exports alongside the temporary assignments.
        let prefix = try withCommandAssignments(cmd.assignments) {
            try Self.commandPrefix(environment.isIsolatedContext
                ? environment.snapshotChildProcessEnvironment()
                : environment.snapshotCommandAssignments())
        }

        // If there's here-doc content, pipe it to stdin.
        // Unquoted here-docs (heredocQuoted == false) undergo variable expansion;
        // quoted here-docs are passed through literally (POSIX spec).
        let exitCode: Int32
        let heredocText: String?
        if let heredocContent = cmd.heredocContent {
            heredocText = cmd.heredocQuoted == true ? heredocContent : try expandHeredocContent(heredocContent)
        } else {
            heredocText = nil
        }
        if activeRedirect.isActive {
            exitCode = executeExternalUnderBuiltinRedirect(fullCommand, environmentPrefix: prefix,
                                                           redirections: cmd.redirections, stdinText: heredocText)
        } else if let expandedContent = heredocText {
            exitCode = executeExternalWithStdin(prefix + fullCommand, expandedContent)
        } else {
            exitCode = executeExternal(prefix + fullCommand)
        }

        environment.setLastExitCode(exitCode)

        // Fire ERR trap on non-zero exit from external commands (with reentrancy guard)
        if exitCode != 0, !inErrTrap, let errTrap = trapRegistry.getHandler(for: .err) {
            inErrTrap = true
            _ = try? execute(errTrap)
            inErrTrap = false
        }

        return exitCode
    }

    // MARK: - Pipeline Execution

    private enum PipelineStage: Sendable {
        case shell(ShellCommand)
        case external([ShellCommand])
    }

    /// Execute an isolated external command (e.g. WASM) whose redirections
    /// must be honoured inside the interpreter — the host's `streamExternal`
    /// callback can't see `> file` in the command string because the
    /// underlying binary isn't run via ios_system. Supports `>`, `>>`, `<`,
    /// and here-doc stdin. Other redirection forms (`2>`, `2>&1`, `>&N`) are
    /// rejected with an error.
    private func executeIsolatedExternalWithRedirections(
        bareCommand: String,
        assignments: [(String, String)],
        redirections: [Redirection],
        heredocContent: String?,
        heredocQuoted: Bool?,
        streamExternal: StreamExternal
    ) throws -> Int32 {
        let prefix = try withCommandAssignments(assignments) {
            try Self.commandPrefix(environment.snapshotChildProcessEnvironment())
        }

        // Resolve & open redirection targets.
        var openedFDs: [Int32] = []
        var inputFD: Int32 = -1
        var outputFD: Int32 = -1
        defer { for fd in openedFDs { close(fd) } }

        for redir in redirections {
            if redir.op == .heredocOp || redir.op == .heredocStripOp { continue }
            let target = try expandRedirectionTarget(redir.target)
            switch redir.op {
            case .outputTo:
                let fd = open(target, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
                guard fd >= 0 else {
                    writeString("sh: \(target): \(String(cString: strerror(errno)))\n")
                    environment.setLastExitCode(1)
                    return 1
                }
                openedFDs.append(fd)
                outputFD = fd
            case .appendTo:
                let fd = open(target, O_WRONLY | O_CREAT | O_APPEND, 0o644)
                guard fd >= 0 else {
                    writeString("sh: \(target): \(String(cString: strerror(errno)))\n")
                    environment.setLastExitCode(1)
                    return 1
                }
                openedFDs.append(fd)
                outputFD = fd
            case .inputFrom:
                let fd = open(target, O_RDONLY)
                guard fd >= 0 else {
                    writeString("sh: \(target): \(String(cString: strerror(errno)))\n")
                    environment.setLastExitCode(1)
                    return 1
                }
                openedFDs.append(fd)
                inputFD = fd
            default:
                writeString("sh: \(bareCommand): unsupported redirection for isolated external\n")
                environment.setLastExitCode(1)
                return 1
            }
        }

        // Build inputProvider: heredoc (single-shot) takes precedence over
        // `<` file redirection, matching the ordering in the existing path.
        let inputProvider: ShellInput?
        if let heredocContent {
            let expanded: String
            if heredocQuoted == true {
                expanded = heredocContent
            } else {
                expanded = try expandHeredocContent(heredocContent)
            }
            inputProvider = ShellInput(Data(expanded.utf8))
        } else if inputFD >= 0 {
            let capturedFD = inputFD
            inputProvider = ShellInput {
                var buf = [UInt8](repeating: 0, count: 8192)
                let n = buf.withUnsafeMutableBufferPointer { bp -> Int in
                    guard let base = bp.baseAddress else { return -1 }
                    return read(capturedFD, base, 8192)
                }
                if n <= 0 { return nil }
                return Data(bytes: buf, count: n)
            }
        } else {
            inputProvider = nil
        }

        // Build outputSink: when `>` / `>>` is present, write straight to the
        // file fd; otherwise hand bytes to the interpreter's own writeOutput
        // (terminal). The fd write loop handles partial writes and EINTR.
        let outputSink: @Sendable (Data) -> Bool
        if outputFD >= 0 {
            let capturedFD = outputFD
            outputSink = { data in
                Self.writeAll(data, to: capturedFD)
                return true
            }
        } else {
            let outerWriteOutput = self.writeOutput
            outputSink = { data in
                outerWriteOutput(data)
                return true
            }
        }

        let exitCode = streamExternal(prefix + bareCommand, inputProvider, outputFD >= 0 ? nil : stdoutReaderClosed, outputSink)
        environment.setLastExitCode(exitCode)

        if exitCode != 0, !inErrTrap, let errTrap = trapRegistry.getHandler(for: .err) {
            inErrTrap = true
            _ = try? execute(errTrap)
            inErrTrap = false
        }
        return exitCode
    }

    // MARK: - Builtin Redirections

    /// Expand a redirection target the way `reconstructRedirection` does, then
    /// join a relative result to the session's PWD rather than the
    /// process-global cwd, which can belong to another tab. Expansion errors
    /// (`set -u`) propagate; a quoted `~` is never expanded a second time.
    private func expandRedirectionTarget(_ raw: String) throws -> String {
        resolveRedirectionPath(try expandRedirectionWord(raw))
    }

    private func expandRedirectionWord(_ raw: String) throws -> String {
        let word = ShellParser(tokenizer: ShellTokenizer(source: "")).parseShellWord(from: raw)
        return try environment.expandScalarWord(word, interpreter: self)
    }

    private func resolveRedirectionPath(_ expanded: String) -> String {
        environment.resolveFileOperand(expanded)
    }

    /// Write all of `data` to `fd`, retrying partial writes and EINTR.
    /// Returns false when a write fails.
    @discardableResult
    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n; continue }
                if n < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }
    }

    /// A redirection's open file. Closed when the last closure holding it is
    /// released, so a background job started under `> log` keeps a valid fd.
    private final class RedirectFile: @unchecked Sendable {
        let fd: Int32
        private let lock = UnfairLock()
        private var failed = false
        init(fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        func write(_ data: Data) {
            if !ShellInterpreter.writeAll(data, to: fd) { lock.withLock { failed = true } }
        }
        var writeFailed: Bool { lock.withLock { failed } }

        func readChunk() -> Data? {
            var buf = [UInt8](repeating: 0, count: 8192)
            let n = buf.withUnsafeMutableBufferPointer { bp -> Int in
                guard let base = bp.baseAddress else { return -1 }
                return read(fd, base, 8192)
            }
            return n > 0 ? Data(buf[0..<n]) : nil
        }
    }

    private func installInput(_ input: ShellInput) {
        activeRedirect.stdin = input
        readLine = { _, _ in input.readLine() }
    }

    /// Functions, builtins and stream-based clients share the same ordering.
    /// Avoid allocating redirection state on every unredirected function call.
    private func withCommandContext(
        _ cmd: SimpleCommand, commandName: String, _ body: () throws -> Int32
    ) throws -> Int32 {
        if !cmd.hasRedirections {
            return try withCommandAssignments(cmd.assignments, body)
        }
        return try withBuiltinRedirections(cmd, commandName: commandName) {
            try withCommandAssignments(cmd.assignments, body)
        }
    }

    /// Run a builtin with its redirections applied to the interpreter's
    /// stdout, stderr, and stdin sinks, restoring them on every exit path.
    /// Redirections apply left to right, so `> f 2>&1` and `2>&1 > f` differ.
    /// A target that can't be opened fails the command with status 1.
    private func withBuiltinRedirections(_ cmd: SimpleCommand,
                                         commandName: String,
                                         _ body: () throws -> Int32) throws -> Int32 {
        var stdout = writeOutput
        var stderr = writeErrorOutput ?? writeOutput
        var stdin: ShellInput?
        var state = activeRedirect

        let discard: @Sendable (Data) -> Void = { _ in }
        func fileSink(_ file: RedirectFile) -> @Sendable (Data) -> Void {
            { data in file.write(data) }
        }
        func fail(_ message: String) -> Int32 {
            stderr(Data("sh: \(message)\n".utf8))
            return 1
        }
        func openPath(_ path: String, _ flags: Int32) -> RedirectFile? {
            guard canOpenFile(path) else {
                _ = fail("\(path): cannot open in the local shell")
                return nil
            }
            let fd = open(path, flags, 0o644)
            guard fd >= 0 else {
                _ = fail("\(path): \(String(cString: strerror(errno)))")
                return nil
            }
            let file = RedirectFile(fd: fd)
            if flags & O_WRONLY != 0 { state.files.append(file) }
            return file
        }
        // `2>&1 > out`: stderr keeps the stdout it was duplicated from, so a
        // later stdout change pins the child's stderr to that earlier target.
        func setStdout(_ sink: @escaping @Sendable (Data) -> Void) {
            if case .native("2>&1")? = state.stderr {
                state.stderr = state.stdoutRedirected ? .sink(stdout) : nil
            }
            stdout = sink
            state.stdoutRedirected = true
        }
        func outputTarget(_ path: String, flags: Int32) -> (@Sendable (Data) -> Void)? {
            // Device aliases duplicate the descriptor as it stands at this
            // point in the redirect list. Never open the app's own stdio.
            if processHost != nil {
                switch path {
                case "/dev/stdout", "/dev/fd/1": return stdout
                case "/dev/stderr", "/dev/fd/2": return stderr
                default: break
                }
            }
            guard let file = openPath(path, flags) else { return nil }
            return fileSink(file)
        }
        func redirectStdoutToFile(_ path: String, bothStreams: Bool) -> Bool {
            guard let sink = outputTarget(path, flags: O_WRONLY | O_CREAT | O_TRUNC) else { return false }
            setStdout(sink)
            if bothStreams {
                stderr = stdout
                state.stderr = .native("2>&1")
            }
            return true
        }

        for redir in cmd.redirections {
            switch redir.op {
            case .heredocOp, .heredocStripOp:
                continue
            case .outputTo, .appendTo, .errorTo, .errorAppendTo:
                let append = redir.op == .appendTo || redir.op == .errorAppendTo
                let flags = O_WRONLY | O_CREAT | (append ? O_APPEND : O_TRUNC)
                let path = try expandRedirectionTarget(redir.target)
                guard let sink = outputTarget(path, flags: flags) else { return 1 }
                if redir.op == .errorTo || redir.op == .errorAppendTo {
                    stderr = sink
                    state.stderr = .sink(stderr)
                } else {
                    setStdout(sink)
                }
            case .mergeStderrStdout:
                switch redir.target {
                case "1": stderr = stdout; state.stderr = .native("2>&1")
                case "2": break
                case "-": stderr = discard; state.stderr = .native("2>/dev/null")
                default: return fail("\(commandName): unsupported redirection 2>&\(redir.target)")
                }
            case .duplicateOutput:
                // `>&N` is a descriptor once expanded (`>&$fd` too); only a
                // non-numeric word is the `>& file` spelling of `&> file`.
                let target = try expandRedirectionWord(redir.target)
                switch target {
                case "1": break
                case "2": setStdout(stderr)
                case "-": setStdout(discard)
                case _ where !target.isEmpty && target.allSatisfy(\.isNumber):
                    return fail("\(target): bad file descriptor")
                default:
                    guard redirectStdoutToFile(resolveRedirectionPath(target), bothStreams: true) else { return 1 }
                }
            case .outputAndError:
                let path = try expandRedirectionTarget(redir.target)
                guard redirectStdoutToFile(path, bothStreams: true) else { return 1 }
            case .inputFrom:
                let path = try expandRedirectionTarget(redir.target)
                guard let file = openPath(path, O_RDONLY) else { return 1 }
                stdin = ShellInput { file.readChunk() }
            case .duplicateInput:
                guard redir.target == "0" else {
                    return fail("\(commandName): unsupported redirection <&\(redir.target)")
                }
            }
        }

        if let heredocContent = cmd.heredocContent {
            let expanded = cmd.heredocQuoted == true ? heredocContent : try expandHeredocContent(heredocContent)
            stdin = ShellInput(Data(expanded.utf8))
        }

        let savedOutput = writeOutput
        let savedErrorOutput = writeErrorOutput
        let savedReadLine = readLine
        let savedRedirect = activeRedirect
        defer {
            writeOutput = savedOutput
            writeErrorOutput = savedErrorOutput
            readLine = savedReadLine
            activeRedirect = savedRedirect
        }
        writeOutput = stdout
        writeErrorOutput = stderr
        activeRedirect = state
        if let stdin { installInput(stdin) }
        let status = try body()
        if status == 0, state.files.contains(where: \.writeFailed) {
            (savedErrorOutput ?? savedOutput)(Data("sh: \(commandName): write error\n".utf8))
            return 1
        }
        return status
    }

    /// An external command run inside a builtin with redirections
    /// (`eval 'cat' < in > out 2> err`): it reads the builtin's stdin, writes
    /// to the redirected stdout sink, and inherits stderr before its own
    /// redirects are applied by ios_system. Streaming stops once a redirect
    /// write fails. The command's own redirects take precedence.
    private func executeExternalUnderBuiltinRedirect(_ command: String,
                                                     environmentPrefix: String,
                                                     redirections: [Redirection],
                                                     stdinText: String?) -> Int32 {
        let state = activeRedirect
        let ownsStdin = stdinText != nil || redirections.contains { $0.op == .inputFrom }

        // Route the original native stdout stream even when the child later
        // replaces stdout. Earlier copies such as 2>&1 still write to that
        // inherited stream; explicit native file redirects bypass this sink.
        let routeStdout = state.stdoutRedirected
        let inheritedStderr = state.stderr

        var command = command
        var stderrCopy: (path: String, sink: @Sendable (Data) -> Void)?
        // Inheritance precedes every explicit redirect, including descriptor
        // copies and >& file. Do not re-expand targets to classify ownership.
        switch inheritedStderr {
        case .native(let spelling):
            command = spelling + " " + command
        case .sink(let sink):
            // Native checked opens enforce the mini-root. Prefer app temp,
            // then writable Documents, then cwd for hosts with a custom root.
            // Reserve the private file before running any child code.
            ios_switchSession(IOSSystemSessionKey.key(for: environment.sessionID))
            let directories = [NSTemporaryDirectory(), URL.documentsDirectory.path,
                               environment.resolveFileOperand(".")]
            var path: String?
            var failure = EACCES
            for directory in directories {
                let candidate = (directory as NSString)
                    .appendingPathComponent(".rootshell-stderr-\(UUID().uuidString)")
                guard ios_command_path_allowed(candidate) else { failure = errno; continue }
                let fd = open(candidate, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard fd >= 0 else { failure = errno; continue }
                close(fd)
                path = candidate
                break
            }
            guard let path else {
                (writeErrorOutput ?? writeOutput)(Data("sh: cannot prepare stderr redirection: \(String(cString: strerror(failure)))\n".utf8))
                return 1
            }
            command = "2> " + shellEscape(path) + " " + command
            stderrCopy = (path, sink)
        case nil:
            break
        }
        // ios_system recognizes assignment prefixes before parsing redirects.
        command = environmentPrefix + command
        defer {
            if let stderrCopy {
                if let data = FileManager.default.contents(atPath: stderrCopy.path), !data.isEmpty {
                    stderrCopy.sink(data)
                }
                try? FileManager.default.removeItem(atPath: stderrCopy.path)
            }
        }

        let stdinSource: ShellInput?
        if let stdinText {
            stdinSource = ShellInput(Data(stdinText.utf8))
        } else {
            stdinSource = ownsStdin ? nil : state.stdin
        }

        guard routeStdout || stdinSource != nil else {
            return executeExternal(command)
        }

        let sink = writeOutput
        let files = state.files
        let forward: @Sendable (Data) -> Bool = { data in
            sink(data)
            return !files.contains(where: \.writeFailed)
        }
        if stdinSource == nil, let executeExternalWithOutput {
            return executeExternalWithOutput(command, forward)
        }
        if let streamExternal, canStreamExternalCommand?(command) ?? true {
            return streamExternal(command, stdinSource, state.stdoutRedirected ? nil : stdoutReaderClosed, forward)
        }
        // Native handlers (ssh, …) can't stream; the background executor runs
        // them without native routing and still forwards stdin and raw bytes.
        if let backgroundStreamExternal {
            return backgroundStreamExternal(command, stdinSource, state.stdoutRedirected ? nil : stdoutReaderClosed, forward)
        }
        if let stdinText { return executeExternalWithStdin(command, stdinText) }
        return captureExternal(command, forward)
    }

    /// Execute a pipeline of commands connected by `|`.
    ///
    /// Pure shell-native pipelines run concurrently with bounded in-memory pipes.
    /// External-command stages also run concurrently, streaming their stdout into
    /// the same bounded pipes so downstream stages see data as it is produced.
    ///
    /// Non-last stages always run with isolated environments so shell-side
    /// effects do not leak. The final stage inherits the parent environment,
    /// matching shell behavior such as `cmd | while read line; do VAR=val; done`.
    private func executePipeline(_ commands: [ShellCommand]) throws -> Int32 {
        try checkCancelled()

        // Fast path: single command, no pipeline
        if commands.count == 1 {
            return try execute(commands[0])
        }

        guard let stages = try buildPipelineStages(commands) else {
            throw ShellError.unsupported("pipeline contains a command that cannot participate in a native shell pipeline")
        }

        let hasExternalStages = stages.contains { stage in
            if case .external = stage {
                return true
            }
            return false
        }
        if hasExternalStages, streamExternal == nil {
            throw ShellError.unsupported("pipelines with external commands")
        }

        let lastExitCode = try PipelineStageBudget.withStages(stages.count) { try executeConcurrentPipeline(stages) }
        environment.setLastExitCode(lastExitCode)
        return lastExitCode
    }

    private func buildPipelineStages(_ commands: [ShellCommand]) throws -> [PipelineStage]? {
        // Each stage expands exactly once and dispatches through the same
        // argv host. Never flatten native commands into an ios_system pipe.
        if processHost != nil { return commands.map { .shell($0) } }
        var stages: [PipelineStage] = []
        var pendingExternal: [ShellCommand] = []

        func flushPendingExternal() {
            guard !pendingExternal.isEmpty else { return }
            stages.append(.external(pendingExternal))
            pendingExternal.removeAll()
        }

        for command in commands {
            #if !CHINA_BUILD
            if case .simple(let simple) = command, let word = simple.words.first,
               let name = staticWordText(word), name == "ssh" || name == "scp" {
                flushPendingExternal()
                stages.append(.shell(command))
                continue
            }
            #endif
            if try canRunWithoutExternal(command) {
                flushPendingExternal()
                stages.append(.shell(command))
                continue
            }

            guard try canSerializeAsExternalStage(command) else {
                return nil
            }

            // If the host marks this command as needing isolation (e.g. WASM —
            // its rendered string can't be a multi-command `a | b` because the
            // host would pass the joined string as a single argv), flush any
            // pending bundle first and add this command as its own stage.
            if let requiresOwnStage = requiresOwnExternalPipelineStage,
               let rendered = try? renderExternalSimpleCommand(command),
               requiresOwnStage(rendered) {
                flushPendingExternal()
                stages.append(.external([command]))
                continue
            }

            pendingExternal.append(command)
        }

        flushPendingExternal()
        return stages
    }

    private func executeConcurrentPipeline(
        _ stages: [PipelineStage]
    ) throws -> Int32 {
        let inherited = isLocallyCancelled
        let stageCount = stages.count
        var pipes: [BlockingPipeBuffer] = []
        for _ in 0..<(stageCount - 1) {
            pipes.append(BlockingPipeBuffer(cancellationToken: cancellationToken, isLocallyCancelled: inherited))
        }

        // Each stage writes only its own index and group.wait() below is the
        // barrier, so the raw pointer is safe to share across the stage queues.
        nonisolated(unsafe) let exitCodes = UnsafeMutablePointer<Int32>.allocate(capacity: stageCount)
        exitCodes.initialize(repeating: 0, count: stageCount)
        defer { exitCodes.deallocate() }

        let outerExecuteExternal = self.executeExternal
        let outerExecuteExternalWithStdin = self.executeExternalWithStdin
        let outerCaptureExternal = self.captureExternal
        let outerWriteOutput = self.writeOutput
        let outerReadLine = self.readLine
        let processHost = self.processHost
        let outerError = writeErrorOutput
        let outerInput = activeRedirect.stdin
        let terminalOutput = stdoutIsTerminal && !activeRedirect.stdoutRedirected
        let outerReaderClosed = activeRedirect.stdoutRedirected ? nil : stdoutReaderClosed
        let env = self.environment
        let token = self.cancellationToken
        let streamExternal = self.streamExternal
        let canStreamExternalCommand = self.canStreamExternalCommand
        let requiresOwnExternalPipelineStage = self.requiresOwnExternalPipelineStage

        // A child shell may use a private cwd when its peers are simple
        // builtins. Treat dynamic names, eval, source and compound stages
        // conservatively. Never expand commands while classifying them.
        let nativeStages = try stages.indices.filter { index in
            guard processHost != nil else { return false }
            guard case .shell(.simple(let simple)) = stages[index],
                  let first = simple.words.first, let name = staticWordText(first),
                  !["eval", "source", "."].contains(name), environment.getFunction(name) == nil,
                  ShellBuiltins.lookup(name) != nil else { return true }
            return try !canRunWithoutExternal(.simple(simple))
        }

        let group = DispatchGroup()

        for index in 0..<stageCount {
            let stage = stages[index]
            let isFirst = (index == 0)
            let isLast = (index == stageCount - 1)
            let upstream: BlockingPipeBuffer? = isFirst ? nil : pipes[index - 1]
            let downstream: BlockingPipeBuffer? = isLast ? nil : pipes[index]
            let stageEnvironment = isLast ? env : env.makeIsolatedCopy()
            let stageCancellation = CancellationToken()
            let stageStopped: @Sendable () -> Bool = {
                stageCancellation.isCancelled || inherited?() == true
            }
            let sharesSession = sharesNativeSession || nativeStages.count > 1
                || (nativeStages.first != nil && nativeStages.first != index)

            group.enter()
            let stageQueue = DispatchQueue(
                label: "com.rootshell.pipeline.stage\(index)",
                qos: .userInitiated
            )

            stageQueue.async {
                defer {
                    if processHost != nil { ios_releaseCurrentSession() }
                    // Signal pipe ends so peers can unblock
                    downstream?.closeWrite()
                    upstream?.closeRead()
                    group.leave()
                }

                do {
                    let input = upstream.map { pipe in ShellInput { pipe.read(upTo: 8192) } } ?? outerInput
                    switch stage {
                    case .shell(let command):
                        let stageInterp = ShellInterpreter(
                            environment: stageEnvironment,
                            cancellationToken: token,
                            executeExternal: { cmd in outerExecuteExternal(cmd) },
                            executeExternalWithStdin: { cmd, stdinContent in
                                outerExecuteExternalWithStdin(cmd, stdinContent)
                            },
                            captureExternal: outerCaptureExternal,
                            streamExternal: streamExternal,
                            canStreamExternalCommand: canStreamExternalCommand,
                            requiresOwnExternalPipelineStage: requiresOwnExternalPipelineStage,
                            isLocallyCancelled: stageStopped,
                            processHost: processHost,
                            sharesNativeSession: sharesSession,
                            stdoutReaderClosed: downstream?.readerClosed ?? outerReaderClosed,
                            stdin: input,
                            writeErrorOutput: outerError,
                            writeOutput: { [downstream] data in
                                if isLast {
                                    outerWriteOutput(data)
                                } else if downstream?.write(data) == false {
                                    stageCancellation.cancel()
                                }
                            },
                            readLine: outerReadLine
                        )
                        exitCodes[index] = try stageInterp.execute(command)

                    case .external(let segment):
                        guard let streamExternal else {
                            throw ShellError.unsupported("pipelines with external commands")
                        }

                        let renderer = ShellInterpreter(
                            environment: stageEnvironment,
                            cancellationToken: token,
                            executeExternal: { _ in 1 },
                            executeExternalWithStdin: { _, _ in 1 },
                            captureExternal: { _, _ in 1 },
                            canStreamExternalCommand: canStreamExternalCommand,
                            requiresOwnExternalPipelineStage: requiresOwnExternalPipelineStage,
                            isLocallyCancelled: stageStopped,
                            writeOutput: { _ in },
                            readLine: { _, _ -> String? in nil }
                        )
                        let childEnvironment = stageEnvironment.snapshotChildProcessEnvironment()
                        let commandString = try renderer.renderExternalPipelineSegment(
                            segment,
                            inheritedEnvironment: childEnvironment,
                            terminalOutput: terminalOutput && downstream == nil
                        )
                        exitCodes[index] = streamExternal(commandString, input, downstream?.readerClosed ?? outerReaderClosed) { chunk in
                            if stageStopped() { return false }
                            if let downstream {
                                if !downstream.write(chunk) {
                                    stageCancellation.cancel()
                                    return false
                                }
                            } else {
                                outerWriteOutput(chunk)
                            }
                            return !stageStopped()
                        }
                    }
                } catch ShellError.cancelled {
                    exitCodes[index] = stageCancellation.isCancelled ? 141 : 130
                } catch ShellError.exitSignal(let status) {
                    exitCodes[index] = status
                } catch {
                    outerError?(Data("sh: \(error.localizedDescription)\n".utf8))
                    exitCodes[index] = 1
                }
            }
        }

        group.wait()

        var lastExitCode = exitCodes[stageCount - 1]
        if environment.options.pipefail, lastExitCode == 0 {
            for i in (0..<stageCount).reversed() where exitCodes[i] != 0 {
                lastExitCode = exitCodes[i]
                break
            }
        }
        environment.setLastExitCode(lastExitCode)
        return lastExitCode
    }

    private func canSerializeAsExternalStage(_ command: ShellCommand) throws -> Bool {
        guard case .simple(let simple) = command else { return false }
        guard !simple.words.isEmpty else { return false }
        guard simple.heredocContent == nil else { return false }
        guard simple.assignments.allSatisfy({ rawWordCanRunWithoutExternal($0.1) }) else { return false }
        guard try simple.words.allSatisfy(wordCanRunWithoutExternal) else { return false }
        guard simple.redirections.allSatisfy({ $0.op != .heredocOp && $0.op != .heredocStripOp && rawWordCanRunWithoutExternal($0.target) }) else {
            return false
        }
        guard let commandName = ((try? resolvedCommandName(for: simple.words[0])) ?? nil),
              !commandName.isEmpty else {
            return false
        }
        guard ShellBuiltins.lookup(commandName) == nil else { return false }
        guard environment.getFunction(commandName) == nil else { return false }
        if let canStreamExternalCommand {
            do {
                let rendered = try renderExternalSimpleCommand(simple)
                guard canStreamExternalCommand(rendered) else { return false }
            } catch {
                return false
            }
        }
        return true
    }

    private func renderExternalPipelineSegment(
        _ commands: [ShellCommand],
        inheritedEnvironment: [String: String] = [:],
        terminalOutput: Bool
    ) throws -> String {
        try commands.enumerated().map { index, command in
            try renderExternalSimpleCommand(command, inheritedEnvironment: inheritedEnvironment,
                                            terminalOutput: terminalOutput && index == commands.count - 1)
        }
            .joined(separator: " | ")
    }

    // Internal: also used by the background-job gate (ShellJobs.swift).
    func renderExternalSimpleCommand(
        _ command: ShellCommand,
        inheritedEnvironment: [String: String] = [:],
        terminalOutput: Bool = false
    ) throws -> String {
        guard case .simple(let simple) = command else {
            throw ShellError.unsupported("external pipeline stage")
        }
        return try renderExternalSimpleCommand(simple, inheritedEnvironment: inheritedEnvironment, terminalOutput: terminalOutput)
    }

    private func renderExternalSimpleCommand(
        _ cmd: SimpleCommand,
        inheritedEnvironment: [String: String] = [:],
        terminalOutput: Bool = false
    ) throws -> String {
        var expandedWords = try expandCommandWords(cmd.words)
        var parts: [String] = []

        let prefix = try withCommandAssignments(cmd.assignments) {
            let values = inheritedEnvironment.merging(environment.snapshotCommandAssignments()) { _, new in new }
            // The streamed pipeline uses a pipe even for the final display
            // sink, so jq's ios_isatty check cannot see the terminal. Its
            // explicit -M/--monochrome-output takes precedence over -C.
            if terminalOutput, expandedWords.first == "jq",
               !cmd.redirections.contains(where: { [.outputTo, .appendTo, .duplicateOutput, .outputAndError].contains($0.op) }),
               (values["NO_COLOR"] ?? environment.getVariable("NO_COLOR") ?? "").isEmpty {
                expandedWords.insert("-C", at: 1)
            }
            return try Self.commandPrefix(values)
        }
        parts.append(contentsOf: expandedWords.map(shellEscape))

        for redir in cmd.redirections {
            if redir.op == .heredocOp || redir.op == .heredocStripOp { continue }
            parts.append(reconstructRedirection(redir))
        }

        return prefix + parts.joined(separator: " ")
    }

    // Internal: also used by the background-job gate (ShellJobs.swift).
    func canRunWithoutExternal(_ command: ShellCommand) throws -> Bool {
        try canRunWithoutExternal(command, visitingFunctions: Set())
    }

    private func canRunWithoutExternal(
        _ command: ShellCommand,
        visitingFunctions: Set<String>
    ) throws -> Bool {
        // Walks into function bodies too, so a chain of distinct functions
        // recurses here before anything runs.
        try ShellStack.check("command")
        func walk(_ command: ShellCommand) throws -> Bool {
            try canRunWithoutExternal(command, visitingFunctions: visitingFunctions)
        }
        switch command {
        case .simple(let simple):
            guard simple.assignments.allSatisfy({ rawWordCanRunWithoutExternal($0.1) }) else { return false }
            guard simple.redirections.allSatisfy({
                $0.op == .heredocOp || $0.op == .heredocStripOp || rawWordCanRunWithoutExternal($0.target)
            }) else { return false }
            if let heredoc = simple.heredocContent, simple.heredocQuoted != true {
                guard !rawWordContainsExternalExpansion(heredoc) else { return false }
            }
            guard let firstWord = simple.words.first, try wordCanRunWithoutExternal(firstWord) else {
                return simple.words.isEmpty
            }
            guard try simple.words.dropFirst().allSatisfy(wordCanRunWithoutExternal) else { return false }
            guard let commandName = ((try? resolvedCommandName(for: firstWord)) ?? nil),
                  !commandName.isEmpty else {
                return false
            }
            #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
            if WasmToolRunner.names.contains(commandName) { return true }
            #endif
            if ShellBuiltins.lookup(commandName) != nil {
                return true
            }
            if let functionBody = environment.getFunction(commandName) {
                guard !visitingFunctions.contains(commandName) else { return false }
                return try canRunWithoutExternal(functionBody, visitingFunctions: visitingFunctions.union([commandName]))
            }
            return false
        case .pipeline(let commands), .sequence(let commands):
            return try commands.allSatisfy(walk)
        case .andOr(let first, let links):
            return try walk(first) && links.allSatisfy { try walk($0.command) }
        case .ifCmd(let clause):
            return try clause.branches.allSatisfy { try walk($0.condition) && walk($0.body) }
                && (clause.elseBranch.map(walk) ?? true)
        case .forCmd(let clause):
            let wordsAreInternal = try clause.wordList?.allSatisfy(wordCanRunWithoutExternal) ?? true
            return try wordsAreInternal && walk(clause.body)
        case .whileCmd(let clause):
            return try walk(clause.condition) && walk(clause.body)
        case .untilCmd(let clause):
            return try walk(clause.condition) && walk(clause.body)
        case .caseCmd(let clause):
            return try wordCanRunWithoutExternal(clause.word)
                && clause.items.allSatisfy { item in
                    try item.patterns.allSatisfy(wordCanRunWithoutExternal)
                        && (item.body.map(walk) ?? true)
                }
        case .functionDef(_, let body), .subshell(let body), .braceGroup(let body), .negation(let body),
             .background(let body):
            return try walk(body)
        case .doubleBracket:
            return true
        }
    }

    private func rawWordCanRunWithoutExternal(_ text: String) -> Bool {
        !rawWordContainsExternalExpansion(text)
    }

    private func rawWordContainsExternalExpansion(_ text: String) -> Bool {
        text.contains("$(") || text.contains("`")
    }

    private func wordCanRunWithoutExternal(_ word: ShellWord) throws -> Bool {
        switch word {
        case .literal, .singleQuoted:
            return true
        case .doubleQuoted(let parts), .concat(let parts):
            return try parts.allSatisfy(wordCanRunWithoutExternal)
        case .variable, .arithmetic, .tilde:
            return true
        case .commandSub:
            return false
        case .paramExpansion(let expansion):
            switch expansion {
            case .simple, .length, .stripShortPrefix, .stripLongPrefix, .stripShortSuffix, .stripLongSuffix,
                 .substring, .bad:
                return true
            case .defaultValue(_, let parts, _), .assignDefault(_, let parts, _),
                 .alternative(_, let parts, _), .errorIfUnset(_, let parts, _),
                 .replace(_, _, let parts, _):
                try ShellStack.check("expansion")
                return try parts.allSatisfy(wordCanRunWithoutExternal)
            }
        }
    }

    private func staticWordText(_ word: ShellWord) -> String? {
        switch word {
        case .literal(let text), .singleQuoted(let text):
            return text
        case .doubleQuoted(let parts), .concat(let parts):
            var result = ""
            for part in parts {
                guard let text = staticWordText(part) else { return nil }
                result += text
            }
            return result
        case .variable, .paramExpansion, .commandSub, .arithmetic, .tilde:
            return nil
        }
    }

    private func resolvedCommandName(for word: ShellWord) throws -> String? {
        guard try wordCanRunWithoutExternal(word) else { return nil }
        let expanded = try expandCommandWords([word])
        guard let commandName = expanded.first, !commandName.isEmpty else {
            return nil
        }
        return commandName
    }

    // MARK: - And/Or

    private func executeAndOr(_ first: ShellCommand, _ links: [AndOrLink]) throws -> Int32 {
        // Every command but the list's last is errexit-exempt (its status
        // steers the list); the last stays eligible.
        var code = try withErrexitSuppressed { try execute(first) }
        for (index, link) in links.enumerated() where (link.op == .and) == (code == 0) {
            if index == links.count - 1 {
                code = try execute(link.command)
            } else {
                code = try withErrexitSuppressed { try execute(link.command) }
            }
        }
        return code
    }

    // MARK: - Sequence

    private func executeSequence(_ commands: [ShellCommand]) throws -> Int32 {
        var lastCode: Int32 = 0
        for cmd in commands {
            lastCode = try execute(cmd)
        }
        return lastCode
    }

    // MARK: - If

    private func selectedBranch(of clause: IfClause) throws -> ShellCommand? {
        for branch in clause.branches {
            try checkCancelled()
            let condCode = try withErrexitSuppressed { try execute(branch.condition) }
            if condCode == 0 {
                return branch.body
            }
        }
        return clause.elseBranch
    }

    // MARK: - For

    private func executeFor(_ clause: ForClause) throws -> Int32 {
        try checkCancelled()

        let items: [String]
        if let wordList = clause.wordList {
            items = try expandForLoopWords(wordList)
        } else {
            items = environment.getAllPositionalParams()
        }

        var lastCode: Int32 = 0
        var iterationCount = 0

        for item in items {
            try checkCancelled()

            iterationCount += 1
            if iterationCount % Self.builtinCheckInterval == 0 {
                sched_yield()
            }

            environment.setVariable(clause.variable, value: item)

            do {
                lastCode = try execute(clause.body)
            } catch ShellError.breakSignal(let levels) {
                if levels > 1 { throw ShellError.breakSignal(levels - 1) }
                break
            } catch ShellError.continueSignal(let levels) {
                if levels > 1 { throw ShellError.continueSignal(levels - 1) }
                continue
            }
        }

        environment.setLastExitCode(lastCode)
        return lastCode
    }

    // MARK: - While

    private func executeWhile(_ clause: WhileClause) throws -> Int32 {
        var lastCode: Int32 = 0
        var iterationCount = 0

        while true {
            try checkCancelled()

            iterationCount += 1
            if iterationCount % Self.builtinCheckInterval == 0 {
                sched_yield()
            }

            let condCode = try withErrexitSuppressed { try execute(clause.condition) }
            if condCode != 0 { break }

            do {
                lastCode = try execute(clause.body)
            } catch ShellError.breakSignal(let levels) {
                if levels > 1 { throw ShellError.breakSignal(levels - 1) }
                break
            } catch ShellError.continueSignal(let levels) {
                if levels > 1 { throw ShellError.continueSignal(levels - 1) }
                continue
            }
        }

        environment.setLastExitCode(lastCode)
        return lastCode
    }

    // MARK: - Until

    private func executeUntil(_ clause: UntilClause) throws -> Int32 {
        var lastCode: Int32 = 0
        var iterationCount = 0

        while true {
            try checkCancelled()

            iterationCount += 1
            if iterationCount % Self.builtinCheckInterval == 0 {
                sched_yield()
            }

            let condCode = try withErrexitSuppressed { try execute(clause.condition) }
            if condCode == 0 { break } // until: exit when condition succeeds

            do {
                lastCode = try execute(clause.body)
            } catch ShellError.breakSignal(let levels) {
                if levels > 1 { throw ShellError.breakSignal(levels - 1) }
                break
            } catch ShellError.continueSignal(let levels) {
                if levels > 1 { throw ShellError.continueSignal(levels - 1) }
                continue
            }
        }

        environment.setLastExitCode(lastCode)
        return lastCode
    }

    // MARK: - Case

    private func executeCase(_ clause: CaseClause) throws -> Int32 {
        try checkCancelled()

        let word = try environment.expandScalarWord(clause.word, interpreter: self)

        for item in clause.items {
            for pattern in item.patterns {
                let pat = try environment.expandScalarWord(pattern, interpreter: self)
                if shellGlobMatch(word, pattern: pat) {
                    if let body = item.body {
                        let code = try execute(body)
                        environment.setLastExitCode(code)
                        return code
                    }
                    environment.setLastExitCode(0)
                    return 0
                }
            }
        }

        environment.setLastExitCode(0)
        return 0
    }

    // MARK: - Function Execution

    func executeFunction(_ name: String, args: [String], body: ShellCommand) throws -> Int32 {
        try environment.withNesting(name, kind: "function") {
            try executeFunctionBody(name, args: args, body: body)
        }
    }

    private func executeFunctionBody(_ name: String, args: [String], body: ShellCommand) throws -> Int32 {
        // Save and set positional parameters
        let savedParams = environment.getAllPositionalParams()
        let savedName = environment.getScriptName()
        environment.setPositionalParams(args, scriptName: name)

        // Push scope for local variables
        environment.pushScope()

        let exitCode: Int32
        do {
            exitCode = try execute(body)
        } catch ShellError.returnSignal(let code) {
            environment.popScope()
            environment.setPositionalParams(savedParams, scriptName: savedName)
            environment.setLastExitCode(code)
            return code
        } catch {
            environment.popScope()
            environment.setPositionalParams(savedParams, scriptName: savedName)
            throw error
        }

        environment.popScope()
        environment.setPositionalParams(savedParams, scriptName: savedName)
        environment.setLastExitCode(exitCode)
        return exitCode
    }

    // MARK: - Brace Expansion

    /// Expand brace expressions: `{1..10}`, `{a..z}`, `{a,b,c}`.
    /// Returns the original string in a single-element array if no expansion applies.
    ///
    /// Bounded: total emitted items are capped by `maxBraceExpansionCount` and
    /// recursion depth by `maxBraceRecursionDepth`. Cancellation is checked at
    /// every recursive step so a runaway expansion can be interrupted.
    private func expandBraces(_ s: String) throws -> [String] {
        var produced = 0
        return try expandBracesRecursive(s, depth: 0, produced: &produced)
    }

    private func expandBracesRecursive(
        _ s: String,
        depth: Int,
        produced: inout Int
    ) throws -> [String] {
        try checkCancelled()
        if depth > Self.maxBraceRecursionDepth {
            throw ShellError.unsupported(
                "brace expansion nested too deeply (max \(Self.maxBraceRecursionDepth))"
            )
        }

        // Find outermost { ... }
        guard let openIdx = s.firstIndex(of: "{"),
              let closeIdx = s[s.index(after: openIdx)...].lastIndex(of: "}") else {
            try noteBraceLeaf(produced: &produced)
            return [s]
        }

        let prefix = String(s[s.startIndex..<openIdx])
        let suffix = String(s[s.index(after: closeIdx)...])
        let inner = String(s[s.index(after: openIdx)..<closeIdx])

        // Range expansion: {N..M} or {N..M..STEP}
        if inner.contains("..") {
            let parts = inner.split(separator: ".", omittingEmptySubsequences: false)
                .filter { !$0.isEmpty }

            // Integer range: {1..10} or {1..10..2}
            if parts.count >= 2, let start = Int(parts[0]), let end = Int(parts[1]) {
                // Derive a positive step without trapping. `abs(Int.min)`
                // overflows, so reject `Int.min` (and zero) explicitly.
                let step: Int
                if parts.count >= 3 {
                    guard let rawStep = Int(parts[2]), rawStep != 0, rawStep != .min else {
                        // Treat the malformed range as a literal — but still
                        // account for it so it cannot bypass the cap when
                        // wrapped in a larger expansion (e.g.
                        // `{{1..2..0},{1..2..0},...}`).
                        try noteBraceLeaf(produced: &produced)
                        return [s]
                    }
                    step = rawStep < 0 ? -rawStep : rawStep
                } else {
                    step = 1
                }

                // Compute |end - start| as UInt64 without overflowing signed
                // math: `Int.max - Int.min` does not fit in Int64. Convert
                // each endpoint to its UInt64 bit pattern and use wrap-around
                // subtraction, which yields the correct unsigned distance.
                let lo = UInt64(bitPattern: Int64(min(start, end)))
                let hi = UInt64(bitPattern: Int64(max(start, end)))
                let span = hi &- lo
                let chunks = span / UInt64(step)
                // The actual range count is `chunks + 1`. Compare via
                // `chunks >= cap` so the `+ 1` cannot overflow on extreme
                // inputs like `{Int.min..Int.max}` (where chunks == UInt64.max).
                if chunks >= UInt64(Self.maxBraceExpansionCount) {
                    throw ShellError.unsupported(
                        "brace expansion exceeded \(Self.maxBraceExpansionCount) items"
                    )
                }
                let chunkCount = Int(chunks) + 1

                var result: [String] = []
                result.reserveCapacity(chunkCount)
                let ascending = start <= end
                var i = start
                for _ in 0..<chunkCount {
                    try checkCancelled()
                    let sub = try expandBracesRecursive(
                        prefix + String(i) + suffix,
                        depth: depth + 1,
                        produced: &produced
                    )
                    result.append(contentsOf: sub)
                    // Use wrap-around so the final, unused increment cannot
                    // trap when `i` sits at an Int extremum (e.g. end == Int.max).
                    if ascending {
                        i = i &+ step
                    } else {
                        i = i &- step
                    }
                }
                if result.isEmpty {
                    try noteBraceLeaf(produced: &produced)
                    return [s]
                }
                return result
            }

            // Character range: {a..z}
            if parts.count == 2,
               parts[0].count == 1, parts[1].count == 1,
               let startVal = parts[0].first?.asciiValue,
               let endVal = parts[1].first?.asciiValue {
                let count = (startVal <= endVal)
                    ? Int(endVal - startVal) + 1
                    : Int(startVal - endVal) + 1
                if count > Self.maxBraceExpansionCount {
                    throw ShellError.unsupported(
                        "brace expansion exceeded \(Self.maxBraceExpansionCount) items"
                    )
                }

                var result: [String] = []
                result.reserveCapacity(count)
                let values: [UInt8] = (startVal <= endVal)
                    ? Array(startVal...endVal)
                    : Array(stride(from: startVal, through: endVal, by: -1))
                for v in values {
                    try checkCancelled()
                    let sub = try expandBracesRecursive(
                        prefix + String(Character(UnicodeScalar(v))) + suffix,
                        depth: depth + 1,
                        produced: &produced
                    )
                    result.append(contentsOf: sub)
                }
                if result.isEmpty {
                    try noteBraceLeaf(produced: &produced)
                    return [s]
                }
                return result
            }
        }

        // Comma expansion: {a,b,c}
        if inner.contains(",") {
            // Pre-count commas before `split` allocates a Substring array.
            // Without this, `{a,a,a,...}` with millions of commas would
            // allocate a giant array up-front, before any leaf check fires.
            var commaCount = 0
            for byte in inner.utf8 where byte == 0x2C {
                commaCount += 1
                if commaCount >= Self.maxBraceExpansionCount {
                    throw ShellError.unsupported(
                        "brace expansion exceeded \(Self.maxBraceExpansionCount) items"
                    )
                }
            }

            let alternatives = inner.split(separator: ",", omittingEmptySubsequences: false)
            var result: [String] = []
            // `reserveCapacity` is now naturally bounded by the comma cap
            // above; clamp defensively in case the bound ever changes.
            result.reserveCapacity(min(alternatives.count, Self.maxBraceExpansionCount))
            for alt in alternatives {
                try checkCancelled()
                let sub = try expandBracesRecursive(
                    prefix + String(alt) + suffix,
                    depth: depth + 1,
                    produced: &produced
                )
                result.append(contentsOf: sub)
            }
            if result.isEmpty {
                try noteBraceLeaf(produced: &produced)
                return [s]
            }
            return result
        }

        // No expansion applied — count as a single leaf.
        try noteBraceLeaf(produced: &produced)
        return [s]
    }

    private func noteBraceLeaf(produced: inout Int) throws {
        produced += 1
        if produced > Self.maxBraceExpansionCount {
            throw ShellError.unsupported(
                "brace expansion exceeded \(Self.maxBraceExpansionCount) items"
            )
        }
    }

    // MARK: - Glob Expansion

    private func expandGlob(_ pattern: String) -> [String] {
        // glob() has no directory argument. Escape the literal base directory
        // and strip it from results so a relative pattern yields relative names.
        let pwd = environment.workingDirectory
        let base = pattern.hasPrefix("/") ? "" : (pwd.hasSuffix("/") ? pwd : pwd + "/")
        var gt = glob_t()
        let result = glob(ShellGlob.escape(base) + pattern, GLOB_MARK, nil, &gt)

        defer { globfree(&gt) }

        guard result == 0 else { return [] }

        var matches: [String] = []
        for i in 0..<gt.gl_matchc {
            if let path = gt.gl_pathv[Int(i)] {
                let match = String(cString: path)
                if match.hasPrefix(base) { matches.append(String(match.dropFirst(base.count))) }
            }
        }
        return matches
    }

    // MARK: - Shell Glob Pattern Matching

    /// Match a string against a shell glob pattern (*, ?, [...]).
    func shellGlobMatch(_ string: String, pattern: String) -> Bool {
        ShellGlob.match(string, pattern: pattern)
    }

    // MARK: - Here-document Expansion

    /// Expand variables, command substitutions, and arithmetic in unquoted here-doc content.
    /// Each line is processed through the shell word parser for `$VAR`, `${...}`,
    /// `$(cmd)`, `$((expr))`, and backtick expansions.
    ///
    /// Before expansion, heredoc-specific backslash escapes are processed:
    /// `\$` → literal `$`, `` \` `` → literal `` ` ``, `\\` → literal `\`.
    /// These are replaced with PUA placeholders so `parseShellWord` doesn't
    /// interpret them, then restored after expansion.
    private func expandHeredocContent(_ content: String) throws -> String {
        let parser = ShellParser(tokenizer: ShellTokenizer(source: ""))
        let lines = content.split(separator: "\n", omittingEmptySubsequences: false)
        var expanded: [String] = []
        for line in lines {
            let processed = preprocessHeredocEscapes(String(line))
            let word = parser.parseShellWord(from: processed, tildeExpansion: false)
            let expandedLine = try environment.expandScalarWord(word, interpreter: self)
            let final = postprocessHeredocEscapes(expandedLine)
            expanded.append(final)
        }
        return expanded.joined(separator: "\n")
    }

    /// Replace heredoc-specific backslash escapes with Unicode PUA placeholders
    /// so that `parseShellWord` does not interpret them as shell syntax.
    private func preprocessHeredocEscapes(_ line: String) -> String {
        var result = ""
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "\\" && line.index(after: i) < line.endIndex {
                let next = line[line.index(after: i)]
                switch next {
                case "$":
                    result.append("\u{E010}") // placeholder for literal $
                    i = line.index(i, offsetBy: 2)
                case "`":
                    result.append("\u{E011}") // placeholder for literal `
                    i = line.index(i, offsetBy: 2)
                case "\\":
                    result.append("\u{E012}") // placeholder for literal \
                    i = line.index(i, offsetBy: 2)
                default:
                    result.append(line[i])
                    i = line.index(after: i)
                }
            } else {
                result.append(line[i])
                i = line.index(after: i)
            }
        }
        return result
    }

    /// Restore PUA placeholders back to their original literal characters.
    private func postprocessHeredocEscapes(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{E010}", with: "$")
            .replacingOccurrences(of: "\u{E011}", with: "`")
            .replacingOccurrences(of: "\u{E012}", with: "\\")
    }

    // MARK: - Helpers

    /// Escape a string for safe inclusion in a command passed to ios_system.
    private func shellEscape(_ s: String) -> String {
        Self.posixShellEscapeForIOSSystem(s)
    }

    static func posixShellEscapeForIOSSystem(_ s: String) -> String {
        if s.isEmpty { return "''" }
        // If the string contains no special characters, return as-is
        let specials = CharacterSet(charactersIn: " \t\n\"'\\|&;<>()$`!{}*?[]#~")
        if s.unicodeScalars.allSatisfy({ !specials.contains($0) }) {
            return s
        }
        // For name=value words where name is a valid identifier, only quote the
        // value part. ios_system's alias parser requires '=' to appear outside
        // quotes — wrapping the whole string as 'name=value' breaks alias
        // definitions because ios_system replaces '=' with space before unquoting.
        if let eqIdx = s.firstIndex(of: "=") {
            let name = String(s[s.startIndex..<eqIdx])
            let value = String(s[s.index(after: eqIdx)...])
            if isValidShellIdentifier(name) {
                let escapedValue = "'" + value.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
                return name + "=" + escapedValue
            }
        }
        // Wrap in single quotes, escaping any internal single quotes
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'"
    }

    /// Check if a string is a valid POSIX shell identifier (letters, digits, underscores;
    /// must start with letter or underscore).
    private static func isValidShellIdentifier(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first else { return false }
        guard first == "_" || (first >= "A" && first <= "Z") || (first >= "a" && first <= "z") else {
            return false
        }
        return s.unicodeScalars.dropFirst().allSatisfy { c in
            c == "_" || (c >= "A" && c <= "Z") || (c >= "a" && c <= "z") || (c >= "0" && c <= "9")
        }
    }

    /// Reconstruct a redirection for inclusion in a command string.
    /// The target is expanded through `parseShellWord` so that `> "$file"` and
    /// `> $dir/out.txt` resolve variable references correctly while preserving
    /// quoting semantics.
    private func reconstructRedirection(_ redir: Redirection) -> String {
        let fdPrefix: String
        if let fd = redir.fd {
            fdPrefix = String(fd)
        } else {
            fdPrefix = ""
        }

        // Expand the target through the shell word parser so that $VAR, ${VAR},
        // and quoted strings in redirect targets are handled correctly.
        let expandedTarget: String
        do {
            let word = ShellParser(tokenizer: ShellTokenizer(source: "")).parseShellWord(from: redir.target)
            expandedTarget = try environment.expandScalarWord(word, interpreter: self)
        } catch {
            expandedTarget = redir.target
        }
        let escaped = shellEscape(expandedTarget)

        switch redir.op {
        case .inputFrom:       return "\(fdPrefix)< \(escaped)"
        case .outputTo:        return "\(fdPrefix)> \(escaped)"
        case .appendTo:        return "\(fdPrefix)>> \(escaped)"
        case .errorTo:         return "2> \(escaped)"
        case .errorAppendTo:   return "2>> \(escaped)"
        case .duplicateOutput: return "\(fdPrefix)>&\(escaped)"
        case .outputAndError:  return "> \(escaped) 2>&1"
        case .duplicateInput:  return "\(fdPrefix)<&\(escaped)"
        case .mergeStderrStdout: return "2>&\(escaped)"
        case .heredocOp:       return "<<\(redir.target)"
        case .heredocStripOp:  return "<<-\(redir.target)"
        }
    }

    /// Check whether a `ShellWord` contains any quoted regions (single or double).
    /// Words with quoted parts must not undergo glob expansion.
    private func wordContainsQuotedParts(_ word: ShellWord) -> Bool {
        switch word {
        case .singleQuoted:
            return true
        case .doubleQuoted:
            return true
        case .concat(let parts):
            return parts.contains { wordContainsQuotedParts($0) }
        case .tilde(_, let quoted, _):
            return quoted
        case .literal, .variable, .paramExpansion, .commandSub, .arithmetic:
            return false
        }
    }

    /// Command substitution should see logical shell newlines rather than the
    /// CRLF-expanded stream format used for terminal rendering.
    private func normalizeCommandSubstitutionOutput(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// Apply shell field splitting for an unquoted expansion using IFS.
    ///
    /// This is intentionally scoped to the common POSIX behavior we need for
    /// script execution: the default IFS of space/tab/newline collapses runs of
    /// whitespace and trims leading/trailing separators, which lets unquoted
    /// command substitutions expand into multiple loop items and arguments.
    private func splitFields(_ text: String) -> [String] {
        let ifs = environment.getVariable("IFS") ?? " \t\n"
        guard !ifs.isEmpty, !text.isEmpty else { return ifs.isEmpty ? [text] : [] }

        let whitespaceDelimiters = Set(ifs.filter { $0 == " " || $0 == "\t" || $0 == "\n" })
        let otherDelimiters = Set(ifs.filter { !whitespaceDelimiters.contains($0) })

        if otherDelimiters.isEmpty {
            return text.split(whereSeparator: { whitespaceDelimiters.contains($0) }).map(String.init)
        }

        var fields: [String] = []
        var current = ""
        var index = text.startIndex

        while index < text.endIndex, whitespaceDelimiters.contains(text[index]) {
            index = text.index(after: index)
        }

        while index < text.endIndex {
            let character = text[index]

            if whitespaceDelimiters.contains(character) {
                if !current.isEmpty {
                    fields.append(current)
                    current = ""
                }
                repeat {
                    index = text.index(after: index)
                } while index < text.endIndex && whitespaceDelimiters.contains(text[index])
                continue
            }

            if otherDelimiters.contains(character) {
                fields.append(current)
                current = ""
                index = text.index(after: index)
                while index < text.endIndex && whitespaceDelimiters.contains(text[index]) {
                    index = text.index(after: index)
                }
                continue
            }

            current.append(character)
            index = text.index(after: index)
        }

        if !current.isEmpty {
            fields.append(current)
        }

        return fields
    }

    /// Split an expanded word into fields, honoring `$@` sentinels.
    /// Field separators break fields even inside quoted words (that's the
    /// whole point of `"$@"`); the empty-`$@` marker deletes a field that
    /// consisted of nothing else, and vanishes from mixed content.
    private func splitExpandedWord(_ expanded: String, isQuoted: Bool) -> [String] {
        guard expanded.contains(ShellTokenizer.fieldSeparator)
                || expanded.contains(ShellTokenizer.emptyAtMarker) else {
            return isQuoted ? [expanded] : splitFields(expanded)
        }

        var fields: [String] = []
        let segments = expanded.split(separator: ShellTokenizer.fieldSeparator,
                                      omittingEmptySubsequences: false)
        for segment in segments {
            // A segment that is nothing but empty-$@ markers vanishes:
            // `"$@"` with zero params yields zero fields, not one empty one.
            if !segment.isEmpty && segment.allSatisfy({ $0 == ShellTokenizer.emptyAtMarker }) {
                continue
            }
            let cleaned = String(segment).replacingOccurrences(
                of: String(ShellTokenizer.emptyAtMarker), with: "")
            if isQuoted {
                fields.append(cleaned)
            } else {
                fields.append(contentsOf: splitFields(cleaned))
            }
        }
        return fields
    }

    private func splitForLoopLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func bareCommandSubstitutionText(in word: ShellWord) -> String? {
        switch word {
        case .commandSub(let command):
            return command
        case .concat(let parts) where parts.count == 1:
            return bareCommandSubstitutionText(in: parts[0])
        default:
            return nil
        }
    }

    private func expandPathnamePatterns(_ fields: [String], quoted: Bool) -> [String] {
        var expandedWords: [String] = []
        for field in fields {
            if !quoted,
               field.contains("*") || field.contains("?") || field.contains("[") {
                let globbed = expandGlob(field)
                if !globbed.isEmpty {
                    expandedWords.append(contentsOf: globbed)
                    continue
                }
            }
            expandedWords.append(field)
        }
        return expandedWords
    }

    private func expandForLoopWords(_ words: [ShellWord]) throws -> [String] {
        var expandedWords: [String] = []

        for word in words {
            if let fields = try expandTildeWordFields(word) {
                expandedWords.append(contentsOf: fields)
                continue
            }
            let isQuoted = wordContainsQuotedParts(word)
            if isQuoted {
                expandedWords.append(contentsOf: try expandQuotedWordFields(word))
                continue
            }

            if environment.getVariable("IFS") == nil,
               bareCommandSubstitutionText(in: word) != nil {
                let expanded = try environment.expandWord(word, interpreter: self)
                let fields = splitForLoopLines(expanded)
                expandedWords.append(
                    contentsOf: try expandPathnamePatterns(fields, quoted: false).flatMap(expandBraces)
                )
                continue
            }

            let expanded = try environment.expandWord(word, interpreter: self)
            let fields = splitExpandedWord(expanded, isQuoted: false)
            expandedWords.append(
                contentsOf: try expandPathnamePatterns(fields, quoted: false).flatMap(expandBraces)
            )
        }

        return expandedWords
    }

    /// A word led by a tilde (or `name=~`) that resolves. The expansion joins
    /// the first field after the rest is split, brace-expanded and globbed, so
    /// a path with spaces or glob characters stays literal, as POSIX requires.
    /// Nil means the word takes the normal path.
    private func expandTildeWordFields(_ word: ShellWord) throws -> [String]? {
        var parts: [ShellWord]
        switch word {
        case .tilde: parts = [word]
        case .concat(let p): parts = p
        default: return nil
        }
        var lead = ""
        if parts.count > 1, case .literal(let text) = parts[0], text.hasSuffix("="), case .tilde = parts[1] {
            lead = text
            parts.removeFirst()
        }
        guard case .tilde(let name, let quoted, _)? = parts.first,
              let path = environment.expandTilde(name: name, quoted: quoted) else { return nil }
        let prefix = lead + path

        let rest = ShellWord.concat(Array(parts.dropFirst()))
        if wordContainsQuotedParts(rest) {
            return try expandQuotedWordFields(rest, literalPrefix: prefix)
        }
        let expandedRest = try environment.expandWord(rest, interpreter: self)
        var fields = splitExpandedWord(expandedRest, isQuoted: false)
        if fields.isEmpty { fields = [""] }

        var result: [String] = []
        for (index, field) in fields.enumerated() {
            for piece in try expandBraces(field) {
                guard index == 0 else {
                    result.append(contentsOf: expandPathnamePatterns([piece], quoted: false))
                    continue
                }
                if piece.contains(where: { $0 == "*" || $0 == "?" || $0 == "[" }) {
                    let matches = expandGlob(ShellGlob.escape(prefix) + piece)
                    if !matches.isEmpty {
                        result.append(contentsOf: matches)
                        continue
                    }
                }
                result.append(prefix + piece)
            }
        }
        return result
    }

    /// A word with quoted parts, expanded part by part as POSIX does: quoted
    /// text never splits or globs, unquoted expansions still field-split, and
    /// unquoted text keeps its glob power. So `My\ Folder/*.txt` and
    /// `"My Folder"/*.txt` glob, and `pre\-$x` splits `$x`. No brace
    /// expansion. Each part is expanded once.
    private func expandQuotedWordFields(_ word: ShellWord, literalPrefix: String = "") throws -> [String] {
        struct Field {
            var value = ""
            var pattern = ""
            var globbing = false
            var touched = false
        }
        var fields = [Field(value: literalPrefix, pattern: ShellGlob.escape(literalPrefix), touched: !literalPrefix.isEmpty)]
        var breakPending = false
        let ifs = environment.getVariable("IFS") ?? " \t\n"

        func add(_ text: String, active: Bool) {
            if breakPending, fields[fields.count - 1].touched { fields.append(Field()) }
            breakPending = false
            let last = fields.count - 1
            fields[last].touched = true
            fields[last].value += text
            if active {
                fields[last].pattern += text
                if text.contains(where: { $0 == "*" || $0 == "?" || $0 == "[" }) { fields[last].globbing = true }
            } else {
                fields[last].pattern += ShellGlob.escape(text)
            }
        }
        // An unquoted expansion splits on IFS; its pieces join the text around it.
        func addExpansion(_ text: String) {
            guard !ifs.isEmpty, text.contains(where: { ifs.contains($0) }) else {
                add(text, active: true)
                return
            }
            if let first = text.first, ifs.contains(first) { breakPending = true }
            for (index, piece) in splitFields(text).enumerated() {
                if index > 0 { breakPending = true }
                add(piece, active: true)
            }
            if let last = text.last, ifs.contains(last) { breakPending = true }
        }
        func walk(_ part: ShellWord) throws {
            switch part {
            case .concat(let parts):
                for p in parts { try walk(p) }
            case .singleQuoted(let text):
                add(text, active: false)
            case .doubleQuoted:
                add(try environment.expandWord(part, interpreter: self), active: false)
            case .tilde(let name, let quoted, let literal):
                if let path = environment.expandTilde(name: name, quoted: quoted) {
                    add(path, active: false)
                } else {
                    try walk(literal)
                }
            case .literal(let text):
                add(text, active: true)
            case .variable, .paramExpansion, .commandSub, .arithmetic:
                addExpansion(try environment.expandWord(part, interpreter: self))
            }
        }
        try walk(word)

        let kept = fields.filter(\.touched)
        // `"$@"` markers need the field-splitting path; never glob those.
        if kept.contains(where: { $0.value.contains(ShellTokenizer.fieldSeparator) || $0.value.contains(ShellTokenizer.emptyAtMarker) }) {
            return kept.flatMap { splitExpandedWord($0.value, isQuoted: true) }
        }
        return kept.flatMap { field -> [String] in
            if field.globbing {
                let matches = expandGlob(field.pattern)
                if !matches.isEmpty { return matches }
            }
            return [field.value]
        }
    }

    private func expandCommandWords(_ words: [ShellWord]) throws -> [String] {
        var expandedWords: [String] = []
        for word in words {
            if let fields = try expandTildeWordFields(word) {
                expandedWords.append(contentsOf: fields)
                continue
            }
            let isQuoted = wordContainsQuotedParts(word)
            // Brace expansion applies to unquoted words only (same rule as
            // for-loop words) so quoted literals like `rg 'x{2,3}'` survive.
            if isQuoted {
                expandedWords.append(contentsOf: try expandQuotedWordFields(word))
                continue
            }
            let expanded = try environment.expandWord(word, interpreter: self)
            let braced = try splitExpandedWord(expanded, isQuoted: false).flatMap(expandBraces)
            expandedWords.append(contentsOf: expandPathnamePatterns(braced, quoted: false))
        }
        return expandedWords
    }
}

// MARK: - Blocking Pipe Buffer

/// Thread-safe bounded buffer connecting pipeline stages, mimicking Unix pipes.
///
/// Provides backpressure (writer blocks when full) and EOF/SIGPIPE signaling
/// (reader gets nil at EOF, writer gets false when read end is closed).
/// Uses polling with short timeouts to support `CancellationToken` interrupts.
private nonisolated final class BlockingPipeBuffer: @unchecked Sendable {
    private let lock = UnfairLock()
    private var buffer = Data()
    private let capacity: Int
    private var writeClosed = false
    let readerClosed = CancellationToken()
    private let cancellationToken: CancellationToken
    private let isLocallyCancelled: (@Sendable () -> Bool)?

    /// Semaphores for blocking coordination. Signaled under lock changes,
    /// waited on with short timeouts for cancellation responsiveness.
    private let dataAvailable = DispatchSemaphore(value: 0)
    private let spaceAvailable = DispatchSemaphore(value: 0)

    init(capacity: Int = 65_536, cancellationToken: CancellationToken,
         isLocallyCancelled: (@Sendable () -> Bool)?) {
        self.capacity = capacity
        self.cancellationToken = cancellationToken
        self.isLocallyCancelled = isLocallyCancelled
    }

    /// Write data to the buffer. Blocks if buffer is full.
    /// Returns `false` if the read end was closed (SIGPIPE) or cancelled.
    func write(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }

        var offset = 0
        while offset < data.count {
            if cancellationToken.isCancelled || isLocallyCancelled?() == true { return false }

            let accepted: Int = lock.withLock {
                if readerClosed.isCancelled { return -1 }
                let available = capacity - buffer.count
                if available <= 0 { return 0 }
                let chunk = min(available, data.count - offset)
                buffer.append(data[data.startIndex.advanced(by: offset)..<data.startIndex.advanced(by: offset + chunk)])
                return chunk
            }

            if accepted == -1 { return false } // read end closed
            if accepted > 0 {
                offset += accepted
                dataAvailable.signal()
            } else {
                // Buffer full — wait for space
                _ = spaceAvailable.wait(timeout: .now() + .milliseconds(10))
            }
        }
        return true
    }

    /// Read up to `maxBytes` from the buffer. Blocks when empty.
    /// Returns `nil` at EOF (write end closed and buffer drained) or on cancellation.
    func read(upTo maxBytes: Int) -> Data? {
        while true {
            if cancellationToken.isCancelled || isLocallyCancelled?() == true { return nil }

            let result: Data? = lock.withLock {
                if !buffer.isEmpty {
                    let count = min(maxBytes, buffer.count)
                    let chunk = buffer.prefix(count)
                    buffer.removeFirst(count)
                    return Data(chunk)
                }
                if writeClosed || readerClosed.isCancelled { return nil }
                return Data() // sentinel: empty but not nil = keep waiting
            }

            if let data = result {
                if data.isEmpty {
                    // Buffer empty, writer still open — wait for data
                    _ = dataAvailable.wait(timeout: .now() + .milliseconds(10))
                    continue
                }
                spaceAvailable.signal()
                return data
            }
            return nil // EOF
        }
    }

    /// Signal EOF to readers. Called when the upstream stage finishes.
    func closeWrite() {
        lock.withLock { writeClosed = true }
        dataAvailable.signal()
    }

    /// Signal SIGPIPE to writers. Called when the downstream stage finishes.
    func closeRead() {
        readerClosed.cancel()
        dataAvailable.signal()
        spaceAvailable.signal()
    }


}

// MARK: - Trap Registry

/// Manages trap handlers registered by the `trap` builtin.
nonisolated final class TrapRegistry: @unchecked Sendable {
    enum Signal: Hashable, Sendable {
        case int     // SIGINT (CTRL-C)
        case exit    // Script exit
        case err     // Command failure (non-zero exit)
    }

    private let lock = UnfairLock()
    private var handlers: [Signal: ShellCommand] = [:]

    func register(signal: Signal, action: ShellCommand?) {
        lock.withLock {
            if let action {
                handlers[signal] = action
            } else {
                handlers.removeValue(forKey: signal)
            }
        }
    }

    func getHandler(for signal: Signal) -> ShellCommand? {
        lock.withLock { handlers[signal] }
    }

    static func parseSignal(_ name: String) -> Signal? {
        switch name.uppercased() {
        case "INT", "SIGINT", "2":  return .int
        case "EXIT", "0":          return .exit
        case "ERR":                return .err
        default:                   return nil
        }
    }

    /// Snapshot all trap handlers for later restoration (subshell/command substitution isolation).
    func snapshot() -> [Signal: ShellCommand] {
        lock.withLock { handlers }
    }

    /// Restore trap handlers from a previous snapshot.
    func restore(_ snapshot: [Signal: ShellCommand]) {
        lock.withLock { handlers = snapshot }
    }
}

// MARK: - Output Throttle

/// Tracks output volume and signals when the interpreter should yield.
nonisolated final class OutputThrottle: @unchecked Sendable {
    private let lock = UnfairLock()
    private var bytesInWindow: Int = 0
    private var windowStart: UInt64 = 0
    private let windowNanos: UInt64 = 100_000_000  // 100ms
    private let byteLimit: Int = 65_536            // 64KB per window

    /// Record output bytes. Returns true if the interpreter should yield.
    nonisolated func recordOutput(bytes: Int) -> Bool {
        lock.withLock {
            let now = DispatchTime.now().uptimeNanoseconds
            if windowStart == 0 || (now - windowStart) > windowNanos {
                bytesInWindow = bytes
                windowStart = now
                return false
            }
            bytesInWindow += bytes
            return bytesInWindow > byteLimit
        }
    }

    nonisolated func reset() {
        lock.withLock {
            bytesInWindow = 0
            windowStart = 0
        }
    }
}

// MARK: - Arithmetic Evaluator

/// Full recursive-descent arithmetic evaluator supporting C-like operators
/// with correct precedence, variable references, assignment, and integer literals.
nonisolated enum ShellArithmeticEvaluator {
    static func evaluate(_ expr: String, environment: ShellEnvironment) throws -> Int64 {
        var parser = ArithParser(expr: expr, environment: environment)
        let result = try parser.parseComma()
        parser.skipWS()
        if parser.peek() != nil {
            let remaining = String(parser.chars[parser.pos...])
            throw ShellError.arithmeticError("unexpected character in arithmetic expression: \(remaining)")
        }
        return result
    }

    // MARK: - Recursive-Descent Parser

    private struct ArithParser {
        let chars: [Character]
        var pos: Int = 0
        let environment: ShellEnvironment
        /// When true, parse syntax but don't evaluate side effects (variable
        /// lookups return 0 and assignments are no-ops). Used for short-circuit
        /// evaluation of `||`, `&&`, and ternary `?:` operators.
        var skipEval = false

        init(expr: String, environment: ShellEnvironment) {
            self.chars = Array(expr)
            self.environment = environment
        }

        // MARK: Helpers

        /// Wraps like the rest of the evaluator: `Int64.min / -1` is `Int64.min`.
        static func divide(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
            guard rhs != 0 else { throw ShellError.divisionByZero }
            return lhs.dividedReportingOverflow(by: rhs).partialValue
        }

        /// `Int64.min % -1` is 0.
        static func remainder(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
            guard rhs != 0 else { throw ShellError.divisionByZero }
            return lhs.remainderReportingOverflow(dividingBy: rhs).partialValue
        }

        mutating func skipWS() {
            while pos < chars.count, chars[pos].isWhitespace {
                pos += 1
            }
        }

        func peek() -> Character? {
            pos < chars.count ? chars[pos] : nil
        }

        /// Peek at the character at offset `n` ahead of the current position.
        func peekAt(_ n: Int) -> Character? {
            let idx = pos + n
            return idx < chars.count ? chars[idx] : nil
        }

        @discardableResult
        mutating func advance() -> Character? {
            guard pos < chars.count else { return nil }
            let ch = chars[pos]
            pos += 1
            return ch
        }

        /// Check if the upcoming characters match `s` and consume them.
        mutating func match(_ s: String) -> Bool {
            let sChars = Array(s)
            guard pos + sChars.count <= chars.count else { return false }
            for i in 0..<sChars.count {
                if chars[pos + i] != sChars[i] { return false }
            }
            pos += sChars.count
            return true
        }

        /// Try to read an identifier (variable name) at the current position.
        /// Returns nil if the current character is not a valid identifier start.
        mutating func readIdentifier() -> String? {
            skipWS()
            guard let ch = peek(), ch == "_" || ch.isLetter else { return nil }
            let start = pos
            while pos < chars.count {
                let c = chars[pos]
                if c == "_" || c.isLetter || c.isNumber {
                    pos += 1
                } else {
                    break
                }
            }
            return String(chars[start..<pos])
        }

        /// For `++$i` / `++i` targets: skip an optional `$` then read the name.
        mutating func readIdentifierAfterOptionalDollar() -> String? {
            skipWS()
            if peek() == "$" { advance() }
            return readIdentifier()
        }

        // MARK: Number Parsing

        mutating func parseNumber() throws -> Int64 {
            skipWS()
            guard let ch = peek() else {
                throw ShellError.arithmeticError("expected number")
            }
            if ch == "0" {
                // Could be hex (0x), octal (0...), or just 0
                if peekAt(1) == "x" || peekAt(1) == "X" {
                    // Hex
                    pos += 2
                    let start = pos
                    while pos < chars.count, chars[pos].isHexDigit {
                        pos += 1
                    }
                    if pos == start {
                        throw ShellError.arithmeticError("invalid hex literal")
                    }
                    let hexStr = String(chars[start..<pos])
                    guard let val = Int64(hexStr, radix: 16) else {
                        throw ShellError.arithmeticError("invalid hex literal: 0x\(hexStr)")
                    }
                    return val
                } else if let next = peekAt(1), next >= "0", next <= "7" {
                    // Octal
                    pos += 1
                    let start = pos
                    while pos < chars.count, chars[pos] >= "0", chars[pos] <= "7" {
                        pos += 1
                    }
                    let octStr = String(chars[start..<pos])
                    guard let val = Int64(octStr, radix: 8) else {
                        throw ShellError.arithmeticError("invalid octal literal: 0\(octStr)")
                    }
                    return val
                } else {
                    // Just 0
                    pos += 1
                    return 0
                }
            }
            // Decimal
            let start = pos
            while pos < chars.count, chars[pos].isNumber {
                pos += 1
            }
            if pos == start {
                throw ShellError.arithmeticError("expected number near '\(ch)'")
            }
            let numStr = String(chars[start..<pos])
            guard let val = Int64(numStr) else {
                throw ShellError.arithmeticError("invalid number: \(numStr)")
            }
            return val
        }

        // MARK: Precedence Levels (lowest to highest)

        /// Comma: `expr, expr` — evaluates both, returns last.
        mutating func parseComma() throws -> Int64 {
            var result = try parseAssignment()
            while true {
                skipWS()
                guard peek() == "," else { break }
                advance()
                result = try parseAssignment()
            }
            return result
        }

        /// Assignment: `name = expr`, `name += expr`, etc.
        /// Assignment is right-associative.
        mutating func parseAssignment() throws -> Int64 {
            try ShellStack.check("arithmetic expression")
            skipWS()
            let savedPos = pos

            // Try to read an identifier for potential assignment
            if let name = readIdentifier() {
                skipWS()

                // Check for compound assignment operators (longer ones first to avoid
                // prefix conflicts, e.g. `<<=` must be checked before `<=`).
                let assignOps: [(String, ((Int64, Int64) -> Int64)?)] = [
                    ("<<=", { $0 << $1 }),
                    (">>=", { $0 >> $1 }),
                    ("+=", { $0 &+ $1 }),
                    ("-=", { $0 &- $1 }),
                    ("*=", { $0 &* $1 }),
                    ("/=", nil),  // special: division by zero check
                    ("%=", nil),  // special: division by zero check
                    ("&=", { $0 & $1 }),
                    ("|=", { $0 | $1 }),
                    ("^=", { $0 ^ $1 }),
                ]

                for (opStr, opFunc) in assignOps {
                    let beforeOp = pos
                    if match(opStr) {
                        let rhs = try parseAssignment()
                        if skipEval { return 0 }
                        let currentVal = resolveVariable(name)
                        let newVal: Int64
                        if let op = opFunc {
                            newVal = op(currentVal, rhs)
                        } else if opStr == "/=" {
                            newVal = try ArithParser.divide(currentVal, rhs)
                        } else {
                            // %=
                            newVal = try ArithParser.remainder(currentVal, rhs)
                        }
                        environment.setVariable(name, value: String(newVal))
                        return newVal
                    }
                    pos = beforeOp
                }

                // Plain assignment: `name = expr` but NOT `name == expr`
                if peek() == "=", peekAt(1) != "=" {
                    advance() // consume '='
                    let rhs = try parseAssignment()
                    if !skipEval {
                        environment.setVariable(name, value: String(rhs))
                    }
                    return skipEval ? 0 : rhs
                }

                // Not an assignment — backtrack
                pos = savedPos
            } else {
                pos = savedPos
            }

            return try parseTernary()
        }

        /// Ternary: `cond ? true_expr : false_expr`
        mutating func parseTernary() throws -> Int64 {
            var result = try parseLogicalOr()
            skipWS()
            if peek() == "?" {
                advance()
                if result != 0 {
                    // Condition true: evaluate true branch, skip false branch
                    let trueVal = try parseAssignment()
                    skipWS()
                    guard peek() == ":" else {
                        throw ShellError.arithmeticError("expected ':' in ternary expression")
                    }
                    advance()
                    let savedSkip = skipEval
                    skipEval = true
                    _ = try parseAssignment()
                    skipEval = savedSkip
                    result = trueVal
                } else {
                    // Condition false: skip true branch, evaluate false branch
                    let savedSkip = skipEval
                    skipEval = true
                    _ = try parseAssignment()
                    skipEval = savedSkip
                    skipWS()
                    guard peek() == ":" else {
                        throw ShellError.arithmeticError("expected ':' in ternary expression")
                    }
                    advance()
                    result = try parseAssignment()
                }
            }
            return result
        }

        /// Logical OR: `a || b` with short-circuit evaluation.
        mutating func parseLogicalOr() throws -> Int64 {
            var result = try parseLogicalAnd()
            while true {
                skipWS()
                let saved = pos
                if match("||") {
                    if result != 0 {
                        // Short-circuit: left is truthy, skip right operand
                        let savedSkip = skipEval
                        skipEval = true
                        _ = try parseLogicalAnd()
                        skipEval = savedSkip
                        // result stays 1 (truthy)
                        result = 1
                    } else {
                        let rhs = try parseLogicalAnd()
                        result = (rhs != 0) ? 1 : 0
                    }
                } else {
                    pos = saved
                    break
                }
            }
            return result
        }

        /// Logical AND: `a && b` with short-circuit evaluation.
        mutating func parseLogicalAnd() throws -> Int64 {
            var result = try parseBitwiseOr()
            while true {
                skipWS()
                let saved = pos
                if match("&&") {
                    if result == 0 {
                        // Short-circuit: left is falsy, skip right operand
                        let savedSkip = skipEval
                        skipEval = true
                        _ = try parseBitwiseOr()
                        skipEval = savedSkip
                        // result stays 0 (falsy)
                    } else {
                        let rhs = try parseBitwiseOr()
                        result = (rhs != 0) ? 1 : 0
                    }
                } else {
                    pos = saved
                    break
                }
            }
            return result
        }

        /// Bitwise OR: `a | b` (but not `||` or `|=`)
        mutating func parseBitwiseOr() throws -> Int64 {
            var result = try parseBitwiseXor()
            while true {
                skipWS()
                if peek() == "|", peekAt(1) != "|", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseBitwiseXor()
                    result = result | rhs
                } else {
                    break
                }
            }
            return result
        }

        /// Bitwise XOR: `a ^ b` (but not `^=`)
        mutating func parseBitwiseXor() throws -> Int64 {
            var result = try parseBitwiseAnd()
            while true {
                skipWS()
                if peek() == "^", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseBitwiseAnd()
                    result = result ^ rhs
                } else {
                    break
                }
            }
            return result
        }

        /// Bitwise AND: `a & b` (but not `&&` or `&=`)
        mutating func parseBitwiseAnd() throws -> Int64 {
            var result = try parseEquality()
            while true {
                skipWS()
                if peek() == "&", peekAt(1) != "&", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseEquality()
                    result = result & rhs
                } else {
                    break
                }
            }
            return result
        }

        /// Equality: `a == b`, `a != b`
        mutating func parseEquality() throws -> Int64 {
            var result = try parseRelational()
            while true {
                skipWS()
                let saved = pos
                if match("==") {
                    let rhs = try parseRelational()
                    result = result == rhs ? 1 : 0
                } else if match("!=") {
                    let rhs = try parseRelational()
                    result = result != rhs ? 1 : 0
                } else {
                    pos = saved
                    break
                }
            }
            return result
        }

        /// Relational: `<`, `>`, `<=`, `>=`
        mutating func parseRelational() throws -> Int64 {
            var result = try parseShift()
            while true {
                skipWS()
                let saved = pos
                if match("<=") {
                    let rhs = try parseShift()
                    result = result <= rhs ? 1 : 0
                } else if match(">=") {
                    let rhs = try parseShift()
                    result = result >= rhs ? 1 : 0
                } else if peek() == "<", peekAt(1) != "<" {
                    advance()
                    let rhs = try parseShift()
                    result = result < rhs ? 1 : 0
                } else if peek() == ">", peekAt(1) != ">" {
                    advance()
                    let rhs = try parseShift()
                    result = result > rhs ? 1 : 0
                } else {
                    pos = saved
                    break
                }
            }
            return result
        }

        /// Shift: `a << b`, `a >> b` (but not `<<=` or `>>=`)
        mutating func parseShift() throws -> Int64 {
            var result = try parseAdditive()
            while true {
                skipWS()
                let saved = pos
                if match("<<") {
                    // Make sure it's not <<=
                    if peek() == "=" {
                        pos = saved
                        break
                    }
                    let rhs = try parseAdditive()
                    result = result << rhs
                } else if match(">>") {
                    if peek() == "=" {
                        pos = saved
                        break
                    }
                    let rhs = try parseAdditive()
                    result = result >> rhs
                } else {
                    pos = saved
                    break
                }
            }
            return result
        }

        /// Additive: `a + b`, `a - b`
        mutating func parseAdditive() throws -> Int64 {
            var result = try parseMultiplicative()
            while true {
                skipWS()
                if peek() == "+", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseMultiplicative()
                    result = result &+ rhs
                } else if peek() == "-", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseMultiplicative()
                    result = result &- rhs
                } else {
                    break
                }
            }
            return result
        }

        /// Multiplicative: `a * b`, `a / b`, `a % b`
        mutating func parseMultiplicative() throws -> Int64 {
            var result = try parseUnary()
            while true {
                skipWS()
                if peek() == "*", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseUnary()
                    result = result &* rhs
                } else if peek() == "/", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseUnary()
                    result = try ArithParser.divide(result, rhs)
                } else if peek() == "%", peekAt(1) != "=" {
                    advance()
                    let rhs = try parseUnary()
                    result = try ArithParser.remainder(result, rhs)
                } else {
                    break
                }
            }
            return result
        }

        /// Unary prefix: `+expr`, `-expr`, `!expr`, `~expr`
        mutating func parseUnary() throws -> Int64 {
            try ShellStack.check("arithmetic expression")
            skipWS()
            // Prefix increment/decrement: ++VAR / --VAR
            if peek() == "+", peekAt(1) == "+" {
                advance(); advance()
                skipWS()
                guard let name = readIdentifierAfterOptionalDollar() else {
                    throw ShellError.arithmeticError("expected variable after '++'")
                }
                if skipEval { return 0 }
                let newVal = resolveVariable(name) &+ 1
                environment.setVariable(name, value: String(newVal))
                return newVal
            }
            if peek() == "-", peekAt(1) == "-" {
                advance(); advance()
                skipWS()
                guard let name = readIdentifierAfterOptionalDollar() else {
                    throw ShellError.arithmeticError("expected variable after '--'")
                }
                if skipEval { return 0 }
                let newVal = resolveVariable(name) &- 1
                environment.setVariable(name, value: String(newVal))
                return newVal
            }
            if peek() == "+", peekAt(1) != "=" {
                advance()
                return try parseUnary()
            }
            if peek() == "-", peekAt(1) != "=" {
                advance()
                return 0 &- (try parseUnary())
            }
            if peek() == "!", peekAt(1) != "=" {
                advance()
                let val = try parseUnary()
                return val == 0 ? 1 : 0
            }
            if peek() == "~" {
                advance()
                let val = try parseUnary()
                return ~val
            }
            return try parsePrimary()
        }

        /// Primary: number literal, variable reference, or parenthesized expression.
        mutating func parsePrimary() throws -> Int64 {
            skipWS()
            guard let ch = peek() else {
                throw ShellError.arithmeticError("unexpected end of arithmetic expression")
            }

            // Parenthesized expression
            if ch == "(" {
                advance()
                let val = try parseComma()
                skipWS()
                guard peek() == ")" else {
                    throw ShellError.arithmeticError("expected ')' in arithmetic expression")
                }
                advance()
                return val
            }

            // Number literal
            if ch.isNumber {
                return try parseNumber()
            }

            // Variable reference (identifier), with postfix ++/--
            if ch == "_" || ch.isLetter {
                let name = readIdentifier()!
                skipWS()
                if peek() == "+", peekAt(1) == "+" {
                    advance(); advance()
                    if skipEval { return 0 }
                    let val = resolveVariable(name)
                    environment.setVariable(name, value: String(val &+ 1))
                    return val
                }
                if peek() == "-", peekAt(1) == "-" {
                    advance(); advance()
                    if skipEval { return 0 }
                    let val = resolveVariable(name)
                    environment.setVariable(name, value: String(val &- 1))
                    return val
                }
                if skipEval { return 0 }
                return resolveVariable(name)
            }

            // `$NAME` / `$N` references — common inside `$(( $i + 1 ))` and
            // required for `${v:$i:2}` substring offsets.
            if ch == "$" {
                advance()
                var name = readIdentifier() ?? ""
                if name.isEmpty {
                    while let d = peek(), d.isNumber {
                        name.append(d)
                        advance()
                    }
                }
                guard !name.isEmpty else {
                    throw ShellError.arithmeticError("expected variable name after '$'")
                }
                if skipEval { return 0 }
                if let special = environment.resolveSpecialVariable(name) {
                    return Int64(special) ?? 0
                }
                return resolveVariable(name)
            }

            throw ShellError.arithmeticError("unexpected character '\(ch)' in arithmetic expression")
        }

        /// Resolve a variable name to an Int64 value. Unset or non-numeric variables default to 0.
        func resolveVariable(_ name: String) -> Int64 {
            guard let val = environment.getVariable(name) else { return 0 }
            return Int64(val) ?? 0
        }
    }
}

#endif
