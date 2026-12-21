#if !targetEnvironment(macCatalyst)

import Foundation

/// `git remote`: manage the set of tracked repositories.
enum GitRemote: GitSubcommand {
    static var helpText: String {
        """
        usage: git remote [-v | --verbose]\r
               git remote add <name> <url>\r
               git remote rename <old> <new>\r
               git remote remove <name>\r
               git remote get-url [--push] [--all] <name>\r
               git remote set-url [--push] <name> <newurl>\r
               git remote set-head <name> (-a | -d | <branch>)\r
               git remote show <name>\r
               git remote prune [-n | --dry-run] <name>\r
               git remote update\r
        \r
            Manage set of tracked repositories\r

        """
    }

    private static let options = GitOptions([
        "v|verbose", "push", "all", "add", "delete", "f|fetch", "t|track=", "m|master=", "tags", "no-tags",
        "mirror=?", "n|dry-run", "a|auto", "d", "p|prune", "progress", "no-progress",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        var names = parsed.positional + parsed.paths
        let verb = names.isEmpty ? "" : names.removeFirst()
        var out = GitOutput(write: output)
        defer { out.flush() }

        func lookup(_ name: String) throws -> OpaquePointer {
            var remote: OpaquePointer?
            guard git_remote_lookup(&remote, repo, name) == 0, let remote else {
                throw GitError.status(2, "No such remote: '\(name)'")
            }
            return remote
        }
        func url(_ remote: OpaquePointer, push: Bool) -> String {
            let fetch = git_remote_url(remote).map { String(cString: $0) } ?? ""
            return push ? (git_remote_pushurl(remote).map { String(cString: $0) } ?? fetch) : fetch
        }

        switch verb {
        case "":
            for name in GitRemoteSupport.remoteNames(repo: repo) {
                guard parsed.has("verbose") else {
                    out.line(name)
                    continue
                }
                let remote = try lookup(name)
                defer { git_remote_free(remote) }
                out.line("\(name)\t\(url(remote, push: false)) (fetch)")
                out.line("\(name)\t\(url(remote, push: true)) (push)")
            }

        case "add":
            guard names.count == 2 else { throw GitError.usage("") }
            var remote: OpaquePointer?
            let result = git_remote_create(&remote, repo, names[0], names[1])
            git_remote_free(remote)
            if result == GIT_EEXISTS.rawValue { throw GitError.status(3, "remote \(names[0]) already exists.") }
            if result == GIT_EINVALIDSPEC.rawValue {
                throw GitError.invalidArguments("'\(names[0])' is not a valid remote name")
            }
            try lg2Check(result, "failed to add remote '\(names[0])'")
            if parsed.has("fetch") {
                return try GitFetch.run(repo: repo, args: [names[0]], cols: cols, output: output)
            }

        case "remove", "rm":
            guard names.count == 1 else { throw GitError.usage("") }
            git_remote_free(try lookup(names[0]))
            try lg2Check(git_remote_delete(repo, names[0]), "failed to remove remote '\(names[0])'")

        case "rename":
            guard names.count == 2 else { throw GitError.usage("") }
            git_remote_free(try lookup(names[0]))
            var problems = git_strarray()
            defer { git_strarray_dispose(&problems) }
            let result = git_remote_rename(&problems, repo, names[0], names[1])
            if result == GIT_EEXISTS.rawValue { throw GitError.invalidArguments("remote \(names[1]) already exists.") }
            try lg2Check(result, "failed to rename remote")

        case "get-url":
            guard names.count == 1 else { throw GitError.usage("") }
            let remote = try lookup(names[0])
            defer { git_remote_free(remote) }
            out.line(url(remote, push: parsed.has("push")))

        case "set-url":
            guard names.count >= 2 else { throw GitError.usage("") }
            git_remote_free(try lookup(names[0]))
            if parsed.has("push") {
                try lg2Check(git_remote_set_pushurl(repo, names[0], parsed.has("delete") ? nil : names[1]),
                             "failed to set push URL")
            } else {
                try lg2Check(git_remote_set_url(repo, names[0], names[1]), "failed to set URL")
            }

        case "set-head":
            guard let name = names.first else { throw GitError.usage("") }
            git_remote_free(try lookup(name))
            let head = "refs/remotes/\(name)/HEAD"
            if parsed.has("d") || parsed.has("delete") {
                var reference: OpaquePointer?
                if git_reference_lookup(&reference, repo, head) == 0 {
                    git_reference_delete(reference)
                    git_reference_free(reference)
                }
            } else {
                var branch = names.count > 1 ? names[1] : nil
                if parsed.has("auto") { branch = try remoteDefaultBranch(repo: repo, name: name) }
                guard let branch else { throw GitError.usage("") }
                var oid = git_oid()
                guard git_reference_name_to_id(&oid, repo, "refs/remotes/\(name)/\(branch)") == 0 else {
                    throw GitError.failed("Not a valid ref: refs/remotes/\(name)/\(branch)")
                }
                var reference: OpaquePointer?
                try lg2Check(git_reference_symbolic_create(&reference, repo, head, "refs/remotes/\(name)/\(branch)", 1,
                                                           "remote set-head"), "failed to set HEAD")
                git_reference_free(reference)
                if parsed.has("auto") { out.line("\(name)/HEAD set to \(branch)") }
            }

        case "show":
            guard !names.isEmpty else { throw GitError.usage("") }
            for name in names {
                let remote = try lookup(name)
                defer { git_remote_free(remote) }
                show(repo: repo, name: name, fetchURL: url(remote, push: false), pushURL: url(remote, push: true), out: &out)
            }

        case "prune":
            guard !names.isEmpty else { throw GitError.usage("") }
            for name in names {
                let remote = try lookup(name)
                defer { git_remote_free(remote) }
                try prune(repo: repo, remote: remote, name: name, dryRun: parsed.has("dry-run"), out: &out)
            }

        case "update":
            out.flush()
            return try GitFetch.run(repo: repo, args: ["--all"] + (parsed.has("prune") ? ["--prune"] : []),
                                    cols: cols, output: output)

        default:
            throw GitError.usage("unknown subcommand: `\(verb)'")
        }
        return 0
    }

    // MARK: - Pieces

    private static func remoteDefaultBranch(repo: OpaquePointer, name: String) throws -> String {
        var remote: OpaquePointer?
        try lg2Check(git_remote_lookup(&remote, repo, name), "failed to open remote")
        defer { git_remote_free(remote) }
        guard git_remote_connect(remote, GIT_DIRECTION_FETCH, nil, nil, nil) == 0 else {
            throw GitRemoteSupport.transportFailure(name)
        }
        defer { git_remote_disconnect(remote) }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        guard git_remote_default_branch(&buffer, remote) == 0, let pointer = buffer.ptr else {
            throw GitError.failed("Cannot determine remote HEAD")
        }
        return GitWorktreeStatus.shortRefName(String(cString: pointer))
    }

    /// Summarises a remote from what the last fetch recorded locally.
    private static func show(repo: OpaquePointer, name: String, fetchURL: String, pushURL: String, out: inout GitOutput) {
        out.line("* remote \(name)")
        out.line("  Fetch URL: \(fetchURL)")
        out.line("  Push  URL: \(pushURL)")
        let tracking = GitRefs.list(repo: repo, prefixes: ["refs/remotes/\(name)/"])
        let head = tracking.first { $0.name == "refs/remotes/\(name)/HEAD" }?.symbolicTarget
        out.line("  HEAD branch: \(head.map { String($0.dropFirst("refs/remotes/\(name)/".count)) } ?? "(unknown)")")

        let branches = tracking.filter { $0.symbolicTarget == nil }
            .map { String($0.name.dropFirst("refs/remotes/\(name)/".count)) }
        if !branches.isEmpty {
            out.line("  Remote branch\(branches.count == 1 ? "" : "es"):")
            let width = branches.map(\.count).max() ?? 0
            for branch in branches {
                out.line("    \(branch.padding(toLength: width, withPad: " ", startingAt: 0)) tracked")
            }
        }

        let locals = GitRefs.list(repo: repo, prefixes: ["refs/heads/"])
        let pulling = locals.compactMap { local -> (String, String)? in
            guard GitRemoteSupport.configString(repo: repo, "branch.\(local.short).remote") == name,
                  let merge = GitRemoteSupport.configString(repo: repo, "branch.\(local.short).merge") else { return nil }
            return (local.short, GitWorktreeStatus.shortRefName(merge))
        }
        if !pulling.isEmpty {
            out.line("  Local branch\(pulling.count == 1 ? "" : "es") configured for 'git pull':")
            let width = pulling.map(\.0.count).max() ?? 0
            for (local, merge) in pulling {
                out.line("    \(local.padding(toLength: width, withPad: " ", startingAt: 0)) merges with remote \(merge)")
            }
        }

        let pushing = locals.filter { local in branches.contains(local.short) }
        if !pushing.isEmpty {
            out.line("  Local ref\(pushing.count == 1 ? "" : "s") configured for 'git push':")
            let width = pushing.map(\.short.count).max() ?? 0
            for local in pushing {
                var state = "up to date"
                if var mine = local.commit, var theirs = tracking.first(where: { $0.name == "refs/remotes/\(name)/\(local.short)" })?.commit,
                   git_oid_equal(&mine, &theirs) == 0 {
                    state = git_graph_descendant_of(repo, &mine, &theirs) == 1 ? "fast-forwardable" : "local out of date"
                }
                let padded = local.short.padding(toLength: width, withPad: " ", startingAt: 0)
                out.line("    \(padded) pushes to \(padded) (\(state))")
            }
        }
    }

    /// Removes tracking refs for branches that are gone from the remote.
    private static func prune(repo: OpaquePointer, remote: OpaquePointer, name: String, dryRun: Bool,
                              out: inout GitOutput) throws {
        guard git_remote_connect(remote, GIT_DIRECTION_FETCH, nil, nil, nil) == 0 else {
            throw GitRemoteSupport.transportFailure(name)
        }
        defer { git_remote_disconnect(remote) }
        var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
        var count = 0
        try lg2Check(git_remote_ls(&heads, &count, remote), "failed to list remote refs")
        var live: Set<String> = []
        for index in 0..<count {
            guard let raw = heads?[index]?.pointee.name else { continue }
            let full = String(cString: raw)
            if full.hasPrefix("refs/heads/") { live.insert(String(full.dropFirst("refs/heads/".count))) }
        }
        let stale = GitRefs.list(repo: repo, prefixes: ["refs/remotes/\(name)/"]).filter { ref in
            ref.symbolicTarget == nil && !live.contains(String(ref.name.dropFirst("refs/remotes/\(name)/".count)))
        }
        guard !stale.isEmpty else { return }
        out.line("Pruning \(name)")
        out.line("URL: \(git_remote_url(remote).map { String(cString: $0) } ?? "")")
        for ref in stale {
            out.line(" * [\(dryRun ? "would prune" : "pruned")] \(ref.short)")
            guard !dryRun else { continue }
            var reference: OpaquePointer?
            if git_reference_lookup(&reference, repo, ref.name) == 0 {
                git_reference_delete(reference)
                git_reference_free(reference)
            }
        }
    }
}

#endif
