#if !targetEnvironment(macCatalyst)

import Foundation

/// Protocol for all git subcommand implementations.
protocol GitSubcommand: SendableMetatype {
    /// Help text shown when the user passes `-h` or `--help` to this subcommand.
    static var helpText: String { get }

    /// Execute the subcommand.
    /// - Parameters:
    ///   - repo: Open git_repository pointer (nil for commands that don't need one)
    ///   - args: Remaining arguments after the subcommand name
    ///   - cols: Terminal width in columns (for progress bar sizing)
    ///   - output: Output callback for styled terminal text
    /// - Returns: Exit code (0 for success)
    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void
    ) throws -> Int32
}

/// Commands that resolve pathspecs relative to the shell directory (including git -C).
protocol GitWorkingDirectorySubcommand: GitSubcommand {
    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32
}

extension GitWorkingDirectorySubcommand {
    static func run(repo: OpaquePointer?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        try run(repo: repo, workingDirectory: nil, args: args, cols: cols, output: output)
    }
}

/// Central dispatch table mapping subcommand names to implementations.
enum GitCommandDispatch {
    nonisolated enum RepoRequirement: Sendable {
        case required    // Fail if not in a repo
        case optional    // Try to open, pass nil if not found
        case none        // Don't try to open
    }

    nonisolated struct CommandEntry: Sendable {
        let name: String
        let repoRequirement: RepoRequirement
        let handler: GitSubcommand.Type
        /// Whether `-h` triggers help. False for commands where `-h` has another meaning (e.g. ls-remote).
        let shortHelpFlag: Bool

        init(name: String, repoRequirement: RepoRequirement, handler: GitSubcommand.Type, shortHelpFlag: Bool = true) {
            self.name = name
            self.repoRequirement = repoRequirement
            self.handler = handler
            self.shortHelpFlag = shortHelpFlag
        }
    }

