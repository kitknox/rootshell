#if !targetEnvironment(macCatalyst)

import Foundation

/// `git branch`: list, create, or delete branches.
enum GitBranch: GitSubcommand {
    static var helpText: String {
        """
        usage: git branch [<options>] [-r | -a] [--merged] [--no-merged]\r
               git branch [<options>] [-f] <branch-name> [<start-point>]\r
               git branch [<options>] [-r] (-d | -D) <branch-name>...\r
               git branch [<options>] (-m | -M) [<old-branch>] <new-branch>\r
               git branch [<options>] (-c | -C) [<old-branch>] <new-branch>\r
        \r
            List, create, or delete branches\r
        \r
        Options:\r
            -a, --all                List local and remote-tracking branches\r
            -r, --remotes            List or delete remote-tracking branches\r
            -v, -vv                  Show hash and subject; twice adds the upstream\r
            -l, --list [<pattern>]   List branches matching a pattern\r
            --show-current           Print the current branch name\r
            --contains <commit>, --no-contains <commit>\r
            --merged [<commit>], --no-merged [<commit>]\r
            --sort=<key>, --format=<format>\r
            -d, --delete; -D         Delete a branch (-D forces)\r
            -m, --move; -M           Rename a branch (-M forces)\r
            -c, --copy; -C           Copy a branch (-C forces)\r
            -f, --force              Reset an existing branch to the start point\r
            -t, --track, --no-track  Set up or skip upstream configuration\r
            -u, --set-upstream-to <upstream>\r
            --unset-upstream\r

        """
    }

    private static let options = GitOptions([
        "d|delete", "D", "m|move", "M", "c|copy", "C", "a|all", "r|remotes", "v|verbose", "l|list",
        "show-current", "u|set-upstream-to=", "unset-upstream", "merged=?", "no-merged=?",
        "contains=?", "no-contains=?", "points-at=", "sort=", "format=", "f|force", "t|track=?",
        "no-track", "q|quiet", "column=?", "no-column", "abbrev=?", "no-abbrev", "i|ignore-case",
        "create-reflog", "color=?", "no-color",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }

        // `--merged main` and friends take the commit as a separate word.
        let normalized = GitOptions.attachingValues(args, to: ["--merged", "--no-merged", "--contains", "--no-contains"])
        let parsed = try options.parse(normalized)
        let names = parsed.positional + parsed.paths
        let quiet = parsed.has("quiet")
        let force = parsed.has("force")

        if parsed.has("show-current") {
            let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
            if let name = branch.name { output("\(name)\r\n") }
            return 0
        }
        if let upstream = parsed.value("set-upstream-to") {
            return try setUpstream(repo: repo, branch: names.first, upstream: upstream, quiet: quiet, output: output)
        }
        if parsed.has("unset-upstream") {
            let reference = try lookup(repo: repo, name: names.first)
            defer { git_reference_free(reference) }
            try lg2Check(git_branch_set_upstream(reference, nil), "failed to unset upstream")
            return 0
        }
        if parsed.has("delete") || parsed.has("D") {
            return try delete(repo: repo, names: names, force: parsed.has("D") || force,
                              remote: parsed.has("remotes"), quiet: quiet, output: output)
        }
        if parsed.has("move") || parsed.has("M") {
            return try rename(repo: repo, names: names, force: parsed.has("M") || force)
        }
        if parsed.has("copy") || parsed.has("C") {
            return try copy(repo: repo, names: names, force: parsed.has("C") || force)
        }

        let listing = parsed.has("list") || parsed.has("all") || parsed.has("remotes") || parsed.has("verbose")
            || ["merged", "no-merged", "contains", "no-contains", "points-at", "sort", "format"].contains(where: parsed.has)
        if !names.isEmpty && !listing {
            guard names.count <= 2 else { throw GitError.usage("") }
            return try create(repo: repo, name: names[0], startPoint: names.count > 1 ? names[1] : nil,
                              force: force, track: parsed.has("track") ? true : (parsed.has("no-track") ? false : nil),
                              quiet: quiet, output: output)
        }
        return try list(repo: repo, parsed: parsed, patterns: names, output: output)
    }

    // MARK: - Lookup

