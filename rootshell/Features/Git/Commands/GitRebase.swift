#if !targetEnvironment(macCatalyst)

import Foundation

/// `git rebase`: reapply commits on top of another base tip.
enum GitRebase: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git rebase [<options>] [--onto <newbase>] [<upstream> [<branch>]]\r
               git rebase (--continue | --skip | --abort | --quit)\r
        \r
            Reapply commits on top of another base tip\r
        \r
        Options:\r
            --onto <newbase>     Rebase onto the given commit instead of <upstream>\r
            -X <option>          Merge strategy option (ours, theirs, ...)\r
            --autostash          Stash local changes first and restore them after\r
            -q, --quiet          Be quiet\r
            --continue           Resume after resolving conflicts\r
            --skip               Skip the current commit and continue\r
            --abort              Return to the original branch\r

        """
    }

    private static let options = GitOptions([
        "onto=", "continue", "abort", "skip", "quit", "q|quiet", "v|verbose", "stat", "n|no-stat",
        "X|strategy-option=", "s|strategy=", "autostash", "no-autostash", "f|no-ff|force-rebase",
        "i|interactive", "r|rebase-merges=?", "x|exec=", "root", "keep-empty", "no-keep-empty",
        "autosquash", "no-autosquash", "update-refs", "no-update-refs", "no-verify", "verify",
        "fork-point", "no-fork-point", "apply", "m|merge", "empty=", "signoff", "reschedule-failed-exec",
        "committer-date-is-author-date", "ignore-date|reset-author-date", "S|gpg-sign=?", "no-gpg-sign",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["interactive", "exec", "root", "rebase-merges"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git rebase --\(unsupported) is not supported in this build")
        }
        let quiet = parsed.has("quiet")
        func note(_ text: String) {
            if !quiet { GitDiagnostics.write(text + "\r\n", fallback: output) }
        }

        var rebaseOptions = git_rebase_options()
        git_rebase_options_init(&rebaseOptions, UInt32(GIT_REBASE_OPTIONS_VERSION))
        rebaseOptions.merge_options = try GitMergeSupport.mergeOptions(strategyOptions: parsed.values("strategy-option"))
        rebaseOptions.checkout_options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
        // Markers read "HEAD" for the new base, as in git.
        let headLabel = strdup("HEAD")
        defer { free(headLabel) }
        rebaseOptions.checkout_options.our_label = UnsafePointer(headLabel)

        let state = git_repository_state_t(UInt32(git_repository_state(repo)))
        let inProgress = [GIT_REPOSITORY_STATE_REBASE, GIT_REPOSITORY_STATE_REBASE_INTERACTIVE,
                          GIT_REPOSITORY_STATE_REBASE_MERGE].contains(state)
        let resuming = ["continue", "abort", "skip", "quit"].first(where: parsed.has)

        var rebase: OpaquePointer?
        defer { git_rebase_free(rebase) }

        if let resuming {
            guard inProgress else { throw GitError.invalidArguments("no rebase in progress") }
            guard git_rebase_open(&rebase, repo, &rebaseOptions) == 0 else {
                throw GitError.invalidArguments(
                    "this rebase was not started here and cannot be resumed by this build")
            }
            switch resuming {
            case "abort":
                let stash = autostash(repo: repo)
                try lg2Check(git_rebase_abort(rebase), "failed to abort rebase")
                restore(stash, repo: repo, output: output)
                return 0
            case "quit":
                git_repository_state_cleanup(repo)
                return 0
            case "skip":
                try GitMergeSupport.hardReset(repo: repo)
            default:
                if !GitMergeSupport.conflictedPaths(repo: repo).isEmpty {
                    GitDiagnostics.write(
                        GitStyle.fg(GitStyle.errorColor, "error: ")
                        + "Committing is not possible because you have unmerged files.\r\n"
                        + "hint: Fix them up in the work tree, and then use 'git add/rm <file>'\r\n"
                        + "hint: as appropriate to mark resolution and make a commit.\r\n", fallback: output)
                    throw GitError.invalidArguments("Exiting because of an unresolved conflict.")
                }
                // Record the commit that stopped the rebase.
                if let code = try commitCurrent(repo: repo, rebase: rebase!, output: output, quiet: quiet) { return code }
            }
        } else {
            if inProgress {
                throw GitError.invalidArguments(
                    "It seems that there is already a rebase-merge directory, and\n"
                    + "I wonder if you are in the middle of another rebase.  If that is the\ncase, please try\n"
                    + "\tgit rebase (--continue | --abort | --skip)")
            }
            let names = parsed.positional + parsed.paths
            guard names.count <= 2 else { throw GitError.usage("") }

            // `git rebase <upstream> <branch>` switches to <branch> first.
            if names.count == 2 {
                var request = GitHeadSwitch.Request()
                request.target = names[1]
                request.quiet = true
                request.detachesImplicitly = true
                guard case .done(0) = try GitHeadSwitch.run(repo: repo, request: request, output: output) else {
                    throw GitError.invalidArguments("no such branch/commit '\(names[1])'")
                }
            }
            let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
            var upstreamName = names.first
            if upstreamName == nil {
                guard let configured = branch.upstream, !branch.upstreamGone else {
                    throw GitError.message(1, "There is no tracking information for the current branch.\n"
                        + "Please specify which branch you want to rebase against.\n"
                        + "See git-rebase(1) for details.\n\n    git rebase '<branch>'\n")
                }
                upstreamName = configured
            }
            guard let upstreamName else { throw GitError.usage("") }

            var upstream: OpaquePointer?
            guard git_annotated_commit_from_revspec(&upstream, repo, upstreamName) == 0 else {
                throw GitError.invalidArguments("invalid upstream '\(upstreamName)'")
            }
            defer { git_annotated_commit_free(upstream) }
            var onto: OpaquePointer?
            if let ontoName = parsed.value("onto") {
                guard git_annotated_commit_from_revspec(&onto, repo, ontoName) == 0 else {
                    throw GitError.invalidArguments("Does not point to a valid commit '\(ontoName)'")
                }
            }
            defer { git_annotated_commit_free(onto) }

            let stashed = try stashIfAsked(repo: repo, parsed: parsed)
            if stashed == nil { try GitMergeSupport.requireCleanTree(repo: repo, action: "rebase") }

            // Nothing to replay when the branch already sits on its upstream.
            var head = git_oid()
            try lg2Check(git_reference_name_to_id(&head, repo, "HEAD"), "failed to resolve HEAD")
            let target = git_annotated_commit_id(onto ?? upstream).pointee
            var upstreamOid = git_annotated_commit_id(upstream).pointee
            var base = git_oid()
            let hasBase = git_merge_base(&base, repo, &head, &upstreamOid) == 0
            var targetCopy = target
            _ = upstreamOid
            if hasBase, git_oid_equal(&base, &targetCopy) != 0, !parsed.has("force-rebase") {
                if !quiet { output("Current branch \(branch.name ?? "HEAD") is up to date.\r\n") }
                restore(stashed, repo: repo, output: output)
                return 0
            }

            let started = git_rebase_init(&rebase, repo, nil, upstream, onto, &rebaseOptions)
            if started != 0 { restore(stashed, repo: repo, output: output) }
            try lg2Check(started, "failed to start rebase")
            // Like git, note the autostash beside the rebase state so a later
            // --continue or --abort can put it back.
            if let stashed, let gitDir = git_repository_path(repo).map({ String(cString: $0) }) {
                try? stashed.write(toFile: gitDir + "rebase-merge/autostash", atomically: true, encoding: .utf8)
            }
        }
        guard let rebase else { throw GitError.invalidArguments("failed to open rebase") }

        // Replay the remaining commits.
        let total = git_rebase_operation_entrycount(rebase)
        var operation: UnsafeMutablePointer<git_rebase_operation>?
        while true {
            let result = git_rebase_next(&operation, rebase)
            if result == GIT_ITEROVER.rawValue { break }
            let current = git_rebase_operation_current(rebase)
            if total > 0, current != Int.max { note("Rebasing (\(current + 1)/\(total))") }

            let conflicts = GitMergeSupport.conflictedPaths(repo: repo)
            if result != 0 || !conflicts.isEmpty {
                var description = ("", "")
                if var oid = operation?.pointee.id {
                    var commit: OpaquePointer?
                    if git_commit_lookup(&commit, repo, &oid) == 0, let commit {
                        description = GitMergeSupport.describe(commit)
                        git_commit_free(commit)
                    }
                }
                if conflicts.isEmpty { try lg2Check(result, "failed to apply commit") }
                var out = GitOutput(write: output)
                for line in GitMergeSupport.conflictLines(repo: repo, ours: "HEAD", theirs: description.0) { out.line(line) }
                out.flush()
                GitDiagnostics.write(
                    GitStyle.fg(GitStyle.errorColor, "error: ") + "could not apply \(description.0)... \(description.1)\r\n"
                    + "hint: Resolve all conflicts manually, mark them as resolved with\r\n"
                    + "hint: \"git add/rm <conflicted_files>\", then run \"git rebase --continue\".\r\n"
                    + "hint: You can instead skip this commit: run \"git rebase --skip\".\r\n"
                    + "hint: To abort and get back to the state before \"git rebase\", run \"git rebase --abort\".\r\n"
                    + "Could not apply \(description.0)... \(description.1)\r\n", fallback: output)
                return 1
            }
            if let code = try commitCurrent(repo: repo, rebase: rebase, output: output, quiet: true) { return code }
        }

        let headName = git_rebase_orig_head_name(rebase).map { String(cString: $0) }
        var committer: UnsafeMutablePointer<git_signature>?
        git_signature_default(&committer, repo)
        defer { git_signature_free(committer) }
        let stash = autostash(repo: repo)
        try lg2Check(git_rebase_finish(rebase, committer), "failed to finish rebase")
        note("Successfully rebased and updated \(headName ?? "detached HEAD").")
        restore(stash, repo: repo, output: output)
        return 0
    }

    // MARK: - Steps

    /// Commits the operation the rebase is stopped on. Returns an exit code
    /// to stop with, or nil to carry on.
    private static func commitCurrent(repo: OpaquePointer, rebase: OpaquePointer, output: @escaping @Sendable (String) -> Void,
                                      quiet: Bool) throws -> Int32? {
        var committer: UnsafeMutablePointer<git_signature>?
        guard git_signature_default(&committer, repo) == 0 else {
            throw GitError.invalidArguments("unable to auto-detect email address\nhint: set user.name and user.email with git config")
        }
        defer { git_signature_free(committer) }
        var oid = git_oid()
        let result = git_rebase_commit(&oid, rebase, nil, committer, nil, nil)
        // Already upstream, or emptied by conflict resolution: nothing to record.
        if result == GIT_EAPPLIED.rawValue { return nil }
        try lg2Check(result, "failed to commit")
        if !quiet {
            var commit: OpaquePointer?
            if git_commit_lookup(&commit, repo, &oid) == 0, let commit {
                let (short, subject) = GitMergeSupport.describe(commit)
                git_commit_free(commit)
                output("[detached HEAD \(short)] \(subject)\r\n")
            }
        }
        return nil
    }

    /// `--autostash`: put local changes aside for the duration. Returns the
    /// stash commit, or nil when there was nothing to stash.
    private static func stashIfAsked(repo: OpaquePointer, parsed: GitParsedArgs) throws -> String? {
        guard parsed.toggle("autostash", off: "no-autostash", default: false) else { return nil }
        var stasher: UnsafeMutablePointer<git_signature>?
        guard git_signature_default(&stasher, repo) == 0 else { return nil }
        defer { git_signature_free(stasher) }
        var oid = git_oid()
        let result = git_stash_save(&oid, repo, stasher, "autostash", UInt32(GIT_STASH_DEFAULT.rawValue))
        if result == GIT_ENOTFOUND.rawValue { return nil }
        try lg2Check(result, "failed to autostash")
        return oidFullString(&oid)
    }

    /// The autostash recorded for the rebase in progress.
    private static func autostash(repo: OpaquePointer) -> String? {
        guard let gitDir = git_repository_path(repo).map({ String(cString: $0) }) else { return nil }
        return (try? String(contentsOfFile: gitDir + "rebase-merge/autostash", encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Pops the autostash `commit` back onto the working tree.
    private static func restore(_ commit: String?, repo: OpaquePointer, output: @escaping @Sendable (String) -> Void) {
        guard let commit else { return }
        final class Finder {
            let wanted: String
            var index: Int?
            init(_ wanted: String) { self.wanted = wanted }
        }
        let finder = Finder(commit)
        git_stash_foreach(repo, { index, _, oid, payload in
            guard let oid, let payload else { return 0 }
            let finder = Unmanaged<Finder>.fromOpaque(payload).takeUnretainedValue()
            if oidFullString(oid) == finder.wanted { finder.index = index }
            return 0
        }, Unmanaged.passUnretained(finder).toOpaque())
        guard let index = finder.index else { return }
        var options = git_stash_apply_options()
        git_stash_apply_options_init(&options, UInt32(GIT_STASH_APPLY_OPTIONS_VERSION))
        if git_stash_pop(repo, index, &options) == 0 {
            GitDiagnostics.write("Applied autostash.\r\n", fallback: output)
        } else {
            GitDiagnostics.write(
                "Applying autostash resulted in conflicts.\r\nYour changes are safe in the stash.\r\n"
                + "You can run \"git stash pop\" or \"git stash drop\" at any time.\r\n", fallback: output)
        }
    }
}

#endif
