#if !targetEnvironment(macCatalyst) && !CHINA_BUILD

import Foundation
import os

/// A foreground, noninteractive invocation of rootshell. The host supplies
/// argv, not shell source. Only a shell's script argument is parsed as code.
/// Each call owns a session, including its cwd, exports and cancellation.
nonisolated struct LocalShellProcess: Sendable {
    typealias SSH = @MainActor @Sendable (SSHConfig, String, ShellCommandIO) async throws -> Int32

    let workspace: String
    private let ssh: SSH

    init(workspace: String, ssh: @escaping SSH = { try await runSSH($0, command: $1, io: $2) }) {
        self.workspace = workspace
        self.ssh = ssh
    }

    func run(
        argv: [String], cwd: String? = nil, stdin: Data? = nil,
        stream: ShellInput? = nil, exports: [String: String] = [:],
        stdout: @escaping @Sendable (Data) -> Void,
        stderr: @escaping @Sendable (Data) -> Void
    ) async throws -> Int32 {
        guard let executable = argv.first, !executable.isEmpty,
              !argv.contains(where: { $0.utf8.contains(0) }),
              workspace.hasPrefix("/"), !workspace.utf8.contains(0), cwd?.utf8.contains(0) != true else {
            throw ShellError.ioError("Invalid executable, argument or working directory")
        }
        let directory = URL(fileURLWithPath: cwd ?? ".", isDirectory: true,
                            relativeTo: URL(fileURLWithPath: workspace, isDirectory: true)).absoluteURL.path
        let sessionID = UUID()
        await BookmarkedLocationsManager.shared.waitUntilSynced()
        try Task.checkCancellation()
        await MainActor.run {
            IOSSystemCommand.configureNoninteractiveSession(sessionID, workingDirectory: directory)
            ios_releaseCurrentSession()
        }

        let token = CancellationToken()
        let io = ShellCommandIO(stdin: stream ?? stdin.map(ShellInput.init), stdout: stdout, stderr: stderr,
                                isCancelled: { token.isCancelled })
        let invocation = Invocation(token: token, ssh: ssh)
        let status: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // ShellInterpreter and the C pipe pump are blocking. Never
                // run them on the main actor or Swift's cooperative pool.
                DispatchQueue.global(qos: .userInitiated).async {
                    let status = invocation.run(argv, sessionID: sessionID, directory: directory, io: io, exports: exports)
                    continuation.resume(returning: status)
                }
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()
        return status
    }

    static func canRun(_ name: String) -> Bool {
        !Invocation.interactive.contains(name) && (ShellBuiltins.lookup(name) != nil
            || Invocation.shells.contains(name) || Invocation.native.contains(name)
            || (commandsAsArray() as? [String])?.contains(name) == true)
    }

    /// Use the same native argv handlers for pipes, substitutions and redirects
    /// in an interactive shell. Its interpreter already owns the working directory.
    static func dispatchClient(_ argv: [String], environment: ShellEnvironment, io: ShellCommandIO) throws -> Int32 {
        guard !Thread.isMainThread, argv.first == "ssh" || argv.first == "scp" else { return 127 }
        let invocation = Invocation(token: CancellationToken(), ssh: { try await runSSH($0, command: $1, io: $2) })
        return try invocation.dispatch(argv, environment: environment, io: io)
    }

    private struct Invocation: Sendable {
        let token: CancellationToken
        let ssh: SSH
        let nativeCommands = IOSSystemCommand()
        let proxy = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

        static let shells: Set<String> = ["sh", "bash", "dash", "zsh"]
        #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
        static var native: Set<String> { baseCommands.union(WasmToolRunner.commands) }
        #else
        static var native: Set<String> { baseCommands }
        #endif
        static let baseCommands: Set<String> = ["ssh", "scp", "ping", "ping6", "command", "which", "help"]
        static let interactive: Set<String> = [
            "merry", "vim", "nvim", "vi", "joe", "less", "hx", "rf", "mosh", "roam", "tssh", "trzsz",
            "sftp", "ssh-copy-id", "editrc", "editprompt", "reset", "clear", "say"
        ]

        func run(_ argv: [String], sessionID: UUID, directory: String, io: ShellCommandIO,
                 exports: [String: String] = [:], removed: Set<String> = []) -> Int32 {
            let key = IOSSystemSessionKey.key(for: sessionID)
            ios_switchSession(key)
            defer {
                ios_closeSession(key)
                IOSSystemSessionKey.release(sessionID)
            }
            // ios_setDirectoryURL silently leaves the old directory selected
            // on failure. Never run a tool in that fallback.
            guard let path = realpath(directory, nil) else {
                io.stderr(Data("sh: \(directory): \(String(cString: strerror(errno)))\n".utf8))
                return 1
            }
            defer { free(path) }
            guard ios_getLogicalPWD(key) as String? == String(cString: path) else {
                io.stderr(Data("sh: cannot enter working directory \(directory)\n".utf8))
                return 1
            }
            let environment = ShellEnvironment(sessionID: sessionID)
            for name in removed { environment.unsetVariable(name) }
            for (name, value) in exports where name != "PWD" { environment.exportVariable(name, value: value) }
            return execute(argv, environment: environment, io: io)
        }

        func execute(_ argv: [String], environment: ShellEnvironment, io: ShellCommandIO) -> Int32 {
            let interpreter = ShellInterpreter(
                environment: environment, cancellationToken: token, io: io, host: dispatch
            )
            let status: Int32
            do {
                let ast: ShellCommand
                if !argv[0].contains("="), Self.shells.contains((argv[0] as NSString).lastPathComponent) {
                    guard let script = try ShellInvocation(argv) else {
                        throw ShellError.ioError("Use sh -c 'command' or sh script")
                    }
                    let source: String
                    switch script.source {
                    case .command(let body):
                        source = body
                    case .file(let file):
                        let path = environment.resolveFileOperand(file)
                        guard interpreter.canOpenFile(path) else { throw ShellError.ioError("Cannot open script in the local shell") }
                        source = try String(contentsOfFile: path, encoding: .utf8)
                    }
                    if script.noExec {
                        try ShellParser.checkSyntax(source)
                        return 0
                    }
                    ast = try ShellParser(tokenizer: ShellTokenizer(source: source)).parse()
                    environment.setPositionalParams(script.arguments, scriptName: script.name)
                    environment.updateOptions { $0 = script.options }
                } else {
                    ast = .simple(SimpleCommand(words: argv.map(ShellWord.singleQuoted)))
                }
                status = try interpreter.execute(ast)
            } catch ShellError.exitSignal(let code) {
                status = code
            } catch ShellError.cancelled {
                return 130
            } catch {
                io.stderr(Data("sh: \(error.localizedDescription)\n".utf8))
                status = 2
            }
            if let trap = interpreter.trapRegistry.getHandler(for: .exit), !io.isCancelled() {
                environment.setLastExitCode(status)
                _ = try? interpreter.execute(trap)
            }
            return status
        }

        /// A new shell inherits only exported values and command assignments.
        /// Pipeline peers must share the same ios_system cwd lease or they can
        /// deadlock waiting on each other. Elsewhere use a private session so
        /// cd, unset and exports are local to the child.
        private func runChildShell(_ argv: [String], parent: ShellEnvironment, io: ShellCommandIO) -> Int32 {
            let exports = parent.snapshotChildProcessEnvironment()
            let removed = parent.snapshotRemovedExports().subtracting(exports.keys)
            let directory = parent.workingDirectory
            if io.sharesNativeSession {
                let child = ShellEnvironment(sessionID: parent.sessionID, allowProcessEnvWrites: false,
                                             isIsolatedContext: true)
                for name in removed { child.unsetVariable(name) }
                for (name, value) in exports { child.exportVariable(name, value: value) }
                return execute(argv, environment: child, io: io)
            }

            let id = UUID()
            DispatchQueue.main.sync {
                IOSSystemCommand.configureNoninteractiveSession(id, workingDirectory: directory)
                ios_releaseCurrentSession()
            }
            defer { ios_switchSession(IOSSystemSessionKey.key(for: parent.sessionID)) }
            let child = Invocation(token: token, ssh: ssh)
            return child.run(argv, sessionID: id, directory: directory, io: io, exports: exports, removed: removed)
        }

        func dispatch(_ argv: [String], environment: ShellEnvironment, io: ShellCommandIO) throws -> Int32 {
            guard !io.isCancelled() else { return 130 }
            guard !argv.contains(where: { $0.utf8.contains(0) }) else {
                throw ShellError.ioError("An argument contains a NUL byte")
            }
            // ios_system treats a leading assignment as an environment
            // prefix. It can never name a bundled executable.
            guard !argv[0].contains("=") else {
                io.stderr(Data("sh: an assignment cannot be an executable name\n".utf8))
                return 127
            }
            let name = (argv[0] as NSString).lastPathComponent
            #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst) && !CHINA_BUILD
            if WasmToolRunner.names.contains(argv[0]) {
                return WasmToolRunner.dispatch(argv, environment: environment, io: io)
            }
            #endif
            switch name {
            case "ssh":
                return wait(io) { await LocalShellProcess.sshCommand(argv, io: io, run: ssh) }
            case "scp":
                let cwd = environment.workingDirectory
                return wait(io) { await LocalShellProcess.scpCommand(argv, cwd: cwd, sessionID: environment.sessionID, io: io) }
            case "ping", "ping6":
                switch PingCommandParser.parse(argv: [name] + argv.dropFirst()) {
                case .success(let config):
                    return wait(io) {
                        await PingCommand.run(config: config) { text in
                            io.stdout(Data(text.replacingOccurrences(of: "\r\n", with: "\n").utf8))
                        }
                    }
                case .help:
                    io.stdout(Data("usage: \(name) [-c count] [-t timeout] host\n".utf8))
                    return 0
                case .error(let message):
                    io.stderr(Data("\(name): \(message)\n".utf8))
                    return 1
                }
            case "help":
                let commands = Set(commandsAsArray() as? [String] ?? []).union(Self.native).union(Self.shells)
                    .subtracting(Self.interactive).sorted().joined(separator: " ")
                io.stdout(Data("""
                Noninteractive rootshell on iOS. Shell builtins, functions, loops, pipes and redirections are available.
                Run ssh [-p port] [-i key] [-J jump] user@host 'command' with a trusted host and saved authentication.
                Use ssh -n inside a read loop to leave stdin for the next iteration.
                Use command -v NAME to check availability. Commands include
                \(commands)

                """.utf8))
                return 0
            case _ where name == "which" || (name == "command" && argv.dropFirst().first == "-v"):
                let names = argv.dropFirst(name == "which" ? 1 : 2)
                var found = !names.isEmpty
                for candidate in names {
                    if !Self.interactive.contains(candidate),
                       Self.native.contains(candidate) || Self.shells.contains(candidate)
                        || ShellBuiltins.lookup(candidate) != nil || environment.getFunction(candidate) != nil
                        || ios_executable(candidate) != 0 {
                        io.stdout(Data((candidate + "\n").utf8))
                    } else { found = false }
                }
                return found ? 0 : 1
            case _ where Self.shells.contains(name):
                return runChildShell(argv, parent: environment, io: io)
            case _ where Self.interactive.contains(name):
                io.stderr(Data("\(name): unavailable without an interactive rootshell terminal\n".utf8))
                return 126
            default:
                break
            }

            let key = IOSSystemSessionKey.key(for: environment.sessionID)
            ios_switchSession(key)
            if environment.isIsolatedContext, environment.workingDirectory != ios_getLogicalPWD(key) as String? {
                io.stderr(Data("sh: \(name): cannot run after cd in an isolated pipeline stage\n".utf8))
                return 1
            }
            LocalShellSession.refreshTailnetProxyEnvironment(owned: proxy)
            let assignments = environment.isIsolatedContext
                ? environment.snapshotChildProcessEnvironment() : environment.snapshotCommandAssignments()
            let command = try ShellInterpreter.commandPrefix(assignments)
                + argv.map(ShellInterpreter.posixShellEscapeForIOSSystem).joined(separator: " ")
            let status = nativeCommands.stream(
                command, session: key, cancellationToken: token,
                isLocallyCancelled: io.isCancelled, stdoutReaderClosed: io.stdoutReaderClosed,
                inputProvider: io.stdin,
                outputSink: { data in io.stdout(data); return !io.isCancelled() }, errorSink: io.stderr
            )
            if status == 127 {
                io.stderr(Data("sh: run help to list available iOS commands\n".utf8))
            }
            return status
        }

        /// Only the blocking interpreter thread waits. Keep the task alive
        /// through cancellation so it cannot write after this call returns.
        private func wait(_ io: ShellCommandIO, operation: @escaping @Sendable () async -> Int32) -> Int32 {
            let done = DispatchSemaphore(value: 0)
            let result = OSAllocatedUnfairLock<Int32>(initialState: 130)
            let task = Task.detached {
                defer { done.signal() }
                guard !io.isCancelled() else { return }
                let code = await operation()
                result.withLock { $0 = code }
            }
            while done.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
                if io.isCancelled() { task.cancel() }
            }
            return result.withLock { $0 }
        }
    }
}
#endif
