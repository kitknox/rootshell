#if !targetEnvironment(macCatalyst)

import Foundation

/// `git checkout`: switch branches or restore working tree files.
enum GitCheckout: GitWorkingDirectorySubcommand {
    enum ConflictSide { case ours, theirs }

    static var helpText: String {
        """
        usage: git checkout [<options>] <branch>\r
               git checkout [<options>] --detach [<commit>]\r
               git checkout [<options>] (-b | -B) <new-branch> [<start-point>]\r
               git checkout [<options>] [<tree-ish>] [--] <pathspec>...\r
        \r
            Switch branches or restore working tree files\r
        \r
        Options:\r
            -b <branch>          Create and checkout a new branch\r
            -B <branch>          Create or reset and checkout a branch\r
            --orphan <branch>    Start a new branch with no history\r
            -d, --detach         Detach HEAD at the named commit\r
            -t, --track          Set up tracking for the new branch\r
            --no-guess           Do not create a branch from a remote of the same name\r
            -f, --force          Force checkout (discard local changes)\r
            --ours, --theirs     Check out one side of an unmerged path\r
            -q, --quiet          Suppress progress reporting\r
            -                    The branch checked out before this one\r

        """
    }

    private static let options = GitOptions([
        "b=", "B=", "orphan=", "d|detach", "f|force", "t|track=?", "no-track", "guess", "no-guess",
        "ours", "theirs", "q|quiet", "m|merge", "l", "progress", "no-progress", "p|patch", "conflict=",
        "overlay", "no-overlay", "recurse-submodules=?", "no-recurse-submodules", "ignore-other-worktrees",
        "ignore-skip-worktree-bits",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["patch", "merge", "conflict"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git checkout --\(unsupported) is not supported in this build")
        }
        let side: ConflictSide? = parsed.has("ours") ? .ours : (parsed.has("theirs") ? .theirs : nil)
        let quiet = parsed.has("quiet")
        let creating = parsed.has("b") || parsed.has("B") || parsed.has("orphan")
        var positional = parsed.positional

        // Paths after `--`, or a side of a conflict, mean file checkout.
        if parsed.hasSeparator || side != nil {
            let paths = parsed.paths.isEmpty && side != nil ? positional : parsed.paths
            let treeish = parsed.paths.isEmpty && side != nil ? nil : positional.first
            if side != nil, treeish != nil {
                throw GitError.invalidArguments("--ours and --theirs cannot be combined with a tree-ish")
            }
            guard !paths.isEmpty else {
                if parsed.hasSeparator, let branch = positional.first, positional.count == 1 {
                    return try switchHead(repo: repo, parsed: parsed, target: branch, output: output)
                }
                throw GitError.invalidArguments("you must specify path(s) to restore")
            }
            // git stays silent about path counts when `--` spelled out the intent.
            return try checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: treeish,
                                     paths: paths, conflictSide: side, quiet: quiet || parsed.hasSeparator,
                                     output: output)
        }

        // `checkout <tree-ish> <path>...`: more than one word, the first a revision.
        if !creating, !parsed.has("detach"), positional.count > 1 {
            let treeish = GitRevisions.isRevision(repo: repo, positional[0]) ? positional.removeFirst() : nil
            return try checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: treeish,
                                     paths: positional, conflictSide: nil, quiet: quiet, output: output)
        }
        guard positional.count <= 1 else { throw GitError.usage("") }

