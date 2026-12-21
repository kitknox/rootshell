#if !targetEnvironment(macCatalyst)

import Foundation

/// `git reset`: reset current HEAD to the specified state, or unstage paths.
enum GitReset: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git reset [--soft | --mixed | --hard | --keep] [-q] [<commit>]\r
               git reset [-q] [<tree-ish>] [--] <pathspec>...\r
        \r
            Reset current HEAD to the specified state\r
        \r
        Options:\r
            --soft               Move HEAD only\r
            --mixed              Move HEAD and reset the index (default)\r
            --hard               Move HEAD, reset the index and the working tree\r
            --keep               Like --hard, but keep local changes\r
            -q, --quiet          Only report errors\r

        """
    }

    private static let options = GitOptions([
        "soft", "mixed", "hard", "keep", "merge", "q|quiet", "no-quiet", "refresh", "no-refresh",
        "p|patch", "N|intent-to-add", "recurse-submodules=?", "no-recurse-submodules",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        if parsed.has("patch") { throw GitError.invalidArguments("git reset --patch is not supported in this build") }
        if parsed.has("merge") {
            throw GitError.invalidArguments("git reset --merge is not supported in this build; use 'git merge --abort' or 'git reset --keep'")
        }
        let quiet = parsed.toggle("quiet", off: "no-quiet", default: false)
        let mode = parsed.options.last { ["soft", "mixed", "hard", "keep"].contains($0.name) }?.name

        let (revisions, paths) = try GitRevisions.split(repo: repo, workingDirectory: workingDirectory, parsed: parsed)
        guard revisions.count <= 1 else { throw GitError.usage("") }
        let target = revisions.first
        let operands = paths

        var out = GitOutput(write: output)
        if !operands.isEmpty {
            if let mode, mode != "mixed" {
                throw GitError.invalidArguments("Cannot do \(mode) reset with paths.")
            }
            var index: OpaquePointer?
            try lg2Check(git_repository_index(&index, repo), "failed to open index")
            defer { git_index_free(index) }
            // A nil target empties the matching entries, right for an unborn HEAD.
            let commit = try target.map { try GitRevisions.commit(repo: repo, $0) } ?? GitRevisions.headCommit(repo: repo)
            defer { git_commit_free(commit) }
            let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                                paths: operands, index: index)
            try GitPathspec.withStrArray(specs) { array in
                try lg2Check(git_reset_default(repo, commit, array), "failed to reset paths")
            }
            if !quiet { try writeUnstaged(repo: repo, to: &out) }
            out.flush()
            return 0
        }

        guard let commit = try target.map({ try GitRevisions.commit(repo: repo, $0) }) ?? GitRevisions.headCommit(repo: repo) else {
            // Nothing committed yet: a mixed reset just empties the index.
            if mode == nil || mode == "mixed" {
                try GitPathspec.withStrArray(["*"]) { array in
                    try lg2Check(git_reset_default(repo, nil, array), "failed to reset index")
                }
                return 0
            }
            throw GitError.invalidArguments("Failed to resolve 'HEAD' as a valid ref.")
        }
        defer { git_commit_free(commit) }

        var previous = git_oid()
        let hadHead = git_reference_name_to_id(&previous, repo, "HEAD") == 0

        var checkout = git_checkout_options()
        git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        switch mode {
        case "soft":
            try lg2Check(git_reset(repo, commit, GIT_RESET_SOFT, &checkout), "failed to reset")
        case "hard":
            checkout.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
            try lg2Check(git_reset(repo, commit, GIT_RESET_HARD, &checkout), "failed to reset")
            if !quiet {
                let subject = GitCommitFormatter.split(message: git_commit_message(commit).map { String(cString: $0) } ?? "").subject
                out.line("HEAD is now at \(GitStyle.fg(GitStyle.hash, oidShortString(git_commit_id(commit)))) \(subject)")
            }
        case "keep":
            // A safe checkout refuses to touch files with local changes.
            var tree: OpaquePointer?
            try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
            defer { git_tree_free(tree) }
            checkout.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            guard git_checkout_tree(repo, tree, &checkout) == 0 else {
                GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ") + "Entry not uptodate. Cannot merge.\r\n",
                                     fallback: output)
                throw GitError.invalidArguments("Could not reset index file to revision '\(target ?? "HEAD")'.")
            }
            try lg2Check(git_reset(repo, commit, GIT_RESET_MIXED, nil), "failed to reset")
        default:
            try lg2Check(git_reset(repo, commit, GIT_RESET_MIXED, &checkout), "failed to reset")
            if !quiet { try writeUnstaged(repo: repo, to: &out) }
        }
        // Remember where HEAD was, as git does.
        if hadHead {
            var original: OpaquePointer?
            git_reference_create(&original, repo, "ORIG_HEAD", &previous, 1, nil)
            git_reference_free(original)
        }
        out.flush()
        return 0
    }

    /// "Unstaged changes after reset:" and one line per modified tracked file.
    private static func writeUnstaged(repo: OpaquePointer, to out: inout GitOutput) throws {
        var diff: OpaquePointer?
        try lg2Check(git_diff_index_to_workdir(&diff, repo, nil, nil), "failed to read working tree")
        defer { git_diff_free(diff) }
        let count = git_diff_num_deltas(diff)
        guard count > 0 else { return }
        out.line("Unstaged changes after reset:")
        for index in 0..<count {
            guard let delta = git_diff_get_delta(diff, index)?.pointee,
                  let path = delta.old_file.path ?? delta.new_file.path else { continue }
            out.line("\(GitDiffOptions.statusLetter(delta.status))\t\(String(cString: path))")
        }
    }
}

#endif
