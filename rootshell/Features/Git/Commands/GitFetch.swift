#if !targetEnvironment(macCatalyst)

import Foundation

/// `git fetch`: download objects and refs from another repository.
enum GitFetch: GitProgressSubcommand {
    static var helpText: String {
        """
        usage: git fetch [<options>] [<repository> [<refspec>...]]\r
               git fetch [<options>] --all\r
        \r
            Download objects and refs from another repository\r
        \r
        Options:\r
            --all                Fetch from all remotes\r
            -p, --prune          Remove remote-tracking refs that no longer exist on the remote\r
            -t, --tags           Fetch all tags\r
            --no-tags            Do not fetch tags\r
            --depth <n>          Limit history to <n> commits\r
            --unshallow          Convert a shallow repository to a complete one\r
            -f, --force          Allow non-fast-forward updates of local refs\r
            --dry-run            Show what would be done, without making any changes\r
            -q, --quiet          Suppress status and progress output\r
            --progress           Force progress output\r
            --no-progress        Suppress progress output\r

        """
    }

    static let optionSpec = [
        "all", "p|prune", "no-prune", "t|tags", "no-tags", "q|quiet", "v|verbose", "dry-run", "depth=",
        "unshallow", "f|force", "progress", "no-progress", "multiple", "j|jobs=", "recurse-submodules=?",
        "no-recurse-submodules", "u|update-head-ok", "atomic", "k|keep", "prune-tags", "a|append",
        "shallow-since=", "refetch", "auto-gc", "no-auto-gc", "write-fetch-head", "no-write-fetch-head",
        "4|ipv4", "6|ipv6", "set-upstream",
    ]
    private static let options = GitOptions(optionSpec)

    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void,
        statusOutput: @escaping @Sendable (String) -> Void,
        progressDefault: Bool
    ) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let names = parsed.positional + parsed.paths

        var remotes: [String]
        var refspecs: [String] = []
        if parsed.has("all") {
            guard names.isEmpty else {
                throw GitError.invalidArguments("fetch --all does not take a repository argument")
            }
            remotes = GitRemoteSupport.remoteNames(repo: repo)
        } else if let first = names.first {
            remotes = [first]
            refspecs = Array(names.dropFirst())
        } else {
            guard let remote = GitRemoteSupport.defaultRemote(repo: repo) else {
                throw GitError.invalidArguments(
                    "No remote repository specified; please specify either a URL or a\n"
                    + "remote name from which new revisions should be fetched")
            }
            remotes = [remote]
        }

        for remote in remotes {
            if parsed.has("all"), !parsed.has("quiet") { statusOutput("Fetching \(remote)\r\n") }
            _ = try perform(repo: repo, remoteName: remote, refspecs: refspecs, parsed: parsed, cols: cols,
                            statusOutput: statusOutput, progressDefault: progressDefault)
        }
        return 0
    }

    /// Fetches from one remote and prints git's summary of what changed.
    @discardableResult
    static func perform(repo: OpaquePointer, remoteName: String, refspecs: [String], parsed: GitParsedArgs,
                        cols: UInt16, statusOutput: @escaping @Sendable (String) -> Void,
                        progressDefault: Bool) throws -> [GitRemoteSession.RefUpdate] {
        var progress = GitProgressControl()
        for option in parsed.options where ["quiet", "progress", "no-progress"].contains(option.name) {
            _ = progress.consume("--" + option.name)
        }
        let (remote, _) = try GitRemoteSupport.open(repo: repo, remoteName)
        defer { git_remote_free(remote) }
        let url = git_remote_url(remote).map { String(cString: $0) } ?? remoteName

        var fetchOptions = git_fetch_options()
        git_fetch_options_init(&fetchOptions, UInt32(GIT_FETCH_OPTIONS_VERSION))
        if let prune = parsed.options.last(where: { $0.name == "prune" || $0.name == "no-prune" }) {
            fetchOptions.prune = prune.name == "prune" ? GIT_FETCH_PRUNE : GIT_FETCH_NO_PRUNE
        }
        if let tags = parsed.options.last(where: { $0.name == "tags" || $0.name == "no-tags" }) {
            fetchOptions.download_tags = tags.name == "tags" ? GIT_REMOTE_DOWNLOAD_TAGS_ALL : GIT_REMOTE_DOWNLOAD_TAGS_NONE
        }
        if let depth = try parsed.int("depth") {
            guard depth > 0, depth <= Int(Int32.max) else {
                throw GitError.invalidArguments("depth \(depth) is not a positive number")
            }
            fetchOptions.depth = Int32(depth)
        }
        if parsed.has("unshallow") { fetchOptions.depth = Int32(GIT_FETCH_DEPTH_UNSHALLOW.rawValue) }

        let reporter = GitProgressReporter(enabled: progress.isEnabled(default: progressDefault), cols: cols,
                                           output: statusOutput)
        let session = GitRemoteSession(reporter: reporter, quiet: progress.quiet, status: statusOutput)
        session.install(into: &fetchOptions.callbacks)

        if parsed.has("dry-run") {
            let lines = try dryRun(repo: repo, remote: remote, remoteName: remoteName, url: url,
                                   callbacks: fetchOptions.callbacks)
            if !progress.quiet { for line in lines { statusOutput(line + "\r\n") } }
            return []
        }

        // `-f` lets a named ref move backwards, like a leading "+".
        let specs = refspecs.map { parsed.has("force") && !$0.hasPrefix("+") && $0.contains(":") ? "+\($0)" : $0 }
        let result = withGitStrarray(specs) { array in
            git_remote_fetch(remote, array, &fetchOptions, nil)
        }
        reporter.finish()
        guard result == 0 else { throw GitRemoteSupport.transportFailure(url) }

        if !progress.quiet {
            let requested = refspecs.filter { !$0.contains(":") }
            for line in GitRemoteSupport.fetchReport(repo: repo, url: url, updates: session.updates, requested: requested) {
                statusOutput(line + "\r\n")
            }
        }
        return session.updates
    }

    /// Compares the remote's branches with our tracking refs without downloading.
    private static func dryRun(repo: OpaquePointer, remote: OpaquePointer, remoteName: String, url: String,
                               callbacks: git_remote_callbacks) throws -> [String] {
        var connect = git_remote_connect_options()
        git_remote_connect_options_init(&connect, UInt32(GIT_REMOTE_CONNECT_OPTIONS_VERSION))
        connect.callbacks = callbacks
        guard git_remote_connect_ext(remote, GIT_DIRECTION_FETCH, &connect) == 0 else {
            throw GitRemoteSupport.transportFailure(url)
        }
        defer { git_remote_disconnect(remote) }
        var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
        var count = 0
        try lg2Check(git_remote_ls(&heads, &count, remote), "failed to list remote refs")

        var updates: [GitRemoteSession.RefUpdate] = []
        for index in 0..<count {
            guard let head = heads?[index]?.pointee, let raw = head.name else { continue }
            let name = String(cString: raw)
            guard name.hasPrefix("refs/heads/") else { continue }
            let local = "refs/remotes/\(remoteName)/" + name.dropFirst("refs/heads/".count)
            var current = git_oid()
            if git_reference_name_to_id(&current, repo, local) != 0 { current = git_oid() }
            updates.append(.init(name: local, old: current, new: head.oid))
        }
        return GitRemoteSupport.fetchReport(repo: repo, url: url, updates: updates, requested: [])
    }
}

#endif