    /// The named local branch, or the current one. The caller frees it.
    private static func lookup(repo: OpaquePointer, name: String?) throws -> OpaquePointer {
        var reference: OpaquePointer?
        if let name {
            guard git_branch_lookup(&reference, repo, name, GIT_BRANCH_LOCAL) == 0, let reference else {
                throw GitError.invalidArguments("branch '\(name)' does not exist")
            }
            return reference
        }
        guard git_repository_head(&reference, repo) == 0, let reference, git_reference_is_branch(reference) != 0 else {
            git_reference_free(reference)
            throw GitError.invalidArguments("could not set upstream of HEAD when it does not point to any branch")
        }
        return reference
    }

    private static func setUpstream(repo: OpaquePointer, branch: String?, upstream: String, quiet: Bool,
                                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let reference = try lookup(repo: repo, name: branch)
        defer { git_reference_free(reference) }
        var target: OpaquePointer?
        defer { git_reference_free(target) }
        guard git_branch_lookup(&target, repo, upstream, GIT_BRANCH_REMOTE) == 0
                || git_branch_lookup(&target, repo, upstream, GIT_BRANCH_LOCAL) == 0 else {
            throw GitError.invalidArguments(
                "the requested upstream branch '\(upstream)' does not exist\n"
                + "hint: If you are planning on basing your work on an upstream\n"
                + "hint: branch that already exists at the remote, you may need to\n"
                + "hint: run \"git fetch\" to retrieve it.")
        }
        try lg2Check(git_branch_set_upstream(reference, upstream), "failed to set upstream to '\(upstream)'")
        if !quiet {
            let name = git_reference_shorthand(reference).map { String(cString: $0) } ?? ""
            output("branch '\(name)' set up to track '\(upstream)'.\r\n")
        }
        return 0
    }

    // MARK: - Create, copy, rename, delete

    private static func create(repo: OpaquePointer, name: String, startPoint: String?, force: Bool, track: Bool?,
                               quiet: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard git_branch_name_is_valid_compat(name) else {
            throw GitError.invalidArguments("'\(name)' is not a valid branch name")
        }
        var existing: OpaquePointer?
        if git_branch_lookup(&existing, repo, name, GIT_BRANCH_LOCAL) == 0 {
            defer { git_reference_free(existing) }
            if !force { throw GitError.invalidArguments("a branch named '\(name)' already exists") }
            if git_branch_is_head(existing) == 1 {
                var workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
                if workdir.hasSuffix("/") { workdir.removeLast() }
                throw GitError.invalidArguments("cannot force update the branch '\(name)' used by worktree at '\(workdir)'")
            }
        }
        let revision = startPoint ?? "HEAD"
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, revision) == 0, let object else {
            throw GitError.invalidArguments("not a valid object name: '\(revision)'")
        }
        defer { git_object_free(object) }
        var commit: OpaquePointer?
        guard git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit else {
            throw GitError.invalidArguments("not a valid branch point: '\(revision)'")
        }
        defer { git_object_free(commit) }

        var created: OpaquePointer?
        try lg2Check(git_branch_create(&created, repo, name, commit, force ? 1 : 0), "failed to create branch '\(name)'")
        defer { git_reference_free(created) }

