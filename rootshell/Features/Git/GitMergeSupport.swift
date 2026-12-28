#if !targetEnvironment(macCatalyst)

import Foundation

/// Files a checkout refuses to overwrite, gathered through libgit2's
/// notification callback so the refusal can name them as git does.
final class GitCheckoutBlockers {
    private(set) var modified: [String] = []
    private(set) var untracked: [String] = []

    init() {}

    /// Local files that stand in the way of the changes between two trees.
    /// libgit2 skips such files instead of refusing, which would drop them
    /// from the result, so callers check before they merge.
    init(repo: OpaquePointer, incomingFrom base: OpaquePointer?, to theirs: OpaquePointer?) throws {
        var diff: OpaquePointer?
        try lg2Check(git_diff_tree_to_tree(&diff, repo, base, theirs, nil), "failed to compare trees")
        defer { git_diff_free(diff) }
        for index in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { continue }
            for raw in [delta.old_file.path, delta.new_file.path] {
                guard let raw else { continue }
                let path = String(cString: raw)
                guard !modified.contains(path), !untracked.contains(path) else { continue }
                var flags: UInt32 = 0
                guard git_status_file(&flags, repo, path) == 0 else { continue }
                if flags & GIT_STATUS_WORKDIR_NEW.rawValue != 0, flags & GIT_STATUS_INDEX_DELETED.rawValue == 0 {
                    untracked.append(path)
                } else if flags & ~(GIT_STATUS_IGNORED.rawValue | GIT_STATUS_WORKDIR_NEW.rawValue) != 0 {
                    modified.append(path)
                }
            }
        }
    }

    var isEmpty: Bool { modified.isEmpty && untracked.isEmpty }

    /// Routes conflict notifications from `options` to this object, which
    /// must outlive the checkout.
    func attach(to options: inout git_checkout_options) {
        options.notify_flags |= GIT_CHECKOUT_NOTIFY_CONFLICT.rawValue
        options.notify_payload = Unmanaged.passUnretained(self).toOpaque()
        options.notify_cb = { _, path, baseline, _, _, payload in
            guard let path, let payload else { return 0 }
            let blockers = Unmanaged<GitCheckoutBlockers>.fromOpaque(payload).takeUnretainedValue()
            // No baseline means the file in the way was never tracked.
            if baseline == nil {
                blockers.untracked.append(String(cString: path))
            } else {
                blockers.modified.append(String(cString: path))
            }
            return 0
        }
    }

    /// git's refusal text. `action` is "checkout" or "merge"; `before` is the
    /// phrase that ends "Please ... before you <before>."
    func report(action: String, before: String, output: (String) -> Void) {
        var text = ""
        if !modified.isEmpty {
            text += GitStyle.fg(GitStyle.errorColor, "error: ")
                + "Your local changes to the following files would be overwritten by \(action):\r\n"
                + modified.map { "\t\($0)\r\n" }.joined()
                + "Please commit your changes or stash them before you \(before).\r\n"
        }
        if !untracked.isEmpty {
            text += GitStyle.fg(GitStyle.errorColor, "error: ")
                + "The following untracked working tree files would be overwritten by \(action):\r\n"
                + untracked.map { "\t\($0)\r\n" }.joined()
                + "Please move or remove them before you \(before).\r\n"
        }
        GitDiagnostics.write(text + "Aborting\r\n", fallback: output)
    }
}

/// Pieces shared by merge, cherry-pick, revert and rebase.
enum GitMergeSupport {
    /// Translates `-X <option>` values.
    static func mergeOptions(strategyOptions: [String]) throws -> git_merge_options {
        var options = git_merge_options()
        git_merge_options_init(&options, UInt32(GIT_MERGE_OPTIONS_VERSION))
        for option in strategyOptions {
            switch option {
            case "ours": options.file_favor = GIT_MERGE_FILE_FAVOR_OURS
            case "theirs": options.file_favor = GIT_MERGE_FILE_FAVOR_THEIRS
            case "union": options.file_favor = GIT_MERGE_FILE_FAVOR_UNION
            case "ignore-space-change": options.file_flags |= GIT_MERGE_FILE_IGNORE_WHITESPACE_CHANGE.rawValue
            case "ignore-all-space": options.file_flags |= GIT_MERGE_FILE_IGNORE_WHITESPACE.rawValue
            case "ignore-space-at-eol", "ignore-cr-at-eol": options.file_flags |= GIT_MERGE_FILE_IGNORE_WHITESPACE_EOL.rawValue
            case "patience", "diff-algorithm=patience", "diff-algorithm=histogram":
                options.file_flags |= GIT_MERGE_FILE_DIFF_PATIENCE.rawValue
            case "diff-algorithm=minimal": options.file_flags |= GIT_MERGE_FILE_DIFF_MINIMAL.rawValue
            case "no-renames": options.flags &= ~GIT_MERGE_FIND_RENAMES.rawValue
            case "find-renames", "renormalize", "no-renormalize": break
            default:
                if option.hasPrefix("find-renames=") || option.hasPrefix("rename-threshold=") { break }
                throw GitError.invalidArguments("unknown strategy option: -X\(option)")
            }
        }
        return options
    }