        switch try switchRequest(repo: repo, parsed: parsed, target: positional.first, output: output) {
        case .done(let code):
            return code
        case .notARevision:
            // A lone word that is no branch or commit is a path.
            return try checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: nil,
                                     paths: positional, conflictSide: nil, quiet: quiet, output: output)
        }
    }

    private static func switchRequest(repo: OpaquePointer, parsed: GitParsedArgs, target: String?,
                                      output: @escaping @Sendable (String) -> Void) throws -> GitHeadSwitch.Outcome {
        var request = GitHeadSwitch.Request()
        request.target = target
        request.create = parsed.value("B") ?? parsed.value("b")
        request.forceCreate = parsed.has("B")
        request.orphan = parsed.value("orphan")
        request.detach = parsed.has("detach")
        request.force = parsed.has("force")
        request.track = parsed.has("track") ? true : (parsed.has("no-track") ? false : nil)
        request.guess = parsed.toggle("guess", off: "no-guess", default: true)
        request.quiet = parsed.has("quiet")
        request.detachesImplicitly = true
        if request.detach, target == nil { request.target = "HEAD" }
        return try GitHeadSwitch.run(repo: repo, request: request, output: output)
    }

    private static func switchHead(repo: OpaquePointer, parsed: GitParsedArgs, target: String,
                                   output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        switch try switchRequest(repo: repo, parsed: parsed, target: target, output: output) {
        case .done(let code): return code
        case .notARevision: throw GitError.invalidArguments("invalid reference: \(target)")
        }
    }

    // MARK: - Conflict resolution checkout

    /// Writes one side of each unmerged path to the working tree. The index
    /// keeps its conflict entries until the path is added, as in git.
    private static func checkoutConflict(repo: OpaquePointer, index: OpaquePointer?, paths: [String], useOurs: Bool,
                                         quiet: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DONT_UPDATE_INDEX.rawValue
            | (useOurs ? GIT_CHECKOUT_USE_OURS.rawValue : GIT_CHECKOUT_USE_THEIRS.rawValue)
        try GitPathspec.withStrArray(paths) { array in
            opts.paths = array.pointee
            try lg2Check(git_checkout_index(repo, index, &opts), "failed to checkout conflict resolution")
        }
        if !quiet {
            GitDiagnostics.write("Updated \(paths.count) path\(paths.count == 1 ? "" : "s") from the index\r\n", fallback: output)
        }
        return 0
    }

    // MARK: - Path checkout (restore files)

    /// Restores paths from the index, or from `treeish` (which also stages them).
    static func checkoutPaths(repo: OpaquePointer, workingDirectory: String?, treeish: String?,
                              paths: [String], conflictSide: ConflictSide?, quiet: Bool = false,
                              output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        var index: OpaquePointer?
        var tree: OpaquePointer?
        defer {
            git_index_free(index)
            git_tree_free(tree)
        }
        if let treeish {
            var obj: OpaquePointer?
            try lg2Check(git_revparse_single(&obj, repo, treeish), "failed to parse '\(treeish)'")
            defer { git_object_free(obj) }
            try lg2Check(git_object_peel(&tree, obj, GIT_OBJECT_TREE), "failed to get tree")
        } else {
            try lg2Check(git_repository_index(&index, repo), "failed to open index")
        }

        guard !paths.isEmpty else {
            throw GitError.invalidArguments("a path is required for checkout")
        }
        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths,
                                            index: index, tree: tree)
        if let conflictSide {
            return try checkoutConflict(repo: repo, index: index, paths: specs, useOurs: conflictSide == .ours,
                                        quiet: quiet, output: output)
        }

        final class Counter { var updated = 0 }
        let counter = Counter()
        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
        opts.notify_flags = GIT_CHECKOUT_NOTIFY_UPDATED.rawValue
        opts.notify_payload = Unmanaged.passUnretained(counter).toOpaque()
        opts.notify_cb = { _, _, _, _, _, payload in
            if let payload { Unmanaged<Counter>.fromOpaque(payload).takeUnretainedValue().updated += 1 }
            return 0
        }
        func reportUpdated(from source: String) {
            guard !quiet else { return }
            GitDiagnostics.write("Updated \(counter.updated) path\(counter.updated == 1 ? "" : "s") from \(source)\r\n",
                                 fallback: output)
        }

        // Set pathspec
        let cStrings = specs.map { strdup($0)! }
        defer { cStrings.forEach { free($0) } }

        let ptrs = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: paths.count)
        defer { ptrs.deallocate() }
        for (idx, cs) in cStrings.enumerated() {
            ptrs[idx] = cs
        }
        opts.paths.strings = ptrs
        opts.paths.count = paths.count

        // Checkout silently skips unknown paths. Check all of them before overwriting files.
        var spec: OpaquePointer?
        try lg2Check(git_pathspec_new(&spec, &opts.paths), "invalid pathspec")
        defer { git_pathspec_free(spec) }

        // The index matcher skips unmerged stages, but forced checkout would
        // rewrite them. Reject the whole request before touching any files.
        if let index, git_index_has_conflicts(index) != 0 {
            let ignoreCase = git_index_caps(index) & Int32(GIT_INDEX_CAPABILITY_IGNORE_CASE.rawValue) != 0
            let matchFlags = ignoreCase ? GIT_PATHSPEC_IGNORE_CASE.rawValue : 0
            for i in 0..<git_index_entrycount(index) {
                guard let entry = git_index_get_byindex(index, i),
                      git_index_entry_stage(entry) != 0, let path = entry.pointee.path,
                      git_pathspec_matches_path(spec, matchFlags, path) != 0 else { continue }
                throw GitError.failed("path '\(String(cString: path))' is unmerged")
            }
        }

        var matches: OpaquePointer?
        var flags = GIT_PATHSPEC_FIND_FAILURES.rawValue
        if let tree {
            try lg2Check(git_pathspec_match_tree(&matches, tree, flags, spec), "failed to match paths")
        } else {
            flags |= GIT_PATHSPEC_FAILURES_ONLY.rawValue
            try lg2Check(git_pathspec_match_index(&matches, index, flags, spec), "failed to match paths")
        }
        defer { git_pathspec_match_list_free(matches) }
        if git_pathspec_match_list_failed_entrycount(matches) > 0,
           let failed = git_pathspec_match_list_failed_entry(matches, 0) {
            let failedSpec = String(cString: failed)
            let operand = specs.firstIndex(of: failedSpec).map { paths[$0] } ?? failedSpec
            throw GitError.failed("pathspec '\(operand)' did not match any file(s) known to git")
        }

        if let tree {
            // Overlay only files present in the requested revision. Passing the
            // original glob lets forced checkout delete newer files and index entries.
            let count = git_pathspec_match_list_entrycount(matches)
            guard count > 0 else { return 1 }
            var files = (0..<count).map {
                UnsafeMutablePointer(mutating: git_pathspec_match_list_entry(matches, $0))
            }
            opts.checkout_strategy |= GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
            try files.withUnsafeMutableBufferPointer { buffer in
                opts.paths.strings = buffer.baseAddress
                opts.paths.count = buffer.count
                try lg2Check(git_checkout_tree(repo, tree, &opts), "failed to checkout paths")
            }
            reportUpdated(from: oidShortString(git_tree_id(tree)))
            return 0
        }

        // A HEAD baseline would remove files retained by git rm --cached.
        opts.baseline_index = index
        try lg2Check(git_checkout_index(repo, index, &opts), "failed to checkout paths")
        reportUpdated(from: "the index")
        return 0
    }
}

#endif