        // A remote-tracking start point becomes the upstream, as git defaults to.
        if let startPoint, track != false {
            var remote: OpaquePointer?
            let isRemote = git_branch_lookup(&remote, repo, startPoint, GIT_BRANCH_REMOTE) == 0
            git_reference_free(remote)
            if isRemote || track == true, git_branch_set_upstream(created, startPoint) == 0, !quiet {
                output("branch '\(name)' set up to track '\(startPoint)'.\r\n")
            }
        }
        return 0
    }

    private static func copy(repo: OpaquePointer, names: [String], force: Bool) throws -> Int32 {
        guard (1...2).contains(names.count) else { throw GitError.usage("") }
        let source = try lookup(repo: repo, name: names.count == 2 ? names[0] : nil)
        defer { git_reference_free(source) }
        var commit: OpaquePointer?
        try lg2Check(git_reference_peel(&commit, source, GIT_OBJECT_COMMIT), "failed to read branch")
        defer { git_object_free(commit) }
        var created: OpaquePointer?
        guard git_branch_create(&created, repo, names.last!, commit, force ? 1 : 0) == 0 else {
            throw GitError.invalidArguments("a branch named '\(names.last!)' already exists")
        }
        git_reference_free(created)
        return 0
    }

    private static func rename(repo: OpaquePointer, names: [String], force: Bool) throws -> Int32 {
        guard (1...2).contains(names.count) else { throw GitError.usage("") }
        var source: OpaquePointer?
        if names.count == 2 {
            guard git_branch_lookup(&source, repo, names[0], GIT_BRANCH_LOCAL) == 0 else {
                throw GitError.invalidArguments("no branch named '\(names[0])'")
            }
        } else {
            source = try lookup(repo: repo, name: nil)
        }
        defer { git_reference_free(source) }
        var moved: OpaquePointer?
        defer { git_reference_free(moved) }
        let result = git_branch_move(&moved, source, names.last!, force ? 1 : 0)
        if result == GIT_EEXISTS.rawValue {
            throw GitError.invalidArguments("a branch named '\(names.last!)' already exists")
        }
        try lg2Check(result, "failed to rename branch")
        return 0
    }

    private static func delete(repo: OpaquePointer, names: [String], force: Bool, remote: Bool, quiet: Bool,
                               output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard !names.isEmpty else { throw GitError.invalidArguments("branch name required") }
        var status: Int32 = 0
        for name in names {
            var reference: OpaquePointer?
            guard git_branch_lookup(&reference, repo, name, remote ? GIT_BRANCH_REMOTE : GIT_BRANCH_LOCAL) == 0,
                  let reference else {
                GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ")
                    + "\(remote ? "remote-tracking " : "")branch '\(name)' not found\r\n", fallback: output)
                status = 1
                continue
            }
            defer { git_reference_free(reference) }
            if git_branch_is_head(reference) == 1 || git_branch_is_checked_out(reference) == 1 {
                let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
                GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ")
                    + "cannot delete branch '\(name)' used by worktree at '\(workdir.hasSuffix("/") ? String(workdir.dropLast()) : workdir)'\r\n",
                    fallback: output)
                status = 1
                continue
            }
            var tip = git_oid()
            try lg2Check(git_reference_name_to_id(&tip, repo, git_reference_name(reference)), "failed to read branch")

            // Without -D the branch must be merged into its upstream, or HEAD.
            if !force && !remote {
                var base = git_oid()
                var upstream: OpaquePointer?
                var hasBase = false
                if git_branch_upstream(&upstream, reference) == 0, let upstream {
                    hasBase = git_reference_name_to_id(&base, repo, git_reference_name(upstream)) == 0
                    git_reference_free(upstream)
                }
                if !hasBase { hasBase = git_reference_name_to_id(&base, repo, "HEAD") == 0 }
                if hasBase, !GitRefs.isAncestor(repo: repo, tip, of: base) {
                    GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ")
                        + "the branch '\(name)' is not fully merged\r\n"
                        + "hint: If you are sure you want to delete it, run 'git branch -D \(name)'\r\n", fallback: output)
                    status = 1
                    continue
                }
            }
            try lg2Check(git_branch_delete(reference), "failed to delete branch '\(name)'")
            if !quiet {
                output("Deleted \(remote ? "remote-tracking " : "")branch \(name) (was \(oidShortString(&tip))).\r\n")
            }
        }
        return status
    }

    // MARK: - List

    private static func list(repo: OpaquePointer, parsed: GitParsedArgs, patterns: [String],
                             output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let all = parsed.has("all")
        let remotes = parsed.has("remotes")
        var prefixes: [String] = []
        if all || !remotes { prefixes.append("refs/heads/") }
        if all || remotes { prefixes.append("refs/remotes/") }
        var refs = GitRefs.list(repo: repo, prefixes: prefixes)

        func displayName(_ ref: GitRefInfo) -> String {
            // With -a, remote branches keep their "remotes/" prefix.
            all && ref.name.hasPrefix("refs/remotes/") ? String(ref.name.dropFirst("refs/".count)) : ref.short
        }
        if !patterns.isEmpty {
            refs = refs.filter { ref in
                patterns.contains { fnmatch($0, ref.short, 0) == 0 || fnmatch($0, displayName(ref), 0) == 0 }
            }
        }

        func commit(_ option: String) throws -> git_oid? {
            guard parsed.has(option) else { return nil }
            return try GitRevisions.oid(repo: repo, parsed.value(option) ?? "HEAD")
        }
        if let base = try commit("merged") {
            refs = refs.filter { $0.commit.map { GitRefs.isAncestor(repo: repo, $0, of: base) } ?? false }
        }
        if let base = try commit("no-merged") {
            refs = refs.filter { $0.commit.map { !GitRefs.isAncestor(repo: repo, $0, of: base) } ?? false }
        }
        if let target = try commit("contains") {
            refs = refs.filter { $0.commit.map { GitRefs.isAncestor(repo: repo, target, of: $0) } ?? false }
        }
        if let target = try commit("no-contains") {
            refs = refs.filter { $0.commit.map { !GitRefs.isAncestor(repo: repo, target, of: $0) } ?? false }
        }
        if let target = try commit("points-at") {
            refs = refs.filter { ref in
                guard var mine = ref.commit else { return false }
                var theirs = target
                return git_oid_equal(&mine, &theirs) != 0
            }
        }
        try GitRefs.sort(&refs, keys: parsed.values("sort"), repo: repo)
        // git lists local branches ahead of remote-tracking ones.
        refs = refs.filter { $0.name.hasPrefix("refs/heads/") } + refs.filter { !$0.name.hasPrefix("refs/heads/") }

        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
        let head = branch.name.map { "refs/heads/\($0)" }
        var out = GitOutput(write: output)

        if let format = parsed.value("format") {
            for ref in refs { out.line(GitRefs.format(format, ref: ref, repo: repo, head: head)) }
            out.flush()
            return 0
        }

        let verbosity = parsed.options.filter { $0.name == "verbose" }.count
        var rows: [(marker: String, name: String, color: GitStyle.Color?, ref: GitRefInfo?)] = []
        if branch.name == nil, !branch.unborn, !remotes, patterns.isEmpty {
            let label = branch.detached.map { "(HEAD detached \($0.at ? "at" : "from") \($0.target))" } ?? "(no branch)"
            var detached = GitRefInfo(name: "HEAD", oid: git_oid(), type: GIT_OBJECT_COMMIT)
            if let hex = branch.headOid, git_oid_fromstr(&detached.oid, hex) == 0 { detached.commit = detached.oid }
            rows.append(("* ", label, GitStyle.branch, detached))
        }
        for ref in refs {
            let current = ref.name == head
            let isRemote = ref.name.hasPrefix("refs/remotes/")
            let name = displayName(ref)
            rows.append((current ? "* " : "  ", name, current ? GitStyle.branch : (isRemote ? GitStyle.remote : nil), ref))
        }

        let width = rows.map { $0.name.count }.max() ?? 0
        for row in rows {
            var line = row.marker + (row.color.map { GitStyle.fg($0, row.name) } ?? row.name)
            if let target = row.ref?.symbolicTarget {
                // A symbolic ref (origin/HEAD) shows where it points instead of a commit.
                if verbosity > 0 { line += String(repeating: " ", count: width - row.name.count) }
                line += " -> \(GitWorktreeStatus.shortRefName(target))"
            } else if verbosity > 0, let ref = row.ref, var oid = ref.commit {
                line += String(repeating: " ", count: width - row.name.count)
                var commit: OpaquePointer?
                var subject = ""
                if git_commit_lookup(&commit, repo, &oid) == 0, let commit {
                    subject = GitCommitFormatter.split(message: git_commit_message(commit).map { String(cString: $0) } ?? "").subject
                    git_commit_free(commit)
                }
                var tracking = ""
                if ref.name.hasPrefix("refs/heads/") {
                    let upstream = GitRefs.format("%(upstream:short)", ref: ref, repo: repo, head: head)
                    let track = GitRefs.format("%(upstream:track)", ref: ref, repo: repo, head: head)
                    let detail = String(track.dropFirst().dropLast())
                    if verbosity > 1, !upstream.isEmpty {
                        tracking = "[" + GitStyle.fg(GitStyle.info, upstream) + (detail.isEmpty ? "" : ": \(detail)") + "] "
                    } else if !track.isEmpty {
                        tracking = track + " "
                    }
                }
                line += " \(oidShortString(&oid)) \(tracking)\(subject)"
            }
            out.line(line)
        }
        out.flush()
        return 0
    }
}

/// libgit2 reports name validity through an out-parameter.
func git_branch_name_is_valid_compat(_ name: String) -> Bool {
    var valid: Int32 = 0
    return git_branch_name_is_valid(&valid, name) == 0 && valid != 0
}

#endif
