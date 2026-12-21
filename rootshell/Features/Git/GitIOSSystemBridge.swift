#if !targetEnvironment(macCatalyst)

import Foundation
import OSLog

// MARK: - ios_system entry point

/// Entry point for `git` when invoked via ios_system.
/// ios_system calls this as `int git_main(int argc, char* argv[])` on a background thread
/// with `ios_get_thread_stdout()` already redirected to the appropriate pipe.
///
/// Unlike MtrIOSSystemBridge which needs a pipe pair (MtrCommand is @MainActor + async),
/// GitCommandDispatch.run() is a synchronous static function that works on any thread.
/// We call it directly and write output to thread_stdout.
@_cdecl("git_main")
func git_main(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    // Capture working directory early (safe from concurrent CWD changes)
    let workingDirectory: String
    if let cwd = getcwd(nil, 0) {
        workingDirectory = String(cString: cwd)
        free(cwd)
    } else {
        workingDirectory = FileManager.default.currentDirectoryPath
    }

    // Parse using the argv-based path (no string round-trip that would
    // break arguments containing spaces, e.g. git add "My File.swift")
    let parseResult = GitCommandParser.parseArgs(
        IOSSystemBridge.arguments(argc: argc, argv: argv),
        workingDirectory: workingDirectory
    )

    switch parseResult {
    case .error(let message):
        IOSSystemBridge.writeError("\(message)\n")
        IOSSystemBridge.writeError(GitCommandDispatch.usageText.replacingOccurrences(of: "\r\n", with: "\n"))
        return 129

    case .help:
        IOSSystemBridge.write(GitCommandDispatch.usageText.replacingOccurrences(of: "\r\n", with: "\n"))
        return 0

    case .success(let config):
        // Auth flags require interactive mode (password prompts, Keychain access).
        // When invoked via ios_system, there's no way to interact with the user mid-command.
        if config.sshKeyName != nil || config.forcePassword || config.profileName != nil {
            IOSSystemBridge.writeError("git: --ssh-key, --password, and --profile require interactive mode\n")
            IOSSystemBridge.writeError("hint: run the command without piping or redirection\n")
            return 1
        }

        // The shell marks terminal-bound commands with --color=always; without
        // it stdout is a pipe, a file or a command substitution.
        return gitExecute(config: config, colorEnabled: config.colorMode == .always,
                          piped: config.colorMode == .auto)
    }
}

// MARK: - Execution

private let logger = Logger(subsystem: "com.kk2.rootshell", category: "git-bridge")

/// Nonisolated helpers for git bridge (runs on ios_system background threads).
private enum GitBridgeConstants {
    /// ANSI SGR sequence pattern for stripping color codes.
    nonisolated static let sgrPattern = try! NSRegularExpression(pattern: "\u{1b}\\[[0-9;]*m")
}

private func gitExecute(config: GitCommandParser.GitCommandConfig, colorEnabled: Bool, piped: Bool) -> Int32 {
    // Ensure libgit2 is initialized
    _ = GitInitializer.initOnce

    // Per-invocation init/shutdown (ref-counted)
    git_libgit2_init()
    defer { git_libgit2_shutdown() }

    // Keep stdout and human-readable status/progress separate. ios_system's
    // pipeline executor forwards stdout downstream while leaving stderr on the
    // terminal unless the user explicitly redirects or merges it.
    guard let threadStdout = ios_get_thread_stdout() else {
        IOSSystemBridge.write("git: no output stream available\n")
        return 1
    }
    let threadStderr = ios_get_thread_stderr() ?? threadStdout

    // Commands end lines with \r\n for the terminal, where a progress bar on
    // stderr can switch off the session's LF normalization. A pipe or file
    // gets plain \n so `$(git rev-parse HEAD)` and `git ... > file` are clean.
    // An explicit --progress keeps \r\n: its output is usually on screen.
    let plainNewlines = piped && !config.args.contains("--progress")

    let makeOutputCallback: (UnsafeMutablePointer<FILE>, Bool) -> @Sendable (String) -> Void = { file, isStdout in
        nonisolated(unsafe) let stream = file
        return { text in
            var rendered = text

            // Strip ANSI SGR sequences when color is disabled. Terminal
            // progress controls are confined to stderr by this point.
            if !colorEnabled {
                let range = NSRange(rendered.startIndex..., in: rendered)
                rendered = GitBridgeConstants.sgrPattern.stringByReplacingMatches(
                    in: rendered,
                    range: range,
                    withTemplate: ""
                )
            }
            if isStdout && plainNewlines {
                rendered = rendered.replacingOccurrences(of: "\r\n", with: "\n")
            }

            // fwrite keeps the NULs of `-z` output that fputs would stop at.
            var utf8 = rendered
            let failed = utf8.withUTF8 { bytes in
                fwrite(bytes.baseAddress, 1, bytes.count, stream) != bytes.count || fflush(stream) != 0
            }
            // The reader went away (the pager quit): let long walks stop.
            if failed && isStdout { GitDiagnostics.isOutputClosed = true }
        }
    }
    let outputCb = makeOutputCallback(threadStdout, true)
    let statusOutputCb = makeOutputCallback(threadStderr, false)

    GitDiagnostics.isOutputClosed = false
    GitDiagnostics.isTerminal = !piped && colorEnabled
    // File contents go out byte for byte, whatever the line-ending policy.
    nonisolated(unsafe) let rawStream = threadStdout
    GitDiagnostics.installRaw { bytes in
        if fwrite(bytes.baseAddress, 1, bytes.count, rawStream) != bytes.count || fflush(rawStream) != 0 {
            GitDiagnostics.isOutputClosed = true
        }
    }
    defer {
        GitDiagnostics.installRaw(nil)
        GitDiagnostics.isTerminal = true
        GitDiagnostics.isOutputClosed = false
    }

    let subcommand = config.subcommand

    // Get terminal width from environment (set by ios_system session)
    let cols = ios_getenv("COLUMNS").flatMap { UInt16(String(cString: $0)) } ?? 80

    let exitCode: Int32
    do {
        exitCode = try GitCommandDispatch.run(
            subcommand: subcommand,
            workingDirectory: config.workingDirectory,
            args: config.args,
            cols: cols,
            output: outputCb,
            statusOutput: statusOutputCb,
            progressDefault: false,
            gitDir: config.gitDir,
            configOverrides: config.configOverrides
        )
    } catch let error as GitError {
        if case .editorNeeded = error {
            // Editor flow can't work through ios_system (no interactive UI access)
            statusOutputCb("error: editor required for this operation\n")
            statusOutputCb("hint: use -m to specify a commit message, or run git commit interactively\n")
            return 1
        }
        statusOutputCb(error.styledDescription)
        return error.exitCode
    } catch {
        statusOutputCb("fatal: \(error.localizedDescription)\n")
        return 128
    }

    logger.debug("git \(subcommand) exited with code \(exitCode)")
    return exitCode
}

#endif // !targetEnvironment(macCatalyst)