    /// Runs `body` with checkout options that merge safely, label conflict
    /// markers, and report what blocks them.
    static func withCheckout<T>(ours: String, theirs: String, blockers: GitCheckoutBlockers,
                                _ body: (inout git_checkout_options) throws -> T) rethrows -> T {
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
        blockers.attach(to: &options)
        return try ours.withCString { oursLabel in
            try theirs.withCString { theirsLabel in
                options.our_label = oursLabel
                options.their_label = theirsLabel
                return try body(&options)
            }
        }
    }

    /// Paths both sides changed since `base`, which git announces as "Auto-merging".
    static func autoMergedPaths(repo: OpaquePointer, base: OpaquePointer?, ours: OpaquePointer?,
                                theirs: OpaquePointer?) -> [String] {
        func changed(_ tree: OpaquePointer?) -> Set<String> {
            var diff: OpaquePointer?
            guard git_diff_tree_to_tree(&diff, repo, base, tree, nil) == 0 else { return [] }
            defer { git_diff_free(diff) }
            var paths: Set<String> = []
            for index in 0..<git_diff_num_deltas(diff) {
                guard let delta = git_diff_get_delta(diff, index)?.pointee, delta.status == GIT_DELTA_MODIFIED,
                      let path = delta.new_file.path else { continue }
                paths.insert(String(cString: path))
            }
            return paths
        }
        return changed(ours).intersection(changed(theirs)).sorted()
    }

