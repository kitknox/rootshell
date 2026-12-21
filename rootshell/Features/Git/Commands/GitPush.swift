#if !targetEnvironment(macCatalyst)

import Foundation

/// `git push`: update remote refs along with associated objects.
enum GitPush: GitProgressSubcommand {
    /// What --force-with-lease expects the remote ref to hold.
    private enum Lease {
        /// The value recorded by the last fetch.
        case tracking
        /// A given value; all zeros when the ref must not exist.
        case value(git_oid)
    }

    static var helpText: String {
        """
        usage: git push [<options>] [<repository> [<refspec>...]]\r
        \r
            Update remote refs along with associated objects\r
        \r
        Options:\r
            -u, --set-upstream   Set upstream for the pushed branch\r
            -f, --force          Allow non-fast-forward updates\r
            --force-with-lease[=<ref>[:<expect>]]\r
                                 Force only if the remote is where we last saw it\r
            --force-if-includes  With a lease, also require the remote tip locally\r
            -d, --delete         Delete the named refs on the remote\r
            --tags               Push all tags\r
            --all                Push all branches\r
            -n, --dry-run        Show what would be pushed\r
            -q, --quiet          Suppress status and progress output\r
            --progress           Force progress output\r
            --no-progress        Suppress progress output\r

        """
    }