    nonisolated static let commands: [CommandEntry] = [
        CommandEntry(name: "add",          repoRequirement: .required, handler: GitAdd.self),
        CommandEntry(name: "apply",        repoRequirement: .required, handler: GitApply.self),
        CommandEntry(name: "blame",        repoRequirement: .required, handler: GitBlame.self),
        CommandEntry(name: "branch",       repoRequirement: .required, handler: GitBranch.self),
        CommandEntry(name: "cat-file",     repoRequirement: .required, handler: GitCatFile.self),
        CommandEntry(name: "check-ignore", repoRequirement: .required, handler: GitCheckIgnore.self),
        CommandEntry(name: "checkout",     repoRequirement: .required, handler: GitCheckout.self),
        CommandEntry(name: "cherry-pick",  repoRequirement: .required, handler: GitCherryPick.self),
        CommandEntry(name: "clean",        repoRequirement: .required, handler: GitClean.self),
        CommandEntry(name: "clone",        repoRequirement: .none,     handler: GitClone.self),
        CommandEntry(name: "commit",       repoRequirement: .required, handler: GitCommit.self),
        CommandEntry(name: "config",       repoRequirement: .optional, handler: GitConfig.self),
        CommandEntry(name: "describe",     repoRequirement: .required, handler: GitDescribe.self),
        CommandEntry(name: "diff",         repoRequirement: .required, handler: GitDiff.self),
        CommandEntry(name: "fetch",        repoRequirement: .required, handler: GitFetch.self),
        CommandEntry(name: "for-each-ref", repoRequirement: .required, handler: GitForEachRef.self),
        CommandEntry(name: "general",      repoRequirement: .optional, handler: GitGeneral.self),
        CommandEntry(name: "grep",         repoRequirement: .required, handler: GitGrep.self, shortHelpFlag: false),
        CommandEntry(name: "hash-object",  repoRequirement: .optional, handler: GitHashObject.self),
        CommandEntry(name: "index-pack",   repoRequirement: .none,     handler: GitIndexPack.self),
        CommandEntry(name: "init",         repoRequirement: .none,     handler: GitInit.self),
        CommandEntry(name: "log",          repoRequirement: .required, handler: GitLog.self),
        CommandEntry(name: "ls-files",     repoRequirement: .required, handler: GitLsFiles.self),
        CommandEntry(name: "ls-remote",    repoRequirement: .optional, handler: GitLsRemote.self, shortHelpFlag: false),
        CommandEntry(name: "ls-tree",      repoRequirement: .required, handler: GitLsTree.self),
        CommandEntry(name: "merge",        repoRequirement: .required, handler: GitMerge.self),
        CommandEntry(name: "merge-base",   repoRequirement: .required, handler: GitMergeBase.self),
        CommandEntry(name: "mv",           repoRequirement: .required, handler: GitMv.self),
        CommandEntry(name: "pull",         repoRequirement: .required, handler: GitPull.self),
        CommandEntry(name: "push",         repoRequirement: .required, handler: GitPush.self),
        CommandEntry(name: "rebase",       repoRequirement: .required, handler: GitRebase.self),
        CommandEntry(name: "reflog",       repoRequirement: .required, handler: GitReflog.self),
        CommandEntry(name: "remote",       repoRequirement: .required, handler: GitRemote.self),
        CommandEntry(name: "reset",        repoRequirement: .required, handler: GitReset.self),
        CommandEntry(name: "restore",      repoRequirement: .required, handler: GitRestore.self),
        CommandEntry(name: "rev-list",     repoRequirement: .required, handler: GitRevList.self),
        CommandEntry(name: "rev-parse",    repoRequirement: .required, handler: GitRevParse.self),
        CommandEntry(name: "revert",       repoRequirement: .required, handler: GitRevert.self),
        CommandEntry(name: "rm",           repoRequirement: .required, handler: GitRm.self),
        CommandEntry(name: "shortlog",     repoRequirement: .required, handler: GitShortlog.self),
        CommandEntry(name: "show",         repoRequirement: .required, handler: GitShow.self),
        CommandEntry(name: "show-index",   repoRequirement: .none,     handler: GitShowIndex.self),
        CommandEntry(name: "show-ref",     repoRequirement: .required, handler: GitShowRef.self),
        CommandEntry(name: "stash",        repoRequirement: .required, handler: GitStash.self),
        CommandEntry(name: "status",       repoRequirement: .required, handler: GitStatus.self),
        CommandEntry(name: "switch",       repoRequirement: .required, handler: GitSwitch.self),
        CommandEntry(name: "symbolic-ref", repoRequirement: .required, handler: GitSymbolicRef.self),
        CommandEntry(name: "tag",          repoRequirement: .required, handler: GitTag.self),
        CommandEntry(name: "update-ref",   repoRequirement: .required, handler: GitUpdateRef.self),
        CommandEntry(name: "worktree",     repoRequirement: .required, handler: GitWorktree.self),
    ]

    nonisolated static func supportsProgress(_ subcommand: String) -> Bool {
        commands.first(where: { $0.name == subcommand })?.handler is GitProgressSubcommand.Type
    }

    /// `git version`. Reports a git release for scripts that parse the
    /// number, and the libgit2 behind it.
    nonisolated static var versionText: String {
        "git version 2.40.0 (rootshell, libgit2 \(LIBGIT2_VERSION))\r\n"
    }

