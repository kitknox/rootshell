#if !targetEnvironment(macCatalyst)

import Foundation

// MARK: - shelltest command

/// `shelltest` runs the shell interpreter conformance suite on-device.
///
/// Usage:
///   shelltest              — pure-interpreter tier (deterministic, no ios_system)
///   shelltest process      — noninteractive process host including SSH routing
///   shelltest external     — also run cases that exercise real ios_system commands
///   shelltest <id-prefix>  — run only cases whose id starts with the prefix
extension LocalShellSession {

    func handleShellTestCommand(_ command: String) {
        sessionMode = .scriptRunning
        onTitleChange?("shelltest")
        let arguments = command.split(separator: " ").dropFirst().map(String.init)
        #if !CHINA_BUILD
        if arguments == ["process"] {
            let batcher = outputBatcher
            Task { [weak self] in
                let success: Bool
                do {
                    success = try await LocalShellProcessConformance.run { line in
                        batcher.enqueue(Data(line.replacingOccurrences(of: "\n", with: "\r\n").utf8))
                    }
                } catch {
                    batcher.enqueue(Data("shelltest process: \(error.localizedDescription)\r\n".utf8))
                    success = false
                }
                self?.lastCommandSucceeded = success
                self?.scriptCommandExitCode = success ? 0 : 1
                self?.recoverFromScriptExecution()
            }
            return
        }
        #endif
        // RC files classify Git commands synchronously on the main actor.
        if arguments.contains("git-progress") {
            guard canStreamExternalPipelineCommand("git status"),
                  canStreamExternalPipelineCommand("git commit -m 'update files'"),
                  !canStreamExternalPipelineCommand("git commit"),
                  !canStreamExternalPipelineCommand("git --profile work fetch") else {
                onOutput?("git-progress: FAIL — main-thread Git routing\r\n")
                lastCommandSucceeded = false
                scriptCommandExitCode = 1
                recoverFromScriptExecution()
                return
            }
        }
        commandQueue.async { [weak self] in
            self?.runShellConformanceSuite(arguments: arguments)
        }
    }

    nonisolated private func runShellConformanceSuite(arguments: [String]) {
        guard !hasStopped else { return }
        scriptCancellationToken.reset()

        if arguments.contains("git-progress") {
            var failures = GitProgressSelfTest.run()
            let quotedCommand = "git --no-color clone '/tmp/source  repo' '/tmp/dest  repo'"
            let rewritten = Self.injectGitOptions(["--progress"], into: quotedCommand)
            let expected = "git --progress --no-color clone '/tmp/source  repo' '/tmp/dest  repo'"
            if rewritten != expected {
                failures.append("option injection changed quoted whitespace")
            }
            let classified = GitCommandParser.tokenize("git -C '/tmp/repo with space' fetch")
            if classified != ["git", "-C", "/tmp/repo with space", "fetch"] {
                failures.append("quote-aware Git classification split a global option value")
            }
            for destination in ["destination>archive", "destination|archive"] {
                let quotedOperatorCommand = "git clone source '\(destination)'"
                let quotedOperatorPrepared = Self.preparedGitCommandForIOSSystem(quotedOperatorCommand)
                let quotedOperatorExpected = "git --color=always --progress clone source '\(destination)'"
                if quotedOperatorPrepared != quotedOperatorExpected {
                    failures.append("quoted shell operator disabled Git terminal options")
                }
            }
            for shellOperator in [">", "|"] {
                if !Self.commandContainsUnquotedOutputOperator("git clone source \(shellOperator) archive") {
                    failures.append("unquoted Git output operator was not detected")
                }
            }
            for terminalBoundSuffix in ["< /dev/null", "; echo later", "&", "|| echo failed"] {
                let terminalBoundCommand = "git fetch \(terminalBoundSuffix)"
                let terminalBoundPrepared = Self.preparedGitCommandForIOSSystem(terminalBoundCommand)
                let terminalBoundExpected = "git --color=always --progress fetch \(terminalBoundSuffix)"
                if terminalBoundPrepared != terminalBoundExpected {
                    failures.append("non-output shell operator disabled Git terminal options")
                }
            }
            for subcommand in ["log", "diff", "blame", "reflog"] {
                let argv = ["git", subcommand]
                let raw = Self.preparedGitCommandForIOSSystem(argv.joined(separator: " "))
                let expanded = Self.prepareGitArgvForIOSSystem(argv)
                if !raw.hasSuffix(" | git-pager") || !expanded.hasSuffix(" | git-pager") {
                    failures.append("git \(subcommand) did not select the session-sized pager")
                }
            }
            for command in ["git --no-pager log", "git log | cat", "git log > history"] {
                if Self.preparedGitCommandForIOSSystem(command).contains("git-pager") {
                    failures.append("unexpected pager for \(command)")
                }
            }
            let succeeded = failures.isEmpty
            let lines: [String]
            if succeeded {
                lines = ["git-progress: all checks passed\n"]
            } else {
                lines = failures.map { "git-progress: FAIL — \($0)\n" }
            }
            for line in lines {
                outputBatcher.enqueue(Data(line.replacingOccurrences(of: "\n", with: "\r\n").utf8))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastCommandSucceeded = succeeded
                self.scriptCommandExitCode = succeeded ? 0 : 1
                self.recoverFromScriptExecution()
            }
            return
        }

        let includeExternal = arguments.contains("external") || arguments.contains("--external")
        let filter = arguments.first { $0 != "external" && $0 != "--external" }

        var hooks: ShellConformanceTest.ExternalHooks?
        if includeExternal {
            hooks = ShellConformanceTest.ExternalHooks(
                executeExternal: { [weak self] cmd in
                    self?.runScriptExternalCommand(cmd) ?? 127
                },
                captureExternal: { [weak self] cmd, sink in
                    self?.captureCommandOutput(cmd, outputSink: sink) ?? 127
                }
            )
        }

        let summary = ShellConformanceTest.run(
            filter: filter,
            hooks: hooks,
            isCancelled: { [weak self] in
                guard let self else { return true }
                return self.scriptCancellationToken.isCancelled || self.hasStopped
            },
            emit: { [weak self] line in
                guard let self else { return }
                let terminal = line.replacingOccurrences(of: "\n", with: "\r\n")
                self.outputBatcher.enqueue(Data(terminal.utf8))
            }
        )

        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = summary.failed == 0 && !summary.aborted
            self.lastCommandSucceeded = ok
            self.scriptCommandExitCode = ok ? 0 : 1
            self.recoverFromScriptExecution()
        }
    }
}

#endif