    /// The tree of the best common ancestor of two commits. The caller frees it.
    static func baseTree(repo: OpaquePointer, _ one: OpaquePointer, _ two: OpaquePointer) -> OpaquePointer? {
        var base = git_oid()
        var first = git_commit_id(one).pointee
        var second = git_commit_id(two).pointee
        guard git_merge_base(&base, repo, &first, &second) == 0 else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo, &base) == 0 else { return nil }
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        git_commit_tree(&tree, commit)
        return tree
    }

    /// Unmerged paths in the index, as `git status` orders them.
    static func conflictedPaths(repo: OpaquePointer) -> [(path: String, ancestor: Bool, ours: Bool, theirs: Bool)] {
        var index: OpaquePointer?
        guard git_repository_index(&index, repo) == 0 else { return [] }
        defer { git_index_free(index) }
        var iterator: OpaquePointer?
        guard git_index_conflict_iterator_new(&iterator, index) == 0 else { return [] }
        defer { git_index_conflict_iterator_free(iterator) }
        var result: [(path: String, ancestor: Bool, ours: Bool, theirs: Bool)] = []
        var ancestor: UnsafePointer<git_index_entry>?
        var ours: UnsafePointer<git_index_entry>?
        var theirs: UnsafePointer<git_index_entry>?
        while git_index_conflict_next(&ancestor, &ours, &theirs, iterator) == 0 {
            guard let path = (ours ?? theirs ?? ancestor)?.pointee.path else { continue }
            result.append((String(cString: path), ancestor != nil, ours != nil, theirs != nil))
        }
        return result
    }

    /// `CONFLICT (content): Merge conflict in a.txt` lines.
    static func conflictLines(repo: OpaquePointer, ours: String, theirs: String) -> [String] {
        conflictedPaths(repo: repo).flatMap { conflict -> [String] in
            switch (conflict.ancestor, conflict.ours, conflict.theirs) {
            case (true, true, true):
                return ["CONFLICT (content): Merge conflict in \(conflict.path)"]
            case (false, true, true):
                return ["CONFLICT (add/add): Merge conflict in \(conflict.path)"]
            case (true, true, false):
                return ["CONFLICT (modify/delete): \(conflict.path) deleted in \(theirs) and modified in \(ours).  "
                    + "Version \(ours) of \(conflict.path) left in tree."]
            case (true, false, true):
                return ["CONFLICT (modify/delete): \(conflict.path) deleted in \(ours) and modified in \(theirs).  "
                    + "Version \(theirs) of \(conflict.path) left in tree."]
            default:
                return ["CONFLICT: Merge conflict in \(conflict.path)"]
            }
        }
    }

    /// `1a2b3c4 Subject line` for messages about a commit.
    static func describe(_ commit: OpaquePointer) -> (short: String, subject: String) {
        let subject = GitCommitFormatter.split(message: git_commit_message(commit).map { String(cString: $0) } ?? "").subject
        return (oidShortString(git_commit_id(commit)), subject)
    }

    /// Whether the index or working tree differs from HEAD, with git's wording
    /// for the operation that needs a clean tree.
    static func requireCleanTree(repo: OpaquePointer, action: String) throws {
        var unstaged: OpaquePointer?
        try lg2Check(git_diff_index_to_workdir(&unstaged, repo, nil, nil), "failed to read working tree")
        defer { git_diff_free(unstaged) }
        if git_diff_num_deltas(unstaged) > 0 {
            throw GitError.failed("cannot \(action): You have unstaged changes.\nerror: Please commit or stash them.")
        }
        let tree = try GitRevisions.headTree(repo: repo)
        defer { git_tree_free(tree) }
        var staged: OpaquePointer?
        try lg2Check(git_diff_tree_to_index(&staged, repo, tree, nil, nil), "failed to read index")
        defer { git_diff_free(staged) }
        if git_diff_num_deltas(staged) > 0 {
            throw GitError.failed("cannot \(action): Your index contains uncommitted changes.\nerror: Please commit or stash them.")
        }
    }

    /// `reset --merge`: back to `commit` (or HEAD), rewriting only the files
    /// the operation changed, so unrelated unstaged edits survive.
    static func resetMerge(repo: OpaquePointer, to commit: OpaquePointer? = nil) throws {
        let head = GitRevisions.headCommit(repo: repo)
        defer { git_commit_free(head) }
        guard let head else { return }
        let target = commit ?? head
        var headTree: OpaquePointer?
        var targetTree: OpaquePointer?
        defer {
            git_tree_free(headTree)
            git_tree_free(targetTree)
        }
        try lg2Check(git_commit_tree(&headTree, head), "failed to read HEAD")
        try lg2Check(git_commit_tree(&targetTree, target), "failed to read commit")

        // Staged or conflicted paths, and what earlier steps committed.
        var touched = Set<String>()
        func collect(_ diff: OpaquePointer?) {
            defer { git_diff_free(diff) }
            for position in 0..<git_diff_num_deltas(diff) {
                guard let delta = git_diff_get_delta(diff, position)?.pointee else { continue }
                for path in [delta.old_file.path, delta.new_file.path] {
                    if let path { touched.insert(String(cString: path)) }
                }
            }
        }
        var staged: OpaquePointer?
        try lg2Check(git_diff_tree_to_index(&staged, repo, headTree, nil, nil), "failed to read index")
        collect(staged)
        var committed: OpaquePointer?
        try lg2Check(git_diff_tree_to_tree(&committed, repo, targetTree, headTree, nil), "failed to compare commits")
        collect(committed)

        if !touched.isEmpty {
            var options = git_checkout_options()
            git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
            try GitPathspec.withStrArray(touched.sorted()) { array in
                options.paths = array.pointee
                try lg2Check(git_checkout_tree(repo, targetTree, &options), "failed to reset")
            }
            // A conflicted path the target lacks is left on disk by checkout.
            if let workdir = git_repository_workdir(repo).map({ String(cString: $0) }) {
                for path in touched {
                    var entry: OpaquePointer?
                    if git_tree_entry_bypath(&entry, targetTree, path) == 0 {
                        git_tree_entry_free(entry)
                    } else {
                        _ = try GitPathspec.removeTrackedFile(path, workdir: workdir)
                    }
                }
            }
        }
        try lg2Check(git_reset(repo, target, GIT_RESET_MIXED, nil), "failed to reset")
    }

    /// Discards index and working tree changes back to `commit` (or HEAD).
    static func hardReset(repo: OpaquePointer, to commit: OpaquePointer? = nil) throws {
        let target = commit ?? GitRevisions.headCommit(repo: repo)
        defer { if commit == nil { git_commit_free(target) } }
        guard let target else { return }
        var options = git_checkout_options()
        git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
        try lg2Check(git_reset(repo, target, GIT_RESET_HARD, &options), "failed to reset")
    }
}

#endif