    /// `git help`: the general usage text.
    nonisolated static let usageText = """
        usage: git [-C <path>] [-c <name>=<value>] [--git-dir=<path>] [--no-pager]\r
                   [--color=<when>] <command> [<args>]\r
        \r
        Options (interactive shell only):\r
          --ssh-key <name>    Use a specific SSH key for remote operations\r
          --password          Prompt for SSH password before connecting\r
          --profile <name>    Use a connection profile\r
        \r
        start a working area\r
           clone      Clone a repository into a new directory\r
           init       Create an empty Git repository\r
        \r
        work on the current change\r
           add        Add file contents to the index\r
           mv         Move or rename a file, a directory, or a symlink\r
           restore    Restore working tree files\r
           rm         Remove files from the working tree and from the index\r
        \r
        examine the history and state\r
           blame      Show what revision and author last modified each line\r
           diff       Show changes between commits, commit and working tree, etc\r
           grep       Print lines matching a pattern\r
           log        Show commit logs\r
           show       Show various types of objects\r
           status     Show the working tree status\r
        \r
        grow, mark and tweak your common history\r
           branch     List, create, or delete branches\r
           commit     Record changes to the repository\r
           merge      Join two or more development histories together\r
           rebase     Reapply commits on top of another base tip\r
           reset      Reset current HEAD to the specified state\r
           switch     Switch branches\r
           tag        Create, list, delete or verify a tag object\r
        \r
        collaborate\r
           fetch      Download objects and refs from another repository\r
           pull       Fetch from and integrate with another repository or a local branch\r
           push       Update remote refs along with associated objects\r
        \r
        'git help -a' lists every command; 'git <command> -h' describes one.\r

        """

    /// Layers `-c name=value` settings over the repository's config files.
    private static func applyConfigOverrides(_ overrides: [String], repo: OpaquePointer) throws {
        for override in overrides where !override.contains(".") {
            throw GitError.invalidArguments("key does not contain a section: \(override.prefix { $0 != "=" })")
        }
        var config: OpaquePointer?
        try lg2Check(git_repository_config(&config, repo), "failed to open config")
        defer { git_config_free(config) }
        // A bare name means true, as on git's command line.
        let values = overrides.map { $0.contains("=") ? $0 : $0 + "=true" }
        var pointers: [UnsafePointer<CChar>?] = values.map { UnsafePointer(strdup($0)) }
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        var backend: UnsafeMutablePointer<git_config_backend>?
        try lg2Check(git_config_backend_from_values(&backend, &pointers, pointers.count, nil),
                     "invalid -c setting")
        try lg2Check(git_config_add_backend(config, backend, GIT_CONFIG_LEVEL_APP, repo, 1),
                     "failed to apply -c settings")
    }

