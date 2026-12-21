#if !targetEnvironment(macCatalyst)

import Foundation

/// `git restore`: restore working tree files or unstage changes.
enum GitRestore: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git restore [<options>] [--source=<tree>] [--staged] [--worktree] [--] <pathspec>...\r
        \r
            Restore working tree files\r
        \r
        Options:\r
            -s, --source <tree-ish>  Restore from this tree (default: index, or HEAD with --staged)\r
            -S, --staged             Restore the index\r
            -W, --worktree           Restore the working tree (default)\r
            --ours, --theirs         Take one side of an unmerged path\r
            -q, --quiet              Suppress progress reporting\r

        """
    }

    private static let options = GitOptions([
        "s|source=", "S|staged", "W|worktree", "ours", "theirs", "q|quiet", "progress", "no-progress",
        "overlay", "no-overlay", "ignore-unmerged", "m|merge", "conflict=", "p|patch", "ignore-skip-worktree-bits",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["patch", "merge", "conflict"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git restore --\(unsupported) is not supported in this build")
        }
        let operands = parsed.positional + parsed.paths
        guard !operands.isEmpty else {
            throw GitError.invalidArguments("you must specify path(s) to restore")
        }
        let staged = parsed.has("staged")
        let worktree = parsed.has("worktree") || !staged
        let source = parsed.value("source")
        let side: GitCheckout.ConflictSide? = parsed.has("ours") ? .ours : (parsed.has("theirs") ? .theirs : nil)

        if side != nil {
            guard !staged, source == nil else {
                throw GitError.invalidArguments("--ours and --theirs only apply to the working tree copy of an unmerged path")
            }
            return try GitCheckout.checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: nil,
                                                 paths: operands, conflictSide: side, quiet: true, output: output)
        }
        // The common case: discard working tree changes using the index.
        if worktree && !staged && source == nil {
            return try GitCheckout.checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: nil,
                                                 paths: operands, conflictSide: nil, quiet: true, output: output)
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }

        // --staged reads HEAD unless told otherwise; an unborn HEAD empties the index.
        var commit: OpaquePointer?
        var tree: OpaquePointer?
        defer {
            git_commit_free(commit)
            git_tree_free(tree)
        }
        if let source {
            guard GitRevisions.isRevision(repo: repo, source) else {
                throw GitError.invalidArguments("could not resolve \(source)")
            }
            tree = try GitRevisions.tree(repo: repo, source)
            commit = try? GitRevisions.commit(repo: repo, source)
        } else {
            commit = GitRevisions.headCommit(repo: repo)
            if let commit { try lg2Check(git_commit_tree(&tree, commit), "failed to read HEAD") }
        }

        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                            paths: operands, index: index, tree: nil)
        try GitPathspec.withStrArray(specs) { array in
            // A path must exist in the source or the index to be restorable.
            var spec: OpaquePointer?
            try lg2Check(git_pathspec_new(&spec, array), "invalid pathspec")
            defer { git_pathspec_free(spec) }
            for (position, pattern) in specs.enumerated() {
                try GitPathspec.withStrArray([pattern]) { single in
                    var one: OpaquePointer?
                    try lg2Check(git_pathspec_new(&one, single), "invalid pathspec")
                    defer { git_pathspec_free(one) }
                    var inIndex: OpaquePointer?
                    var inTree: OpaquePointer?
                    defer {
                        git_pathspec_match_list_free(inIndex)
                        git_pathspec_match_list_free(inTree)
                    }
                    git_pathspec_match_index(&inIndex, index, 0, one)
                    if let tree { git_pathspec_match_tree(&inTree, tree, 0, one) }
                    let count = (inIndex.map { git_pathspec_match_list_entrycount($0) } ?? 0)
                        + (inTree.map { git_pathspec_match_list_entrycount($0) } ?? 0)
                    if count == 0 {
                        throw GitError.failed("pathspec '\(operands[position])' did not match any file(s) known to git")
                    }
                }
            }

            if staged && !worktree {
                guard source == nil || commit != nil else {
                    throw GitError.invalidArguments("--staged needs a commit as its source in this build")
                }
                try lg2Check(git_reset_default(repo, commit, array), "failed to restore the index")
                return
            }

            guard let tree else {
                throw GitError.invalidArguments("could not resolve HEAD")
            }
            var checkout = git_checkout_options()
            git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            checkout.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
            if !staged { checkout.checkout_strategy |= GIT_CHECKOUT_DONT_UPDATE_INDEX.rawValue }
            checkout.paths = array.pointee
            try lg2Check(git_checkout_tree(repo, tree, &checkout), "failed to restore paths")
        }
        return 0
    }
}

#endif
