#if !targetEnvironment(macCatalyst)

import Foundation

/// Moving HEAD to a branch or commit, shared by `checkout` and `switch`.
enum GitHeadSwitch {
    struct Request {
        /// Branch, commit, or `-` for the previous branch.
        var target: String?
        /// Branch to create at `target` (or HEAD).
        var create: String?
        /// Reset `create` if it exists (`-B`, `-C`).
        var forceCreate = false
        var orphan: String?
        var detach = false
        /// Throw away local changes.
        var force = false
        var track: Bool?
        var guess = true
        var quiet = false
        /// `checkout` detaches at a commit; `switch` wants `--detach`.
        var detachesImplicitly = false
        /// `switch --orphan` starts from an empty tree; `checkout --orphan` keeps the index.
        var orphanStartsEmpty = false
    }

    enum Outcome {
        case done(Int32)
        /// The argument names neither a branch nor a commit.
        case notARevision
    }

    static func run(repo: OpaquePointer, request: Request,
                    output: @escaping @Sendable (String) -> Void) throws -> Outcome {
        func note(_ text: String) {
            if !request.quiet { GitDiagnostics.write(text + "\r\n", fallback: output) }
        }
        let before = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)

        if let orphan = request.orphan {
            guard git_branch_name_is_valid_compat(orphan) else {
                throw GitError.invalidArguments("'\(orphan)' is not a valid branch name")
            }
            var existing: OpaquePointer?
            if git_branch_lookup(&existing, repo, orphan, GIT_BRANCH_LOCAL) == 0 {
                git_reference_free(existing)
                throw GitError.invalidArguments("a branch named '\(orphan)' already exists")
            }
            try lg2Check(git_repository_set_head(repo, "refs/heads/\(orphan)"), "failed to set HEAD")
            if request.orphanStartsEmpty { try removeTrackedFiles(repo: repo) }
            note("Switched to a new branch '\(orphan)'")
            return .done(0)
        }

        var target = request.target
        if target == "-" {
            guard let previous = previousCheckout(repo: repo) else {
                throw GitError.invalidArguments("invalid reference: @{-1}")
            }
            target = previous
        }

        // Create (or reset) a branch and switch to it.
        if let name = request.create {
            guard git_branch_name_is_valid_compat(name) else {
                throw GitError.invalidArguments("'\(name)' is not a valid branch name")
            }
            var existing: OpaquePointer?
            let exists = git_branch_lookup(&existing, repo, name, GIT_BRANCH_LOCAL) == 0
            git_reference_free(existing)
            if exists && !request.forceCreate {
                throw GitError.invalidArguments("a branch named '\(name)' already exists")
            }
            let start = target ?? "HEAD"
            // On an unborn branch there is nothing to start from yet.
            if before.unborn && target == nil {
                try lg2Check(git_repository_set_head(repo, "refs/heads/\(name)"), "failed to set HEAD")
                note("Switched to a new branch '\(name)'")
                return .done(0)
            }
            var object: OpaquePointer?
            guard git_revparse_single(&object, repo, start) == 0, let object else {
                throw GitError.invalidArguments("invalid reference: \(start)")
            }
            defer { git_object_free(object) }
            var commit: OpaquePointer?
            guard git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit else {
                throw GitError.invalidArguments("Cannot switch branch to a non-commit '\(start)'")
            }
            defer { git_object_free(commit) }

            if let code = try checkout(repo: repo, commit: commit, force: request.force, output: output) {
                return .done(code)
            }
            var created: OpaquePointer?
            try lg2Check(git_branch_create(&created, repo, name, commit, request.forceCreate ? 1 : 0),
                         "failed to create branch '\(name)'")
            defer { git_reference_free(created) }
            try lg2Check(git_repository_set_head(repo, "refs/heads/\(name)"), "failed to set HEAD")

            var tracked: String?
            if let target, request.track != false {
                var remote: OpaquePointer?
                let isRemote = git_branch_lookup(&remote, repo, target, GIT_BRANCH_REMOTE) == 0
                git_reference_free(remote)
                if isRemote || request.track == true, git_branch_set_upstream(created, target) == 0 { tracked = target }
            }
            note(exists ? "Switched to and reset branch '\(name)'" : "Switched to a new branch '\(name)'")
            if let tracked, !request.quiet { output("branch '\(name)' set up to track '\(tracked)'.\r\n") }
            try report(repo: repo, quiet: request.quiet, tracking: false, output: output)
            return .done(0)
        }

        guard let target else {
            // No argument: just report where we are.
            try report(repo: repo, quiet: request.quiet, output: output)
            return .done(0)
        }