    /// Look up and run a subcommand.
    /// Throws `GitError.editorNeeded` if the subcommand requires an editor (e.g., `git commit` without `-m`).
    static func run(
        subcommand: String,
        workingDirectory: String,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void,
        statusOutput: (@Sendable (String) -> Void)? = nil,
        progressDefault: Bool = true,
        gitDir: String? = nil,
        configOverrides: [String] = []
    ) throws -> Int32 {
        let diagnosticOutput = statusOutput ?? output
        if subcommand == "version" {
            output(versionText)
            return 0
        }
        if subcommand == "help" {
            let topic = args.first { !$0.hasPrefix("-") }
            if let topic, let entry = commands.first(where: { $0.name == topic }) {
                output(entry.handler.helpText)
            } else if args.contains("-a") || args.contains("--all") {
                output("available git commands\r\n\r\n" + commands.map { "  \($0.name)\r\n" }.joined())
            } else if let topic {
                diagnosticOutput("No manual entry for git-\(topic)\r\n")
                return 1
            } else {
                output(usageText)
            }
            return 0
        }
        guard let entry = commands.first(where: { $0.name == subcommand }) else {
            diagnosticOutput("git: '\(subcommand)' is not a git command. See 'git --help'.\r\n")
            // Offer the nearest names, as git does.
            func distance(_ a: String, _ b: String) -> Int {
                let lhs = Array(a), rhs = Array(b)
                var row = Array(0...rhs.count)
                for i in 1...max(lhs.count, 1) where !lhs.isEmpty {
                    var previous = row[0]
                    row[0] = i
                    for j in 1...max(rhs.count, 1) where !rhs.isEmpty {
                        let current = row[j]
                        var best = min(row[j] + 1, row[j - 1] + 1, previous + (lhs[i - 1] == rhs[j - 1] ? 0 : 1))
                        // An adjacent swap ("stauts") counts once.
                        if i > 1, j > 1, lhs[i - 1] == rhs[j - 2], lhs[i - 2] == rhs[j - 1] { best = min(best, previous) }
                        row[j] = best
                        previous = current
                    }
                }
                return row[rhs.count]
            }
            let near = commands.map(\.name).filter { $0.hasPrefix(subcommand) || distance($0, subcommand) <= 2 }
            if !near.isEmpty {
                diagnosticOutput("\r\nThe most similar command\(near.count == 1 ? " is" : "s are")\r\n"
                    + near.map { "\t\($0)\r\n" }.joined())
            }
            return 1
        }

        // Check for help flags before opening the repo so help works outside a repository.
        // Only consider flags before "--" (option terminator) so that
        // `git checkout -- -h` treats `-h` as a pathspec, not a help request.
        // rev-parse echoes or quotes its arguments, so there only the first one counts.
        let optionArgs = subcommand == "rev-parse" ? args.prefix(1) : args.prefix(while: { $0 != "--" })
        if optionArgs.contains("--help") || (entry.shortHelpFlag && optionArgs.contains("-h")) {
            output(entry.handler.helpText)
            return 0
        }

        var repo: OpaquePointer?
        // --git-dir names the repository outright instead of searching upward.
        let location = gitDir.map {
            $0.hasPrefix("/") ? $0 : (workingDirectory as NSString).appendingPathComponent($0)
        } ?? workingDirectory
        let openFlags = gitDir == nil ? 0 : GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue

        let quotesOnly = subcommand == "rev-parse" && args.first == "--sq-quote"
        switch quotesOnly ? .none : entry.repoRequirement {
        case .required:
            let result = git_repository_open_ext(&repo, location, openFlags, nil)
            if result != 0 {
                diagnosticOutput(GitError.notARepository.styledDescription)
                return 128
            }
        case .optional:
            let result = git_repository_open_ext(&repo, location, openFlags, nil)
            if result != 0 && result != GIT_ENOTFOUND.rawValue {
                // Propagate real errors (permissions, corrupt .git, etc.);
                // only swallow "no repository found here"
                let lg2err = git_error_last()
                let detail: String
                if let lg2err, let msg = lg2err.pointee.message {
                    detail = String(cString: msg)
                } else {
                    detail = "unknown error"
                }
                diagnosticOutput(GitStyle.fg(GitStyle.errorColor, "fatal: \(detail)\r\n"))
                return 128
            }
        case .none:
            break
        }

        defer {
            if let repo {
                git_repository_free(repo)
            }
        }

        GitDiagnostics.install(diagnosticOutput)
        GitDiagnostics.workingDirectory = workingDirectory
        defer {
            GitDiagnostics.install(nil)
            GitDiagnostics.workingDirectory = nil
        }

        if let repo, !configOverrides.isEmpty {
            try applyConfigOverrides(configOverrides, repo: repo)
        }

        do {
            if let command = entry.handler as? GitWorkingDirectorySubcommand.Type {
                return try command.run(repo: repo, workingDirectory: workingDirectory, args: args,
                                       cols: cols, output: output)
            }
            if let progressCommand = entry.handler as? GitProgressSubcommand.Type {
                return try progressCommand.run(
                    repo: repo,
                    args: args,
                    cols: cols,
                    output: output,
                    statusOutput: diagnosticOutput,
                    progressDefault: progressDefault
                )
            }
            return try entry.handler.run(repo: repo, args: args, cols: cols, output: output)
        } catch let error as GitError {
            // Let editorNeeded propagate to GitCommand for editor launching
            if case .editorNeeded = error { throw error }
            diagnosticOutput(error.styledDescription)
            if case .usage = error { diagnosticOutput(entry.handler.helpText) }
            return error.exitCode
        } catch {
            diagnosticOutput(GitStyle.fg(GitStyle.errorColor, "fatal: \(error.localizedDescription)\r\n"))
            return 128
        }
    }
}

#endif