    private static let options = GitOptions([
        "u|set-upstream", "f|force", "force-with-lease=?", "no-force-with-lease", "force-if-includes",
        "no-force-if-includes", "d|delete", "tags", "branches|all", "n|dry-run", "q|quiet", "v|verbose", "progress", "no-progress",
        "follow-tags", "no-follow-tags", "atomic", "no-atomic", "no-verify", "verify", "thin", "no-thin",
        "porcelain", "o|push-option=", "recurse-submodules=?", "no-recurse-submodules", "signed=?",
        "no-signed", "4|ipv4", "6|ipv6", "prune", "mirror",
    ])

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
        // --atomic needs the remote to take all refs or none, which this transport cannot ask for.
        for unsupported in ["mirror", "prune", "atomic"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git push --\(unsupported) is not supported in this build")
        }
        var progress = GitProgressControl()
        for option in parsed.options where ["quiet", "progress", "no-progress"].contains(option.name) {
            _ = progress.consume("--" + option.name)
        }
        let quiet = progress.quiet
        let force = parsed.has("force")
        let names = parsed.positional + parsed.paths
        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)

        let fallback = GitRemoteSupport.defaultRemote(repo: repo)
        guard let remoteName = names.first ?? fallback else {
            throw GitError.invalidArguments(
                "No configured push destination.\n"
                + "Either specify the URL from the command-line or configure a remote repository using\n\n"
                + "    git remote add <name> <url>\n\nand then push using the remote name\n\n    git push <name>\n")
        }
        let (remote, configured) = try GitRemoteSupport.open(repo: repo, remoteName)
        defer { git_remote_free(remote) }
        let url = (git_remote_pushurl(remote) ?? git_remote_url(remote)).map { String(cString: $0) } ?? remoteName

        // --force-with-lease, for every ref or for the ones it names.
        var leaseAll = false
        var leases: [(ref: String, expected: Lease)] = []
        for option in parsed.options {
            switch option.name {
            case "force-with-lease":
                guard let value = option.value else {
                    leaseAll = true
                    continue
                }
                guard let colon = value.firstIndex(of: ":") else {
                    leases.append((value, .tracking))
                    continue
                }
                // An empty expectation means the ref must not exist yet.
                let expect = String(value[value.index(after: colon)...])
                var oid = git_oid()
                if !expect.isEmpty {
                    guard let resolved = try? GitRevisions.oid(repo: repo, expect) else {
                        throw GitError.status(129, "cannot parse expected object name '\(expect)'")
                    }
                    oid = resolved
                }
                leases.append((String(value[..<colon]), .value(oid)))
            case "no-force-with-lease":
                leaseAll = false
                leases = []
            default: break
            }
        }
        func lease(for destination: String) -> Lease? {
            // The name is matched the way git expands a short ref, never as a suffix.
            if let named = leases.last(where: { lease in
                ["", "refs/", "refs/tags/", "refs/heads/", "refs/remotes/"].contains { $0 + lease.ref == destination }
            }) {
                return named.expected
            }
            return leaseAll ? .tracking : nil
        }
        let ifIncludes = parsed.toggle(
            "force-if-includes", off: "no-force-if-includes",
            default: GitRemoteSupport.configString(repo: repo, "push.useforceifincludes") == "true")

        // Work out what to push. A lease that holds allows a forced update.
        var specs: [GitRemoteSupport.PushSpec] = []
        var forcedOutright: Set<String> = []
        func add(_ spec: GitRemoteSupport.PushSpec) {
            var spec = spec
            if spec.force { forcedOutright.insert(spec.destination) }
            if lease(for: spec.destination) != nil { spec.force = true }
            specs.append(spec)
        }
        for text in names.dropFirst() {
            do {
                add(try GitRemoteSupport.pushSpec(repo: repo, text, force: force, delete: parsed.has("delete")))
            } catch GitError.failed(let message) {
                throw GitError.failed(message + "\nerror: failed to push some refs to '\(url)'")
            }
        }
        if parsed.has("all") {
            for ref in GitRefs.list(repo: repo, prefixes: ["refs/heads/"]) {
                add(.init(source: ref.name, destination: ref.name, force: force))
            }
        }
        if parsed.has("tags") {
            for ref in GitRefs.list(repo: repo, prefixes: ["refs/tags/"]) {
                add(.init(source: ref.name, destination: ref.name, force: force))
            }
        }
        if specs.isEmpty, parsed.has("all") || parsed.has("tags") {
            // Nothing of the kind asked for: never fall back to the current branch.
            if !quiet { statusOutput("Everything up-to-date\r\n") }
            return 0
        }
        if specs.isEmpty {
            if parsed.has("delete") { throw GitError.invalidArguments("--delete doesn't make sense without any refs") }
            // The default: the current branch, to the branch it tracks.
            guard let name = branch.name else {
                throw GitError.invalidArguments(
                    "You are not currently on a branch.\nTo push the history leading to the current (detached HEAD)\n"
                    + "state now, use\n\n    git push \(remoteName) HEAD:<name-of-remote-branch>\n")
            }
            var destination = "refs/heads/\(name)"
            if remoteName == fallback {
                let tracked = GitRemoteSupport.configString(repo: repo, "branch.\(name).merge")
                let trackedRemote = GitRemoteSupport.configString(repo: repo, "branch.\(name).remote")
                guard let tracked, trackedRemote == remoteName else {
                    throw GitError.invalidArguments(
                        "The current branch \(name) has no upstream branch.\n"
                        + "To push the current branch and set the remote as upstream, use\n\n"
                        + "    git push --set-upstream \(remoteName) \(name)\n\n"
                        + "To have this happen automatically for branches without a tracking\n"
                        + "upstream, see 'push.autoSetupRemote' in 'git help config'.\n")
                }
                guard tracked == destination || parsed.has("set-upstream") else {
                    let short = GitWorktreeStatus.shortRefName(tracked)
                    throw GitError.invalidArguments(
                        "The upstream branch of your current branch does not match\nthe name of your current branch.  "
                        + "To push to the upstream branch\non the remote, use\n\n    git push \(remoteName) HEAD:\(short)\n\n"
                        + "To push to the branch of the same name on the remote, use\n\n    git push \(remoteName) HEAD\n")
                }
                destination = tracked
            }
            add(.init(source: "refs/heads/\(name)", destination: destination, force: force))
        }

        var pushOptions = git_push_options()
        git_push_options_init(&pushOptions, UInt32(GIT_PUSH_OPTIONS_VERSION))
        let reporter = GitProgressReporter(enabled: progress.isEnabled(default: progressDefault), cols: cols,
                                           output: statusOutput)
        let session = GitRemoteSession(reporter: reporter, quiet: progress.quiet, status: statusOutput)
        session.install(into: &pushOptions.callbacks)
        // The callback captures the session it is stored on.
        defer { session.shouldPush = nil }

        // First look: learn the remote's current values and decide per ref.
        struct Outcome {
            var spec: GitRemoteSupport.PushSpec
            var flag = " "
            var summary = ""
            var note = ""
            var send = false
            var rejected = false
        }
        var outcomes: [Outcome] = []
        var analysed = false

        /// The value the last fetch from this remote recorded for a remote ref.
        func trackingOid(_ destination: String) -> git_oid? {
            guard configured else { return nil }
            for position in 0..<git_remote_refspec_count(remote) {
                guard let refspec = git_remote_get_refspec(remote, position),
                      git_refspec_direction(refspec) == GIT_DIRECTION_FETCH,
                      git_refspec_src_matches(refspec, destination) != 0 else { continue }
                var name = git_buf()
                defer { git_buf_dispose(&name) }
                var oid = git_oid()
                if git_refspec_transform(&name, refspec, destination) == 0, let pointer = name.ptr,
                   git_reference_name_to_id(&oid, repo, pointer) == 0 {
                    return oid
                }
            }
            return nil
        }
        /// --force-if-includes: the remote tip was part of the local branch at some point.
        func reflogIncludes(_ tip: git_oid, source: String) -> Bool {
            var tip = tip
            var reflog: OpaquePointer?
            guard git_reflog_read(&reflog, repo, source) == 0 else { return false }
            defer { git_reflog_free(reflog) }
            for position in 0..<git_reflog_entrycount(reflog) {
                guard let entry = git_reflog_entry_byindex(reflog, position) else { continue }
                var seen = git_reflog_entry_id_new(entry).pointee
                if git_oid_equal(&seen, &tip) != 0 || git_graph_descendant_of(repo, &seen, &tip) == 1 { return true }
            }
            return false
        }

        func analyse(_ list: [GitRemoteSupport.PushSpec]) -> [Outcome] {
            list.map { spec in
                var outcome = Outcome(spec: spec)
                guard let found = session.negotiated.first(where: { $0.destination == spec.destination }) else {
                    return outcome
                }
                var old = found.old
                var new = found.new
                let exists = git_oid_is_zero(&old) == 0
                if !spec.source.isEmpty, git_oid_equal(&old, &new) != 0 {
                    outcome.flag = "="
                    outcome.summary = "[up to date]"
                    return outcome
                }
                // --force-with-lease: the remote must hold what we expect,
                // which for a ref never fetched means not existing at all.
                if !forcedOutright.contains(spec.destination), let expectation = lease(for: spec.destination) {
                    var expected = git_oid()
                    var tracked = false
                    switch expectation {
                    case .tracking:
                        tracked = true
                        if let seen = trackingOid(spec.destination) { expected = seen }
                    case .value(let oid):
                        expected = oid
                    }
                    // An all-zero expectation carries no hash type, so it is not compared as an id.
                    let holds = git_oid_is_zero(&expected) != 0 ? !exists : git_oid_equal(&expected, &old) != 0
                    var stale = holds ? nil : " (stale info)"
                    if stale == nil, tracked, ifIncludes, exists, spec.source.hasPrefix("refs/"),
                       !reflogIncludes(old, source: spec.source) {
                        stale = " (remote ref updated since checkout)"
                    }
                    if let stale {
                        outcome.flag = "!"
                        outcome.summary = "[rejected]"
                        outcome.note = stale
                        outcome.rejected = true
                        return outcome
                    }
                }
                if spec.source.isEmpty {
                    if exists {
                        outcome.flag = "-"
                        outcome.summary = "[deleted]"
                        outcome.send = true
                    } else {
                        outcome.flag = "!"
                        outcome.summary = "[rejected]"
                        outcome.note = " (remote ref does not exist)"
                        outcome.rejected = true
                    }
                    return outcome
                }
                if !exists {
                    outcome.flag = "*"
                    outcome.summary = spec.destination.hasPrefix("refs/tags/") ? "[new tag]"
                        : (spec.destination.hasPrefix("refs/heads/") ? "[new branch]" : "[new reference]")
                    outcome.send = true
                    return outcome
                }
                var known: OpaquePointer?
                let haveOld = git_object_lookup(&known, repo, &old, GIT_OBJECT_ANY) == 0
                git_object_free(known)
                let fastForward = haveOld && git_graph_descendant_of(repo, &new, &old) == 1
                if fastForward {
                    outcome.summary = "\(oidShortString(&old))..\(oidShortString(&new))"
                    outcome.send = true
                } else if spec.force {
                    outcome.flag = "+"
                    outcome.summary = "\(oidShortString(&old))...\(oidShortString(&new))"
                    outcome.note = " (forced update)"
                    outcome.send = true
                } else if spec.destination.hasPrefix("refs/tags/") {
                    outcome.flag = "!"
                    outcome.summary = "[rejected]"
                    outcome.note = " (already exists)"
                    outcome.rejected = true
                } else {
                    outcome.flag = "!"
                    outcome.summary = "[rejected]"
                    outcome.note = haveOld ? " (non-fast-forward)" : " (fetch first)"
                    outcome.rejected = true
                }
                return outcome
            }
        }
        session.shouldPush = {
            analysed = true
            outcomes = analyse(specs)
            // Only carry on when every ref is to be sent as asked.
            return !parsed.has("dry-run") && outcomes.allSatisfy(\.send)
        }

        func push(_ list: [GitRemoteSupport.PushSpec]) -> Int32 {
            withGitStrarray(list.map(\.refspec)) { array in git_remote_push(remote, array, &pushOptions) }
        }
        var result = push(specs)
        if result == GIT_EUSER.rawValue, analysed {
            result = 0
            // A mixed outcome: send the refs that can go, in a second pass.
            let sendable = outcomes.filter(\.send).map(\.spec)
            if !parsed.has("dry-run"), !sendable.isEmpty {
                // The remote is read afresh, so every check is made again.
                var changed = false
                session.shouldPush = {
                    let again = analyse(sendable)
                    changed = again.contains(where: \.rejected)
                    for var outcome in again {
                        guard let index = outcomes.firstIndex(where: { $0.spec.destination == outcome.spec.destination }) else { continue }
                        if changed, !outcome.rejected {
                            outcome.flag = "!"
                            outcome.summary = "[rejected]"
                            outcome.note = " (remote changed during push)"
                            outcome.send = false
                            outcome.rejected = true
                        }
                        outcomes[index] = outcome
                    }
                    return !changed
                }
                session.resetNegotiation()
                result = push(sendable)
                if changed { result = 0 }
            }
        }
        reporter.finish()
        guard result == 0 else {
            if !analysed { throw GitRemoteSupport.transportFailure(url) }
            let detail = git_error_last()?.pointee.message.map { String(cString: $0) } ?? "unknown error"
            throw GitError.invalidArguments("\(detail)\nerror: failed to push some refs to '\(url)'")
        }

        // The remote can still refuse a ref it was sent.
        for refusal in session.rejected {
            guard let index = outcomes.firstIndex(where: { $0.spec.destination == refusal.name }) else { continue }
            outcomes[index].flag = "!"
            outcomes[index].summary = "[remote rejected]"
            outcomes[index].note = " (\(refusal.reason))"
            outcomes[index].rejected = true
            outcomes[index].send = false
        }

        let changed = outcomes.filter { $0.send || $0.rejected }
        if changed.isEmpty {
            if !quiet { statusOutput("Everything up-to-date\r\n") }
        } else if !quiet {
            statusOutput("To \(url)\r\n")
            for outcome in outcomes where outcome.send || outcome.rejected || parsed.has("verbose") {
                let summary = outcome.summary.padding(toLength: max(17, outcome.summary.count), withPad: " ", startingAt: 0)
                let from = outcome.spec.source.isEmpty ? (outcome.rejected ? "(delete)" : "") : outcome.spec.shortSource
                let names = (from.isEmpty ? "" : "\(from) -> ") + outcome.spec.shortDestination
                statusOutput(" \(outcome.flag) \(summary) \(names)\(outcome.note)\r\n")
            }
        }

        // -u: the pushed branch now tracks what it was pushed to.
        if parsed.has("set-upstream"), configured, !parsed.has("dry-run") {
            for outcome in outcomes where !outcome.rejected && outcome.spec.source.hasPrefix("refs/heads/")
                && outcome.spec.destination.hasPrefix("refs/heads/") {
                var reference: OpaquePointer?
                guard git_reference_lookup(&reference, repo, outcome.spec.source) == 0 else { continue }
                defer { git_reference_free(reference) }
                let local = GitWorktreeStatus.shortRefName(outcome.spec.source)
                let upstream = "\(remoteName)/\(outcome.spec.shortDestination)"
                if git_branch_set_upstream(reference, upstream) != 0 {
                    // The tracking ref may not exist yet; record the config directly.
                    var config: OpaquePointer?
                    if git_repository_config(&config, repo) == 0 {
                        git_config_set_string(config, "branch.\(local).remote", remoteName)
                        git_config_set_string(config, "branch.\(local).merge", outcome.spec.destination)
                        git_config_free(config)
                    }
                }
                if !quiet { output("branch '\(local)' set up to track '\(upstream)'.\r\n") }
            }
        }

        guard !outcomes.contains(where: \.rejected) else {
            var text = GitStyle.fg(GitStyle.errorColor, "error: ") + "failed to push some refs to '\(url)'\r\n"
            let current = branch.name.map { "refs/heads/\($0)" }
            if outcomes.contains(where: { $0.note.contains("updated since checkout") }) {
                text += "hint: Updates were rejected because the tip of the remote-tracking branch has\r\n"
                    + "hint: been updated since the last checkout. If you want to integrate the\r\n"
                    + "hint: remote changes, use 'git pull' before pushing again.\r\n"
                    + "hint: See the 'Note about fast-forwards' in 'git push --help' for details.\r\n"
            } else if outcomes.contains(where: { $0.note.contains("fetch first") || $0.note.contains("non-fast-forward") }) {
                text += outcomes.contains(where: { $0.note.contains("fetch first") })
                    ? "hint: Updates were rejected because the remote contains work that you do not\r\n"
                        + "hint: have locally. This is usually caused by another repository pushing to\r\n"
                        + "hint: the same ref. If you want to integrate the remote changes, use\r\n"
                        + "hint: 'git pull' before pushing again.\r\n"
                    : (outcomes.contains(where: { $0.note.contains("non-fast-forward") && $0.spec.source != current })
                        ? "hint: Updates were rejected because a pushed branch tip is behind its remote\r\n"
                            + "hint: counterpart. If you want to integrate the remote changes, use 'git pull'\r\n"
                            + "hint: before pushing again.\r\n"
                        : "hint: Updates were rejected because the tip of your current branch is behind\r\n"
                            + "hint: its remote counterpart. If you want to integrate the remote changes,\r\n"
                            + "hint: use 'git pull' before pushing again.\r\n")
                text += "hint: See the 'Note about fast-forwards' in 'git push --help' for details.\r\n"
            }
            statusOutput(text)
            return 1
        }
        return 0
    }
}

#endif
