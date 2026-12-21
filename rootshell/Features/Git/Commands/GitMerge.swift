#if !targetEnvironment(macCatalyst)

import Foundation

/// `git merge`: join two development histories together.
enum GitMerge: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git merge [<options>] [<commit>]\r
               git merge --abort\r
               git merge --continue\r
        \r
            Join two or more development histories together\r
        \r
        Options:\r
            --ff, --no-ff, --ff-only  Control fast-forwarding\r
            --no-commit               Merge but stop before committing\r
            --squash                  Stage the merged changes without a merge commit\r
            -m, --message <msg>       Merge commit message\r
            -X <option>               ours, theirs, ignore-space-change, patience, ...\r
            -s ours                   Record the merge but keep our tree\r
            --allow-unrelated-histories\r
            --stat, -n, --no-stat     Show or hide the diffstat\r
            -q, --quiet               Be quiet\r
            --abort                   Abort the current merge\r
            --continue                Conclude the merge after resolving conflicts\r

        """
    }

    private static let options = GitOptions([
        "no-commit", "commit", "ff", "no-ff", "ff-only", "squash", "no-squash", "m|message=", "F|file=",
        "e|edit", "no-edit", "X|strategy-option=", "s|strategy=", "q|quiet", "v|verbose", "stat",
        "n|no-stat", "summary", "no-summary", "abort", "continue", "quit", "allow-unrelated-histories",
        "no-verify", "verify", "S|gpg-sign=?", "no-gpg-sign", "log=?", "no-log", "signoff", "no-signoff",
        "autostash", "no-autostash", "progress", "no-progress", "into-name=", "rerere-autoupdate",
        "no-rerere-autoupdate", "overwrite-ignore", "no-overwrite-ignore",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let quiet = parsed.has("quiet")
        func note(_ text: String) {
            GitDiagnostics.write(text + "\r\n", fallback: output)
        }
        let merging = git_repository_state(repo) == Int32(GIT_REPOSITORY_STATE_MERGE.rawValue)

        if parsed.has("abort") {
            guard merging else {
                throw GitError.invalidArguments("There is no merge to abort (MERGE_HEAD missing).")
            }
            try abort(repo: repo)
            return 0
        }
        if parsed.has("quit") {
            git_repository_state_cleanup(repo)
            return 0
        }
        if parsed.has("continue") {
            guard merging else {
                throw GitError.invalidArguments("There is no merge in progress (MERGE_HEAD missing).")
            }
            return try GitCommit.run(repo: repo, workingDirectory: workingDirectory, args: ["--no-edit"],
                                     cols: cols, output: output)
        }
        if merging {
            throw GitError.invalidArguments(
                "You have not concluded your merge (MERGE_HEAD exists).\nPlease, commit your changes before you merge.")
        }

        // What to merge: the named commit, or the branch's upstream.
        let current = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
        var names = parsed.positional + parsed.paths
        if names.isEmpty {
            guard let upstream = current.upstream, !current.upstreamGone else {
                throw GitError.invalidArguments("No remote for the current branch.")
            }
            names = [upstream]
        }
        guard names.count == 1 else {
            throw GitError.invalidArguments("merging more than one commit at a time is not supported in this build")
        }
        let name = names[0]
        var theirs: OpaquePointer?
        guard git_annotated_commit_from_revspec(&theirs, repo, name) == 0, let theirs else {
            throw GitError.message(1, "merge: \(name) - not something we can merge")
        }
        defer { git_annotated_commit_free(theirs) }
        var theirOid = git_annotated_commit_id(theirs).pointee
        var theirCommit: OpaquePointer?
        try lg2Check(git_commit_lookup(&theirCommit, repo, &theirOid), "failed to read '\(name)'")
        defer { git_commit_free(theirCommit) }

        var analysis = git_merge_analysis_t(rawValue: 0)
        var preference = git_merge_preference_t(rawValue: 0)
        var heads: [OpaquePointer?] = [theirs]
        try lg2Check(git_merge_analysis(&analysis, &preference, repo, &heads, 1), "failed to analyze merge")
        func has(_ flag: git_merge_analysis_t) -> Bool { analysis.rawValue & flag.rawValue != 0 }

        let fastForwardMode = parsed.options.last { ["ff", "no-ff", "ff-only"].contains($0.name) }?.name
        let squash = parsed.toggle("squash", off: "no-squash", default: false)
        let commits = parsed.toggle("commit", off: "no-commit", default: true)
        let showStat = !quiet && parsed.toggle("stat", off: "no-stat", default: true)
        var out = GitOutput(write: output)

        if has(GIT_MERGE_ANALYSIS_UP_TO_DATE) {
            if !quiet { out.line("Already up to date.") }
            out.flush()
            return 0
        }

        let ours = GitRevisions.headCommit(repo: repo)
        defer { git_commit_free(ours) }

        // Fast-forward: move the branch, no new commit.
        if has(GIT_MERGE_ANALYSIS_UNBORN) || (has(GIT_MERGE_ANALYSIS_FASTFORWARD) && fastForwardMode != "no-ff" && !squash) {
            if let ours, !quiet {
                out.line("Updating \(oidShortString(git_commit_id(ours)))..\(oidShortString(&theirOid))")
                out.flush()
            }
            let blockers = GitCheckoutBlockers()
            var checkout = git_checkout_options()
            git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            checkout.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            blockers.attach(to: &checkout)
            var tree: OpaquePointer?
            try lg2Check(git_commit_tree(&tree, theirCommit), "failed to read '\(name)'")
            defer { git_tree_free(tree) }
            let result = git_checkout_tree(repo, tree, &checkout)
            if result != 0, !blockers.isEmpty {
                blockers.report(action: "merge", before: "merge", output: output)
                return 1
            }
            try lg2Check(result, "failed to update working tree")
            try moveHead(repo: repo, to: &theirOid, logMessage: "merge \(name): Fast-forward")
            if !quiet { out.line("Fast-forward") }
            if showStat, let ours { try writeStat(repo: repo, from: ours, to: theirCommit!, cols: cols, out: &out) }
            out.flush()
            return 0
        }

        if fastForwardMode == "ff-only" {
            throw GitError.invalidArguments("Not possible to fast-forward, aborting.")
        }
        guard let ours else { throw GitError.invalidArguments("could not resolve HEAD") }

        var base = git_oid()
        var ourOid = git_commit_id(ours).pointee
        if git_merge_base(&base, repo, &ourOid, &theirOid) != 0, !parsed.has("allow-unrelated-histories") {
            throw GitError.invalidArguments("refusing to merge unrelated histories")
        }

        let message = try mergeMessage(repo: repo, parsed: parsed, name: name, current: current.name,
                                       workingDirectory: workingDirectory)
        let strategy = parsed.value("strategy")
        if let strategy, !["ours", "ort", "recursive", "resolve"].contains(strategy) {
            throw GitError.invalidArguments("Could not find merge strategy '\(strategy)'.")
        }

        // `-s ours` records the merge and keeps our tree untouched.
        if strategy == "ours" {
            if squash {
                if !quiet {
                    out.line("Squash commit -- not updating HEAD")
                    out.flush()
                    note("Automatic merge went well; stopped before committing as requested")
                }
                return 0
            }
            if !commits {
                // Leave the merge for `git commit` to conclude, the tree as it is.
                let gitDir = git_repository_path(repo).map { String(cString: $0) } ?? ""
                try (oidFullString(&theirOid) + "\n").write(toFile: gitDir + "MERGE_HEAD", atomically: true, encoding: .utf8)
                try "".write(toFile: gitDir + "MERGE_MODE", atomically: true, encoding: .utf8)
                try message.write(toFile: gitDir + "MERGE_MSG", atomically: true, encoding: .utf8)
                if !quiet { note("Automatic merge went well; stopped before committing as requested") }
                return 0
            }
            var tree: OpaquePointer?
            try lg2Check(git_commit_tree(&tree, ours), "failed to read HEAD")
            defer { git_tree_free(tree) }
            try createMergeCommit(repo: repo, tree: tree!, ours: ours, theirs: theirCommit!, message: message, name: name)
            if !quiet { out.line("Merge made by the 'ours' strategy.") }
            out.flush()
            return 0
        }

        var mergeOptions = try GitMergeSupport.mergeOptions(strategyOptions: parsed.values("strategy-option"))
        var ourTree: OpaquePointer?
        var theirTree: OpaquePointer?
        try lg2Check(git_commit_tree(&ourTree, ours), "failed to read HEAD")
        try lg2Check(git_commit_tree(&theirTree, theirCommit), "failed to read '\(name)'")
        let baseTree = GitMergeSupport.baseTree(repo: repo, ours, theirCommit!)
        defer {
            git_tree_free(ourTree)
            git_tree_free(theirTree)
            git_tree_free(baseTree)
        }
        let blocked = try GitCheckoutBlockers(repo: repo, incomingFrom: baseTree, to: theirTree)
        if !blocked.isEmpty {
            blocked.report(action: "merge", before: "merge", output: output)
            note("Merge with strategy ort failed.")
            return 2
        }
        let autoMerged = GitMergeSupport.autoMergedPaths(repo: repo, base: baseTree, ours: ourTree, theirs: theirTree)

        let blockers = GitCheckoutBlockers()
        let result = GitMergeSupport.withCheckout(ours: "HEAD", theirs: name, blockers: blockers) { checkout in
            git_merge(repo, &heads, 1, &mergeOptions, &checkout)
        }
        if result != 0, !blockers.isEmpty {
            git_repository_state_cleanup(repo)
            blockers.report(action: "merge", before: "merge", output: output)
            note("Merge with strategy ort failed.")
            return 2
        }
        try lg2Check(result, "merge failed")

        let gitDir = git_repository_path(repo).map { String(cString: $0) } ?? ""
        let conflicts = GitMergeSupport.conflictedPaths(repo: repo)
        if !quiet {
            let announced = Set(autoMerged).union(conflicts.filter { $0.ours && $0.theirs }.map(\.path)).sorted()
            for path in announced { out.line("Auto-merging \(path)") }
        }
        if !conflicts.isEmpty {
            // Leave the message git would, with the conflict list as comments.
            let list = conflicts.map { "#\t\($0.path)\n" }.joined()
            try? (message + "\n# Conflicts:\n" + list).write(toFile: gitDir + "MERGE_MSG", atomically: true, encoding: .utf8)
            for line in GitMergeSupport.conflictLines(repo: repo, ours: "HEAD", theirs: name) { out.line(line) }
            out.line("Automatic merge failed; fix conflicts and then commit the result.")
            out.flush()
            return 1
        }
        try? message.write(toFile: gitDir + "MERGE_MSG", atomically: true, encoding: .utf8)

        if squash {
            git_repository_state_cleanup(repo)
            if !quiet {
                out.line("Squash commit -- not updating HEAD")
                out.flush()
                note("Automatic merge went well; stopped before committing as requested")
            }
            return 0
        }
        if !commits {
            if !quiet { note("Automatic merge went well; stopped before committing as requested") }
            return 0
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }
        var treeOid = git_oid()
        try lg2Check(git_index_write_tree(&treeOid, index), "failed to write tree")
        var tree: OpaquePointer?
        try lg2Check(git_tree_lookup(&tree, repo, &treeOid), "failed to read tree")
        defer { git_tree_free(tree) }
        try createMergeCommit(repo: repo, tree: tree!, ours: ours, theirs: theirCommit!, message: message, name: name)
        git_repository_state_cleanup(repo)

        if !quiet { out.line("Merge made by the 'ort' strategy.") }
        if showStat, let merged = GitRevisions.headCommit(repo: repo) {
            defer { git_commit_free(merged) }
            try writeStat(repo: repo, from: ours, to: merged, cols: cols, out: &out)
        }
        out.flush()
        return 0
    }

    // MARK: - Pieces

    /// `Merge branch 'topic' into dev`, or the message given on the command line.
    private static func mergeMessage(repo: OpaquePointer, parsed: GitParsedArgs, name: String, current: String?,
                                     workingDirectory: String?) throws -> String {
        if parsed.has("message") {
            return GitCommit.cleanup(parsed.values("message").joined(separator: "\n\n"), stripComments: false)
        }
        if let file = parsed.value("file") {
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            let path = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw GitError.invalidArguments("could not read file '\(file)'")
            }
            return GitCommit.cleanup(text, stripComments: false)
        }
        var subject = "Merge commit '\(name)'"
        var reference: OpaquePointer?
        if git_reference_dwim(&reference, repo, name) == 0, let reference {
            defer { git_reference_free(reference) }
            let full = String(cString: git_reference_name(reference))
            let short = GitWorktreeStatus.shortRefName(full)
            if full.hasPrefix("refs/heads/") { subject = "Merge branch '\(short)'" }
            else if full.hasPrefix("refs/remotes/") { subject = "Merge remote-tracking branch '\(short)'" }
            else if full.hasPrefix("refs/tags/") { subject = "Merge tag '\(short)'" }
        }
        // git leaves the destination out for the default branch names.
        if let current, current != "main", current != "master" { subject += " into \(current)" }
        return subject + "\n"
    }

    private static func createMergeCommit(repo: OpaquePointer, tree: OpaquePointer, ours: OpaquePointer,
                                          theirs: OpaquePointer, message: String, name: String) throws {
        var author: UnsafeMutablePointer<git_signature>?
        var committer: UnsafeMutablePointer<git_signature>?
        guard git_signature_default_from_env(&author, &committer, repo) == 0 else {
            throw GitError.invalidArguments("unable to auto-detect email address\nhint: set user.name and user.email with git config")
        }
        defer {
            git_signature_free(author)
            git_signature_free(committer)
        }
        var parents: [OpaquePointer?] = [ours, theirs]
        var oid = git_oid()
        try lg2Check(git_commit_create(&oid, repo, nil, author, committer, nil, message, tree, 2, &parents),
                     "failed to create merge commit")
        try moveHead(repo: repo, to: &oid, logMessage: "merge \(name): Merge made by the 'ort' strategy.")
    }

    /// Points the current branch (or a detached HEAD) at `oid`.
    static func moveHead(repo: OpaquePointer, to oid: inout git_oid, logMessage: String) throws {
        var head: OpaquePointer?
        try lg2Check(git_reference_lookup(&head, repo, "HEAD"), "failed to read HEAD")
        defer { git_reference_free(head) }
        var updated: OpaquePointer?
        defer { git_reference_free(updated) }
        if let target = git_reference_symbolic_target(head) {
            try lg2Check(git_reference_create(&updated, repo, target, &oid, 1, logMessage), "failed to update branch")
        } else {
            try lg2Check(git_reference_create(&updated, repo, "HEAD", &oid, 1, logMessage), "failed to update HEAD")
        }
    }

    private static func writeStat(repo: OpaquePointer, from: OpaquePointer, to: OpaquePointer, cols: UInt16,
                                  out: inout GitOutput) throws {
        var oldTree: OpaquePointer?
        var newTree: OpaquePointer?
        try lg2Check(git_commit_tree(&oldTree, from), "failed to read commit")
        try lg2Check(git_commit_tree(&newTree, to), "failed to read commit")
        defer {
            git_tree_free(oldTree)
            git_tree_free(newTree)
        }
        let format = GitDiffOptions()
        var diff: OpaquePointer?
        defer { git_diff_free(diff) }
        try format.withOptions { options in
            try lg2Check(git_diff_tree_to_tree(&diff, repo, oldTree, newTree, options), "failed to diff")
        }
        guard let diff else { return }
        try format.findSimilar(diff)
        format.write(diff: diff, defaults: [.stat, .summary], cols: cols, to: &out)
    }

    /// Undoes an unfinished merge, leaving changes in files the merge did
    /// not touch alone.
    private static func abort(repo: OpaquePointer) throws {
        guard let head = GitRevisions.headCommit(repo: repo) else { return }
        defer { git_commit_free(head) }
        var tree: OpaquePointer?
        try lg2Check(git_commit_tree(&tree, head), "failed to read HEAD")
        defer { git_tree_free(tree) }

        // Everything the merge staged or left conflicted differs from HEAD in the index.
        var diff: OpaquePointer?
        try lg2Check(git_diff_tree_to_index(&diff, repo, tree, nil, nil), "failed to read index")
        defer { git_diff_free(diff) }
        var paths: Set<String> = []
        for index in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { continue }
            if let path = delta.old_file.path { paths.insert(String(cString: path)) }
            if let path = delta.new_file.path { paths.insert(String(cString: path)) }
        }
        for conflict in GitMergeSupport.conflictedPaths(repo: repo) { paths.insert(conflict.path) }

        if !paths.isEmpty {
            var checkout = git_checkout_options()
            git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            checkout.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
            try GitPathspec.withStrArray(paths.sorted()) { array in
                checkout.paths = array.pointee
                try lg2Check(git_checkout_tree(repo, tree, &checkout), "failed to restore working tree")
            }
        }
        git_repository_state_cleanup(repo)
    }
}

#endif
