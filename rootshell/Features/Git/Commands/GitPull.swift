#if !targetEnvironment(macCatalyst)

import Foundation

/// `git pull`: fetch from a remote and integrate into the current branch.
enum GitPull: GitProgressSubcommand {
    static var helpText: String {
        """
        usage: git pull [<options>] [<repository> [<refspec>]]\r
        \r
            Fetch from and integrate with another repository or a local branch\r
        \r
        Options:\r
            -r, --rebase         Rebase the current branch on top of the upstream branch\r
            --no-rebase          Merge the upstream branch (the default strategy)\r
            --ff-only            Refuse to merge unless a fast-forward is possible\r
            --no-ff, --squash, --no-commit, -X <option>\r
                                 Passed on to git merge\r
            --autostash          Stash local changes around a rebase\r
            -p, --prune, -t, --tags, --depth <n>\r
                                 Passed on to git fetch\r
            -q, --quiet          Suppress status and progress output\r
            --progress           Force progress output\r
            --no-progress        Suppress progress output\r

        """
    }

    private static let mergeFlags = ["ff", "no-ff", "ff-only", "squash", "no-squash", "commit", "no-commit",
                                     "no-edit", "allow-unrelated-histories", "stat", "no-stat"]
    private static let options = GitOptions(GitFetch.optionSpec + mergeFlags.filter { $0 != "no-stat" } + [
        "r|rebase=?", "no-rebase", "n|no-stat", "e|edit", "X|strategy-option=", "s|strategy=", "autostash",
        "no-autostash", "S|gpg-sign=?", "no-gpg-sign", "signoff", "no-signoff", "log=?", "no-log",
        "verify", "no-verify", "summary", "no-summary",
    ])

    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void,
        statusOutput: @escaping @Sendable (String) -> Void,
        progressDefault: Bool
    ) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let names = parsed.positional + parsed.paths
        guard names.count <= 2 else {
            throw GitError.invalidArguments("pulling more than one branch at a time is not supported in this build")
        }
        let quiet = parsed.has("quiet")
        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
        if git_repository_state(repo) == Int32(GIT_REPOSITORY_STATE_MERGE.rawValue) {
            throw GitError.failed("You have not concluded your merge (MERGE_HEAD exists).\nhint: Please, commit your changes before merging.\nfatal: Exiting because of unfinished merge.")
        }

        let trackedRemote = branch.name.flatMap { GitRemoteSupport.configString(repo: repo, "branch.\($0).remote") }
        let trackedMerge = branch.name.flatMap { GitRemoteSupport.configString(repo: repo, "branch.\($0).merge") }
        guard let remoteName = names.first ?? trackedRemote ?? GitRemoteSupport.defaultRemote(repo: repo) else {
            throw GitError.message(1,
                "There is no tracking information for the current branch.\n"
                + "Please specify which branch you want to merge with.\n"
                + "See git-pull(1) for details.\n\n    git pull <remote> <branch>\n\n"
                + "If you wish to set tracking information for this branch you can do so with:\n\n"
                + "    git branch --set-upstream-to=<remote>/<branch> \(branch.name ?? "<branch>")\n")
        }

        let requested = names.count > 1 ? [names[1]] : []
        try GitFetch.perform(repo: repo, remoteName: remoteName, refspecs: requested, parsed: parsed, cols: cols,
                             statusOutput: statusOutput, progressDefault: progressDefault)
        // Nothing was fetched, so there is nothing new to integrate.
        if parsed.has("dry-run") { return 0 }

        // What to integrate: the named branch, or the one this branch tracks.
        let remoteBranch: String
        var target: String
        if let named = requested.first {
            remoteBranch = GitWorktreeStatus.shortRefName(named)
            target = "FETCH_HEAD"
        } else {
            guard let trackedMerge, trackedRemote == remoteName || names.isEmpty else {
                let current = branch.name ?? "<branch>"
                throw GitError.message(1,
                    "There is no tracking information for the current branch.\n"
                    + "Please specify which branch you want to merge with.\n"
                    + "See git-pull(1) for details.\n\n    git pull <remote> <branch>\n\n"
                    + "If you wish to set tracking information for this branch you can do so with:\n\n"
                    + "    git branch --set-upstream-to=\(remoteName)/<branch> \(current)\n")
            }
            remoteBranch = GitWorktreeStatus.shortRefName(trackedMerge)
            target = "\(remoteName)/\(remoteBranch)"
            guard GitRevisions.isRevision(repo: repo, target) else {
                throw GitError.message(1,
                    "Your configuration specifies to merge with the ref '\(trackedMerge)'\n"
                    + "from the remote, but no such ref was fetched.")
            }
        }

        var theirs = try GitRevisions.oid(repo: repo, target)
        var ours = git_oid()
        let hasHead = git_reference_name_to_id(&ours, repo, "HEAD") == 0
        if hasHead {
            if git_oid_equal(&ours, &theirs) != 0 || git_graph_descendant_of(repo, &ours, &theirs) == 1 {
                if !quiet { output("Already up to date.\r\n") }
                return 0
            }
        }
        let fastForward = !hasHead || git_graph_descendant_of(repo, &theirs, &ours) == 1

        // --rebase or pull.rebase picks rebase; otherwise merge.
        var rebase = GitRemoteSupport.configString(repo: repo, "pull.rebase").map { $0 == "true" || $0 == "merges" } ?? false
        var decided = GitRemoteSupport.configString(repo: repo, "pull.rebase") != nil
        var rebaseTyped = false
        var fastForwardTyped: String?
        for option in parsed.options {
            switch option.name {
            case "rebase":
                rebase = option.value != "false"
                rebaseTyped = true
                decided = true
            case "no-rebase":
                rebase = false
                rebaseTyped = true
                decided = true
            case "ff", "no-ff", "ff-only":
                fastForwardTyped = option.name
                decided = true
            case "squash":
                decided = true
            default: break
            }
        }
        let ffConfig = GitRemoteSupport.configString(repo: repo, "pull.ff")
        if ffConfig != nil { decided = true }
        // --ff-only wins over any rebase setting; pull.ff=only gives way
        // only to a rebase asked for on the command line.
        let fastForwardOnly = fastForwardTyped == "ff-only"
            || (fastForwardTyped == nil && ffConfig == "only" && !rebaseTyped)
        if fastForwardOnly {
            rebase = false
            if !fastForward {
                GitDiagnostics.write(
                    "hint: Diverging branches can't be fast-forwarded, you need to either:\r\n"
                    + "hint:\r\nhint: \tgit merge --no-ff\r\nhint:\r\nhint: or:\r\nhint:\r\nhint: \tgit rebase\r\nhint:\r\n"
                    + "hint: Disable this message with \"git config set advice.diverging false\"\r\n",
                    fallback: statusOutput)
                throw GitError.invalidArguments("Not possible to fast-forward, aborting.")
            }
        }

        if !fastForward && !decided {
            GitDiagnostics.write(
                "hint: You have divergent branches and need to specify how to reconcile them.\r\n"
                + "hint: You can do so by running one of the following commands sometime before\r\n"
                + "hint: your next pull:\r\n"
                + "hint:\r\n"
                + "hint:   git config pull.rebase false  # merge\r\n"
                + "hint:   git config pull.rebase true   # rebase\r\n"
                + "hint:   git config pull.ff only       # fast-forward only\r\n"
                + "hint:\r\n"
                + "hint: You can replace \"git config\" with \"git config --global\" to set a default\r\n"
                + "hint: preference for all repositories. You can also pass --rebase, --no-rebase,\r\n"
                + "hint: or --ff-only on the command line to override the configured default per\r\n"
                + "hint: invocation.\r\n", fallback: statusOutput)
            throw GitError.invalidArguments("Need to specify how to reconcile divergent branches.")
        }

        if rebase && !fastForward {
            var rebaseArgs: [String] = []
            if quiet { rebaseArgs.append("--quiet") }
            if parsed.toggle("autostash", off: "no-autostash", default: false) { rebaseArgs.append("--autostash") }
            for value in parsed.values("strategy-option") { rebaseArgs.append("-X\(value)") }
            // FETCH_HEAD does not survive the rebase; name the commit itself.
            rebaseArgs.append(target == "FETCH_HEAD" ? oidFullString(&theirs) : target)
            return try GitRebase.run(repo: repo, workingDirectory: GitDiagnostics.workingDirectory, args: rebaseArgs, cols: cols, output: output)
        }

        var mergeArgs: [String] = []
        for flag in mergeFlags where parsed.has(flag) { mergeArgs.append("--\(flag)") }
        if fastForwardOnly, fastForwardTyped == nil { mergeArgs.append("--ff-only") }
        if ffConfig == "false", fastForwardTyped == nil { mergeArgs.append("--no-ff") }
        if quiet { mergeArgs.append("--quiet") }
        for value in parsed.values("strategy-option") { mergeArgs.append("-X\(value)") }
        if let strategy = parsed.value("strategy") { mergeArgs.append("--strategy=\(strategy)") }

        // The message names the remote the commits came from.
        let (remote, _) = try GitRemoteSupport.open(repo: repo, remoteName)
        let url = git_remote_url(remote).map { String(cString: $0) } ?? remoteName
        git_remote_free(remote)
        var message = "Merge branch '\(remoteBranch)' of \(GitRemoteSupport.displayURL(url))"
        if let current = branch.name, current != "main", current != "master" { message += " into \(current)" }
        mergeArgs += ["-m", message, target == "FETCH_HEAD" ? oidFullString(&theirs) : target]
        return try GitMerge.run(repo: repo, workingDirectory: GitDiagnostics.workingDirectory, args: mergeArgs, cols: cols, output: output)
    }
}

#endif