        // An existing local branch.
        var branch: OpaquePointer?
        if !request.detach, git_branch_lookup(&branch, repo, target, GIT_BRANCH_LOCAL) == 0, let branch {
            defer { git_reference_free(branch) }
            var commit: OpaquePointer?
            try lg2Check(git_reference_peel(&commit, branch, GIT_OBJECT_COMMIT), "failed to read branch")
            defer { git_object_free(commit) }
            if let code = try checkout(repo: repo, commit: commit!, force: request.force, output: output) {
                return .done(code)
            }
            try lg2Check(git_repository_set_head(repo, git_reference_name(branch)), "failed to set HEAD")
            if before.name == nil, !before.unborn, let hex = before.headOid {
                var previous = git_oid()
                if git_oid_fromstr(&previous, hex) == 0 {
                    note("Previous HEAD position was \(describe(repo: repo, &previous))")
                }
            }
            note(before.name == target ? "Already on '\(target)'" : "Switched to branch '\(target)'")
            try report(repo: repo, quiet: request.quiet, output: output)
            return .done(0)
        }

        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, target) == 0, let object else {
            // `git switch topic` creates topic from the one remote that has it.
            if request.guess, !request.detach, let remote = uniqueRemoteBranch(repo: repo, name: target) {
                var guessed = request
                guessed.create = target
                guessed.target = remote
                guessed.track = true
                return try run(repo: repo, request: guessed, output: output)
            }
            return .notARevision
        }
        defer { git_object_free(object) }

        // `--track origin/topic` names the local branch after the remote one.
        if request.track == true, !request.detach {
            var remote: OpaquePointer?
            if git_branch_lookup(&remote, repo, target, GIT_BRANCH_REMOTE) == 0 {
                git_reference_free(remote)
                var derived = request
                derived.create = target.split(separator: "/").dropFirst().joined(separator: "/")
                return try run(repo: repo, request: derived, output: output)
            }
        }

        guard request.detach || request.detachesImplicitly else {
            var kind = "commit"
            var reference: OpaquePointer?
            if git_reference_dwim(&reference, repo, target) == 0, let reference {
                let name = String(cString: git_reference_name(reference))
                if name.hasPrefix("refs/remotes/") { kind = "remote branch" }
                if name.hasPrefix("refs/tags/") { kind = "tag" }
                git_reference_free(reference)
            }
            throw GitError.invalidArguments(
                "a branch is expected, got \(kind) '\(target)'\n"
                + "hint: If you want to detach HEAD at the commit, try again with the --detach option.")
        }

        var commit: OpaquePointer?
        guard git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit else {
            throw GitError.invalidArguments("reference is not a tree: \(target)")
        }
        defer { git_object_free(commit) }
        if let code = try checkout(repo: repo, commit: commit, force: request.force, output: output) {
            return .done(code)
        }
        // Record the name as typed so status can say "HEAD detached at v1.0".
        var annotated: OpaquePointer?
        if git_annotated_commit_from_revspec(&annotated, repo, target) == 0, let annotated {
            defer { git_annotated_commit_free(annotated) }
            try lg2Check(git_repository_set_head_detached_from_annotated(repo, annotated), "failed to detach HEAD")
        } else {
            try lg2Check(git_repository_set_head_detached(repo, git_object_id(commit)), "failed to detach HEAD")
        }

        if before.name != nil || before.unborn {
            if !request.detach, adviceEnabled(repo: repo, "advice.detachedHead") {
                note("""
                Note: switching to '\(target)'.\r
                \r
                You are in 'detached HEAD' state. You can look around, make experimental\r
                changes and commit them, and you can discard any commits you make in this\r
                state without impacting any branches by switching back to a branch.\r
                \r
                If you want to create a new branch to retain commits you create, you may\r
                do so (now or later) by using -c with the switch command. Example:\r
                \r
                  git switch -c <new-branch-name>\r
                \r
                Or undo this operation with:\r
                \r
                  git switch -\r
                \r
                Turn off this advice by setting config variable advice.detachedHead to false\r

                """)
            }
        } else if let hex = before.headOid, hex != oidFullString(git_object_id(commit)) {
            var previous = git_oid()
            if git_oid_fromstr(&previous, hex) == 0 { note("Previous HEAD position was \(describe(repo: repo, &previous))") }
        }
        note("HEAD is now at \(describe(repo: repo, git_object_id(commit)))")
        return .done(0)
    }

    // MARK: - Pieces

    /// `1a2b3c4 Subject line`
    private static func describe(repo: OpaquePointer, _ oid: UnsafePointer<git_oid>) -> String {
        var found: OpaquePointer?
        guard git_commit_lookup(&found, repo, oid) == 0, let found else { return oidShortString(oid) }
        defer { git_commit_free(found) }
        let subject = GitCommitFormatter.split(message: git_commit_message(found).map { String(cString: $0) } ?? "").subject
        return "\(oidShortString(oid)) \(subject)"
    }

    private static func removeTrackedFiles(repo: OpaquePointer) throws {
        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }
        let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
        let manager = FileManager.default
        for position in 0..<git_index_entrycount(index) {
            guard !workdir.isEmpty, let raw = git_index_get_byindex(index, position)?.pointee.path else { continue }
            let path = String(cString: raw)
            try? manager.removeItem(atPath: workdir + path)
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, (try? manager.contentsOfDirectory(atPath: workdir + parent))?.isEmpty == true {
                try? manager.removeItem(atPath: workdir + parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        try lg2Check(git_index_clear(index), "failed to clear index")
        try lg2Check(git_index_write(index), "failed to write index")
    }

    private static func adviceEnabled(repo: OpaquePointer, _ key: String) -> Bool {
        var config: OpaquePointer?
        guard git_repository_config(&config, repo) == 0 else { return true }
        defer { git_config_free(config) }
        var value: Int32 = 1
        return git_config_get_bool(&value, config, key) != 0 || value != 0
    }

    /// The branch or commit HEAD was on before the last checkout.
    private static func previousCheckout(repo: OpaquePointer) -> String? {
        var reflog: OpaquePointer?
        guard git_reflog_read(&reflog, repo, "HEAD") == 0 else { return nil }
        defer { git_reflog_free(reflog) }
        for index in 0..<git_reflog_entrycount(reflog) {
            guard let entry = git_reflog_entry_byindex(reflog, index),
                  let raw = git_reflog_entry_message(entry) else { continue }
            let message = String(cString: raw)
            guard message.hasPrefix("checkout: moving from "),
                  let range = message.range(of: " to ", options: .backwards) else { continue }
            return String(message[message.index(message.startIndex, offsetBy: "checkout: moving from ".count)..<range.lowerBound])
        }
        return nil
    }

    /// `origin/name` when exactly one remote has a branch called `name`.
    private static func uniqueRemoteBranch(repo: OpaquePointer, name: String) -> String? {
        let matches = GitRefs.list(repo: repo, prefixes: ["refs/remotes/"]).filter { ref in
            ref.symbolicTarget == nil && ref.short.split(separator: "/").dropFirst().joined(separator: "/") == name
        }
        return matches.count == 1 ? matches[0].short : nil
    }

    /// Updates the index and working tree to `commit`. Returns an exit code
    /// when local changes stand in the way, nil on success.
    private static func checkout(repo: OpaquePointer, commit: OpaquePointer, force: Bool,
                                 output: @escaping @Sendable (String) -> Void) throws -> Int32? {
        let blockers = GitCheckoutBlockers()
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = force ? GIT_CHECKOUT_FORCE.rawValue : GIT_CHECKOUT_SAFE.rawValue
        blockers.attach(to: &options)
        var tree: OpaquePointer?
        try lg2Check(git_object_peel(&tree, commit, GIT_OBJECT_TREE), "failed to read commit")
        defer { git_object_free(tree) }

        let result = git_checkout_tree(repo, tree, &options)
        if result != 0, !blockers.isEmpty {
            blockers.report(action: "checkout", before: "switch branches", output: output)
            return 1
        }
        try lg2Check(result, "failed to checkout")
        return nil
    }

    /// Local changes carried across the switch, then the upstream summary.
    private static func report(repo: OpaquePointer, quiet: Bool, tracking: Bool = true,
                               output: @escaping @Sendable (String) -> Void) throws {
        guard !quiet else { return }
        var out = GitOutput(write: output)
        if let tree = try GitRevisions.headTree(repo: repo) {
            defer { git_tree_free(tree) }
            var diff: OpaquePointer?
            try lg2Check(git_diff_tree_to_workdir_with_index(&diff, repo, tree, nil), "failed to read working tree")
            defer { git_diff_free(diff) }
            for index in 0..<git_diff_num_deltas(diff) {
                guard let delta = git_diff_get_delta(diff, index)?.pointee,
                      let path = delta.new_file.path ?? delta.old_file.path else { continue }
                out.line("\(GitDiffOptions.statusLetter(delta.status))\t\(String(cString: path))")
            }
        }
        if tracking {
            for line in GitWorktreeStatus.trackingLines(GitWorktreeStatus.branchInfo(repo: repo)) { out.line(line) }
        }
        out.flush()
    }
}

#endif
