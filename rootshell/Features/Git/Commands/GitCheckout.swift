#if !targetEnvironment(macCatalyst)

import Foundation

/// `git checkout` — switch branches or restore files.
enum GitCheckout: GitWorkingDirectorySubcommand {
    private enum ConflictSide { case ours, theirs }

    static var helpText: String {
        "usage: git checkout [<options>] <branch>\r\n       git checkout -b|-B <new-branch>\r\n       git checkout [--] <pathspec>...\r\n\r\n    Switch branches or restore working tree files\r\n\r\nOptions:\r\n    -b <branch>          Create and checkout a new branch\r\n    -B <branch>          Create or reset and checkout a branch\r\n    -f, --force          Force checkout (discard local changes)\r\n    --track              Set up tracking for new branch\r\n    --ours               Resolve conflicts using our version\r\n    --theirs             Resolve conflicts using their version\r\n    --                   Separate paths from branch names\r\n"
    }

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }

        var force = false
        var createBranch = false
        var createOrReset = false
        var track = false
        var conflictSide: ConflictSide?
        var positional: [String] = []
        var paths: [String] = []
        var afterDashDash = false

        var i = 0
        while i < args.count {
            if afterDashDash {
                paths.append(args[i])
            } else {
                switch args[i] {
                case "--": afterDashDash = true
                case "-f", "--force": force = true
                case "-b": createBranch = true
                case "-B": createOrReset = true
                case "--track": track = true
                case "--ours": conflictSide = .ours
                case "--theirs": conflictSide = .theirs
                default:
                    if !args[i].hasPrefix("-") {
                        positional.append(args[i])
                    }
                }
            }
            i += 1
        }

        func restore(_ paths: [String], treeish: String? = nil) throws -> Int32 {
            try checkoutPaths(repo: repo, workingDirectory: workingDirectory, treeish: treeish,
                              paths: paths, conflictSide: conflictSide, output: output)
        }

        // Conflict resolution checkout
        if conflictSide != nil {
            let conflictPaths = !paths.isEmpty ? paths : positional
            if !conflictPaths.isEmpty {
                return try restore(conflictPaths)
            }
        }

        if !paths.isEmpty || afterDashDash {
            let treeish = positional.first
            return try restore(paths, treeish: treeish)
        }

        guard let target = positional.first else {
            output("error: you must specify a branch or commit\r\n")
            return 1
        }

        // Create and checkout new branch (or reset)
        if createBranch || createOrReset {
            let startPoint = positional.count > 1 ? positional[1] : nil
            return try createAndCheckout(repo: repo, branchName: target, startPoint: startPoint,
                                          force: force, resetIfExists: createOrReset, track: track, output: output)
        }

        // Try to checkout as branch first
        var ref: OpaquePointer?
        let branchRef = "refs/heads/\(target)"

        if git_reference_lookup(&ref, repo, branchRef) == 0, let ref {
            defer { git_reference_free(ref) }
            return try checkoutBranch(repo: repo, ref: ref, name: target, force: force, output: output)
        }

        // Try as a commit/tag
        var obj: OpaquePointer?
        if git_revparse_single(&obj, repo, target) == 0, let obj {
            defer { git_object_free(obj) }
            return try checkoutDetached(repo: repo, object: obj, target: target, force: force, output: output)
        }

        // Fall back to path checkout (e.g. `git checkout foo.txt`)
        return try restore(positional)
    }

    // MARK: - Branch checkout

    private static func checkoutBranch(repo: OpaquePointer, ref: OpaquePointer, name: String, force: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        // Peel to commit/tree
        var treeObj: OpaquePointer?
        try lg2Check(git_reference_peel(&treeObj, ref, GIT_OBJECT_TREE), "failed to peel reference")
        guard let treeObj else { return 1 }
        defer { git_object_free(treeObj) }

        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = force
            ? GIT_CHECKOUT_FORCE.rawValue
            : GIT_CHECKOUT_SAFE.rawValue

        try lg2Check(git_checkout_tree(repo, treeObj, &opts), "failed to checkout")

        // Update HEAD
        let refName = "refs/heads/\(name)"
        try lg2Check(git_repository_set_head(repo, refName), "failed to set HEAD")

        output("Switched to branch '\(GitStyle.fg(GitStyle.branch, name))'\r\n")
        return 0
    }

    // MARK: - Detached checkout

    private static func checkoutDetached(repo: OpaquePointer, object: OpaquePointer, target: String, force: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        // Peel to commit
        var commit: OpaquePointer?
        try lg2Check(git_object_peel(&commit, object, GIT_OBJECT_COMMIT), "failed to peel to commit")
        guard let commit else { return 1 }
        defer { git_object_free(commit) }

        // Get tree
        var treeObj: OpaquePointer?
        try lg2Check(git_object_peel(&treeObj, commit, GIT_OBJECT_TREE), "failed to get tree")
        guard let treeObj else { return 1 }
        defer { git_object_free(treeObj) }

        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = force
            ? GIT_CHECKOUT_FORCE.rawValue
            : GIT_CHECKOUT_SAFE.rawValue

        try lg2Check(git_checkout_tree(repo, treeObj, &opts), "failed to checkout")

        let oid = git_object_id(commit)!
        try lg2Check(git_repository_set_head_detached(repo, oid), "failed to detach HEAD")

        let shortHash = oidShortString(oid)
        output("HEAD is now at \(GitStyle.fg(GitStyle.hash, shortHash))\r\n")
        return 0
    }

    // MARK: - Create branch and checkout

    private static func createAndCheckout(
        repo: OpaquePointer,
        branchName: String,
        startPoint: String?,
        force: Bool,
        resetIfExists: Bool,
        track: Bool,
        output: @escaping @Sendable (String) -> Void
    ) throws -> Int32 {
        var targetObj: OpaquePointer?
        let revision = startPoint ?? "HEAD"
        let parseResult = git_revparse_single(&targetObj, repo, revision)
        if parseResult != 0 {
            output(GitStyle.fg(GitStyle.errorColor, "fatal: not a valid object name: '\(revision)'\r\n"))
            return 128
        }
        guard let targetObj else { return 1 }
        defer { git_object_free(targetObj) }

        var commit: OpaquePointer?
        try lg2Check(git_object_peel(&commit, targetObj, GIT_OBJECT_COMMIT), "failed to peel '\(revision)' to a commit")
        guard let commit else { return 1 }
        defer { git_object_free(commit) }

        // Validate branch creation will succeed before modifying the worktree
        if !resetIfExists {
            var existingRef: OpaquePointer?
            if git_branch_lookup(&existingRef, repo, branchName, GIT_BRANCH_LOCAL) == 0 {
                git_reference_free(existingRef)
                output(GitStyle.fg(GitStyle.errorColor, "fatal: a branch named '\(branchName)' already exists\r\n"))
                return 128
            }
        }

        // Checkout tree — the risky operation that can fail on conflicts
        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = force ? GIT_CHECKOUT_FORCE.rawValue : GIT_CHECKOUT_SAFE.rawValue
        try lg2Check(git_checkout_tree(repo, targetObj, &opts), "failed to checkout '\(revision)'")

        // Create/reset branch only after checkout succeeds
        var newRef: OpaquePointer?
        let forceCreate: Int32 = resetIfExists ? 1 : 0
        let createResult = git_branch_create(&newRef, repo, branchName, commit, forceCreate)
        if createResult != 0 {
            // Capture error before rollback overwrites libgit2 error state
            let errMsg = git_error_last()?.pointee.message.map { String(cString: $0) }
                ?? "failed to create branch '\(branchName)'"

            // Restore worktree safely — GIT_CHECKOUT_SAFE won't discard local modifications
            var restoreOpts = git_checkout_options()
            git_checkout_options_init(&restoreOpts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            restoreOpts.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
            let rollbackResult = git_checkout_head(repo, &restoreOpts)

            output(GitStyle.fg(GitStyle.errorColor, "fatal: \(errMsg)\r\n"))
            if rollbackResult != 0 {
                output(GitStyle.fg(GitStyle.warning, "warning: failed to restore working tree to HEAD\r\n"))
            }
            return 128
        }
        if let newRef { git_reference_free(newRef) }

        let refName = "refs/heads/\(branchName)"
        try lg2Check(git_repository_set_head(repo, refName), "failed to set HEAD")

        // Set up tracking if requested and start point looks like a remote branch
        if track, let startPoint {
            var branchRef: OpaquePointer?
            if git_branch_lookup(&branchRef, repo, branchName, GIT_BRANCH_LOCAL) == 0, let branchRef {
                defer { git_reference_free(branchRef) }
                let upstreamResult = git_branch_set_upstream(branchRef, startPoint)
                if upstreamResult != 0 {
                    output(GitStyle.fg(GitStyle.warning, "warning: failed to set upstream to '\(startPoint)'\r\n"))
                }
            }
        }

        output("Switched to a new branch '\(GitStyle.fg(GitStyle.branch, branchName))'\r\n")
        return 0
    }

    // MARK: - Conflict resolution checkout

    private static func checkoutConflict(repo: OpaquePointer, paths: [String], useOurs: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))

        if useOurs {
            opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_USE_OURS.rawValue
        } else {
            opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_USE_THEIRS.rawValue
        }

        // Set pathspec
        let cStrings = paths.map { strdup($0)! }
        defer { cStrings.forEach { free($0) } }

        let ptrs = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: paths.count)
        defer { ptrs.deallocate() }
        for (idx, cs) in cStrings.enumerated() {
            ptrs[idx] = cs
        }
        opts.paths.strings = ptrs
        opts.paths.count = paths.count

        try lg2Check(git_checkout_head(repo, &opts), "failed to checkout conflict resolution")

        let side = useOurs ? "ours" : "theirs"
        for path in paths {
            output("Resolved '\(path)' using \(side)\r\n")
        }
        return 0
    }

    // MARK: - Path checkout (restore files)

    // Resolve only the directory. A tracked file may be missing or a symlink.
    private static func pathspecs(repo: OpaquePointer, workingDirectory: String?, paths: [String],
                                  index: OpaquePointer?, tree: OpaquePointer?) throws -> [String] {
        guard !paths.isEmpty, !paths.contains("") else {
            throw GitError.invalidArguments("a path is required for checkout")
        }
        guard let workdir = git_repository_workdir(repo) else {
            throw GitError.invalidArguments("checkout requires a working tree")
        }
        let root = URL(fileURLWithPath: String(cString: workdir), isDirectory: true).resolvingSymlinksInPath()
        let cwd = workingDirectory.map {
            URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath()
        } ?? root
        let base = root.pathComponents
        guard cwd.pathComponents.starts(with: base) else {
            throw GitError.invalidArguments("working directory is outside the working tree")
        }

        func pathspec(directory: String, glob: String) throws -> String {
            let raw = directory.isEmpty ? glob : directory + "/" + glob
            // libgit2 ends or discards patterns at these control characters.
            guard !raw.utf8.contains(where: { (0x0A...0x0D).contains($0) }) else {
                throw GitError.invalidArguments("cannot match a path containing a line break")
            }
            // Escape only the shell directory and a leading comment/negation
            // marker. Keep wildcards in the user's pattern active.
            var escaped = ""
            for scalar in directory.unicodeScalars {
                if #"\*?[!#"#.unicodeScalars.contains(scalar) { escaped.append("\\") }
                escaped.unicodeScalars.append(scalar)
            }
            if !directory.isEmpty { escaped.append("/") }
            if directory.isEmpty, let first = glob.unicodeScalars.first, first == "#" || first == "!" {
                escaped.append("\\")
            }
            // libgit2 trims unescaped trailing whitespace and drops empty
            // patterns. Protect the last space or tab, including in " ".
            if let last = glob.last, last == " " || last == "\t" {
                escaped += glob.dropLast() + "\\" + String(last)
            } else {
                escaped += glob
            }
            guard escaped != raw else { return raw }

            // libgit2 compares directory prefixes without unescaping them.
            // Match descendants explicitly, even for a deleted directory.
            if let tree {
                var subtree: OpaquePointer?
                if git_object_lookup_bypath(&subtree, tree, raw, GIT_OBJECT_TREE) == 0 {
                    git_object_free(subtree)
                    return escaped + "/*"
                }
            } else if git_index_find_prefix(nil, index, raw + "/") == 0 {
                return escaped + "/*"
            }
            return escaped
        }

        return try paths.map { path in
            // Keep the literal directory separate from user-supplied glob patterns,
            // including when ".." removes part of the directory prefix.
            var prefix = Array(cwd.pathComponents.dropFirst(base.count))
            var pattern: [String] = []
            if path.hasPrefix("/") {
                let absolute = URL(fileURLWithPath: path, isDirectory: false).standardized.pathComponents
                guard absolute.starts(with: base) else {
                    throw GitError.invalidArguments("'\(path)' is outside the working tree")
                }
                let relative = absolute.dropFirst(base.count)
                return try pathspec(directory: "", glob: relative.isEmpty ? "*" : relative.joined(separator: "/"))
            }
            for part in path.split(separator: "/") {
                switch part {
                case ".": continue
                case "..":
                    guard pattern.popLast() != nil || prefix.popLast() != nil else {
                        throw GitError.invalidArguments("'\(path)' is outside the working tree")
                    }
                default: pattern.append(String(part))
                }
            }
            let glob = pattern.isEmpty ? "*" : pattern.joined(separator: "/")
            return try pathspec(directory: prefix.joined(separator: "/"), glob: glob)
        }
    }

    private static func checkoutPaths(repo: OpaquePointer, workingDirectory: String?, treeish: String?,
                                      paths: [String], conflictSide: ConflictSide?,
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

        let specs = try pathspecs(repo: repo, workingDirectory: workingDirectory, paths: paths,
                                  index: index, tree: tree)
        if let conflictSide {
            return try checkoutConflict(repo: repo, paths: specs, useOurs: conflictSide == .ours, output: output)
        }

        var opts = git_checkout_options()
        git_checkout_options_init(&opts, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
        opts.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue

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
                output("error: path '\(String(cString: path))' is unmerged\r\n")
                return 1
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
            output("error: pathspec '\(operand)' did not match any file(s) known to git\r\n")
            return 1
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
            return 0
        }

        // A HEAD baseline would remove files retained by git rm --cached.
        opts.baseline_index = index
        try lg2Check(git_checkout_index(repo, index, &opts), "failed to checkout paths")
        return 0
    }
}

#endif
