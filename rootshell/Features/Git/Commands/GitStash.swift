#if !targetEnvironment(macCatalyst)

import Foundation

/// `git stash`: stash the changes in a dirty working directory away.
enum GitStash: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git stash list\r
               git stash show [-p | --stat] [<stash>]\r
               git stash drop [-q] [<stash>]\r
               git stash pop [--index] [-q] [<stash>]\r
               git stash apply [--index] [-q] [<stash>]\r
               git stash branch <branchname> [<stash>]\r
               git stash [push] [-k | --keep-index] [-u | --include-untracked] [-a | --all]\r
                         [-q] [-m <message>] [--] [<pathspec>...]\r
               git stash save [<message>]\r
               git stash clear\r
        \r
            Stash the changes in a dirty working directory away\r

        """
    }

    private static let pushOptions = GitOptions([
        "k|keep-index", "no-keep-index", "u|include-untracked", "no-include-untracked", "a|all",
        "q|quiet", "m|message=", "S|staged", "p|patch",
    ])
    private static let applyOptions = GitOptions(["index", "no-index", "q|quiet"])
    private static let showOptions = GitOptions(GitDiffOptions.optionSpec + [
        "include-untracked", "only-untracked", "no-include-untracked",
    ])

    private struct Entry {
        var message: String
        var oid: git_oid
    }

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let verbs = ["push", "save", "list", "show", "pop", "apply", "drop", "clear", "branch", "create", "store"]
        var rest = args
        var verb = "push"
        if let first = args.first {
            if verbs.contains(first) {
                verb = first
                rest.removeFirst()
            } else if !first.hasPrefix("-") {
                throw GitError.invalidArguments(
                    "subcommand wasn't specified; 'push' can't be assumed due to unexpected token '\(first)'")
            }
        }

        switch verb {
        case "push", "save":
            return try push(repo: repo, workingDirectory: workingDirectory, args: rest, legacy: verb == "save", output: output)
        case "list":
            var out = GitOutput(write: output)
            for (index, entry) in entries(repo: repo).enumerated() {
                out.line("stash@{\(index)}: \(entry.message)")
            }
            out.flush()
            return 0
        case "show":
            return try show(repo: repo, args: rest, cols: cols, output: output)
        case "pop", "apply":
            let parsed = try applyOptions.parse(rest)
            return try apply(repo: repo, workingDirectory: workingDirectory, spec: parsed.positional.first,
                             reinstateIndex: parsed.toggle("index", off: "no-index", default: false),
                             drop: verb == "pop", quiet: parsed.has("quiet"), output: output)
        case "drop":
            let parsed = try GitOptions(["q|quiet"]).parse(rest)
            let (index, entry) = try resolve(repo: repo, spec: parsed.positional.first)
            try lg2Check(git_stash_drop(repo, index), "failed to drop stash")
            if !parsed.has("quiet") { output(dropped(spec: parsed.positional.first, index: index, entry: entry)) }
            return 0
        case "clear":
            while !entries(repo: repo).isEmpty {
                try lg2Check(git_stash_drop(repo, 0), "failed to clear stash")
            }
            return 0
        case "branch":
            guard let name = rest.first else { throw GitError.invalidArguments("No branch name specified") }
            return try branch(repo: repo, workingDirectory: workingDirectory, name: name,
                              spec: rest.count > 1 ? rest[1] : nil, output: output)
        default:
            throw GitError.invalidArguments("git stash \(verb) is not supported in this build")
        }
    }

    // MARK: - Entries

    private static func entries(repo: OpaquePointer) -> [Entry] {
        final class Box { var entries: [Entry] = [] }
        let box = Box()
        git_stash_foreach(repo, { _, message, oid, payload in
            guard let oid, let payload else { return 0 }
            Unmanaged<Box>.fromOpaque(payload).takeUnretainedValue().entries.append(
                Entry(message: message.map { String(cString: $0) } ?? "", oid: oid.pointee))
            return 0
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.entries
    }

    /// `stash@{2}`, `refs/stash@{2}` or `2`; the newest entry by default.
    private static func resolve(repo: OpaquePointer, spec: String?) throws -> (index: Int, entry: Entry) {
        let all = entries(repo: repo)
        guard !all.isEmpty else { throw GitError.message(1, "No stash entries found.") }
        var index = 0
        if let spec {
            var text = spec
            for prefix in ["refs/stash", "stash"] where text.hasPrefix(prefix) {
                text.removeFirst(prefix.count)
                break
            }
            if text.hasPrefix("@{"), text.hasSuffix("}") { text = String(text.dropFirst(2).dropLast()) }
            guard text.isEmpty || Int(text) != nil else {
                throw GitError.failed("\(spec) is not a valid reference")
            }
            index = Int(text) ?? 0
        }
        guard index >= 0 else { throw GitError.failed("\(spec ?? "stash") is not a valid reference") }
        guard index < all.count else {
            throw GitError.invalidArguments("log for 'stash' only has \(all.count) entries")
        }
        return (index, all[index])
    }

    private static func dropped(spec: String?, index: Int, entry: Entry) -> String {
        var oid = entry.oid
        return "Dropped \(spec ?? "refs/stash@{\(index)}") (\(oidFullString(&oid)))\r\n"
    }

    // MARK: - Push

    private static func push(repo: OpaquePointer, workingDirectory: String?, args: [String], legacy: Bool,
                             output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try pushOptions.parse(args)
        for unsupported in ["patch", "staged"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git stash --\(unsupported) is not supported in this build")
        }
        // `stash save` takes its message as plain words.
        var message = parsed.value("message")
        var operands = parsed.paths
        if legacy {
            if !parsed.positional.isEmpty { message = parsed.positional.joined(separator: " ") }
        } else {
            operands = parsed.positional + parsed.paths
        }

        var stasher: UnsafeMutablePointer<git_signature>?
        if git_signature_default(&stasher, repo) != 0 {
            try lg2Check(git_signature_now(&stasher, "git stash", "git@stash"), "failed to create signature")
        }
        defer { git_signature_free(stasher) }

        var options = git_stash_save_options()
        git_stash_save_options_init(&options, UInt32(GIT_STASH_SAVE_OPTIONS_VERSION))
        if parsed.toggle("keep-index", off: "no-keep-index", default: false) {
            options.flags |= UInt32(GIT_STASH_KEEP_INDEX.rawValue)
        }
        if parsed.toggle("include-untracked", off: "no-include-untracked", default: false) {
            options.flags |= UInt32(GIT_STASH_INCLUDE_UNTRACKED.rawValue)
        }
        if parsed.has("all") {
            options.flags |= UInt32(GIT_STASH_INCLUDE_UNTRACKED.rawValue | GIT_STASH_INCLUDE_IGNORED.rawValue)
        }
        options.stasher = UnsafePointer(stasher)

        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: operands)
        if !specs.isEmpty {
            var index: OpaquePointer?
            try lg2Check(git_repository_index(&index, repo), "failed to open index")
            defer { git_index_free(index) }
            if let missing = try GitPathspec.firstUnmatched(repo: repo, specs: specs, operands: operands,
                                                            index: index!, includeWorkdir: true) {
                throw GitError.failed("pathspec '\(missing)' did not match any file(s) known to git\nDid you forget to 'git add'?")
            }
        }
        // With paths, libgit2 saves only the matches but resets the whole tree,
        // losing every other change. Keep the tree and reset the matches here.
        let keepIndex = options.flags & UInt32(GIT_STASH_KEEP_INDEX.rawValue) != 0
        if !specs.isEmpty { options.flags |= UInt32(GIT_STASH_KEEP_ALL.rawValue) }
        var oid = git_oid()
        let result: Int32 = GitPathspec.withStrArray(specs) { array in
            options.paths = array.pointee
            if let message {
                return message.withCString { text in
                    options.message = text
                    return git_stash_save_with_opts(&oid, repo, &options)
                }
            }
            return git_stash_save_with_opts(&oid, repo, &options)
        }
        if result == GIT_ENOTFOUND.rawValue {
            if !parsed.has("quiet") { output("No local changes to save\r\n") }
            return 0
        }
        try lg2Check(result, "failed to save stash")
        if !specs.isEmpty {
            let tree = try GitRevisions.headTree(repo: repo)
            defer { git_tree_free(tree) }
            var checkout = git_checkout_options()
            git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION))
            checkout.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue
            if options.flags & UInt32(GIT_STASH_INCLUDE_UNTRACKED.rawValue) != 0 {
                checkout.checkout_strategy |= GIT_CHECKOUT_REMOVE_UNTRACKED.rawValue
            }
            try GitPathspec.withStrArray(specs) { array in
                checkout.paths = array.pointee
                if keepIndex {
                    // --keep-index leaves what was staged and drops the rest.
                    try lg2Check(git_checkout_index(repo, nil, &checkout), "failed to reset stashed paths")
                } else {
                    try lg2Check(git_checkout_tree(repo, tree, &checkout), "failed to reset stashed paths")
                }
            }
        }
        if !parsed.has("quiet"), let saved = entries(repo: repo).first {
            output("Saved working directory and index state \(saved.message)\r\n")
        }
        return 0
    }

    // MARK: - Apply and pop

    private static func apply(repo: OpaquePointer, workingDirectory: String?, spec: String?, reinstateIndex: Bool,
                              drop: Bool, quiet: Bool, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let (index, entry) = try resolve(repo: repo, spec: spec)
        var options = git_stash_apply_options()
        git_stash_apply_options_init(&options, UInt32(GIT_STASH_APPLY_OPTIONS_VERSION))
        if reinstateIndex { options.flags = UInt32(GIT_STASH_APPLY_REINSTATE_INDEX.rawValue) }
        options.checkout_options.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue

        var result = git_stash_apply(repo, index, &options)
        if result == GIT_ECONFLICT.rawValue || result == GIT_EMERGECONFLICT.rawValue {
            // With a clean tree nothing can be lost, so merge and leave
            // conflict markers as git does. Otherwise refuse.
            var dirty: OpaquePointer?
            try lg2Check(git_diff_index_to_workdir(&dirty, repo, nil, nil), "failed to read working tree")
            let clean = git_diff_num_deltas(dirty) == 0
            git_diff_free(dirty)
            guard clean else {
                GitDiagnostics.write(
                    GitStyle.fg(GitStyle.errorColor, "error: ")
                    + "Your local changes would be overwritten by applying the stash.\r\n"
                    + "Please commit your changes or stash them before you merge.\r\nAborting\r\n"
                    + "The stash entry is kept in case you need it again.\r\n", fallback: output)
                return 1
            }
            options.checkout_options.checkout_strategy |= GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
            result = git_stash_apply(repo, index, &options)
        }
        try lg2Check(result, "failed to apply stash")

        var index2: OpaquePointer?
        var conflicted = false
        if git_repository_index(&index2, repo) == 0 {
            conflicted = git_index_has_conflicts(index2) != 0
            git_index_free(index2)
        }
        if !quiet {
            let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: workingDirectory, query: .init())
            var out = GitOutput(write: output)
            status.writeLong(to: &out)
            out.flush()
        }
        if conflicted {
            GitDiagnostics.write("The stash entry is kept in case you need it again.\r\n", fallback: output)
            return 1
        }
        if drop {
            try lg2Check(git_stash_drop(repo, index), "failed to drop stash")
            if !quiet { output(dropped(spec: spec, index: index, entry: entry)) }
        }
        return 0
    }

    private static func branch(repo: OpaquePointer, workingDirectory: String?, name: String, spec: String?,
                               output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let (_, entry) = try resolve(repo: repo, spec: spec)
        var oid = entry.oid
        var stash: OpaquePointer?
        try lg2Check(git_commit_lookup(&stash, repo, &oid), "failed to read stash")
        defer { git_commit_free(stash) }
        guard let base = git_commit_parent_id(stash, 0) else {
            throw GitError.invalidArguments("'\(spec ?? "stash@{0}")' is not a stash-like commit")
        }
        var request = GitHeadSwitch.Request()
        request.create = name
        request.target = oidFullString(base)
        request.track = false
        if case .done(let code) = try GitHeadSwitch.run(repo: repo, request: request, output: output), code != 0 {
            return code
        }
        return try apply(repo: repo, workingDirectory: workingDirectory, spec: spec, reinstateIndex: true,
                         drop: true, quiet: false, output: output)
    }

    // MARK: - Show

    private static func show(repo: OpaquePointer, args: [String], cols: UInt16,
                             output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try showOptions.parse(args)
        var format = GitDiffOptions()
        for option in parsed.options { _ = try format.consume(option) }
        let (_, entry) = try resolve(repo: repo, spec: parsed.positional.first)

        var oid = entry.oid
        var stash: OpaquePointer?
        try lg2Check(git_commit_lookup(&stash, repo, &oid), "failed to read stash")
        defer { git_commit_free(stash) }
        var out = GitOutput(write: output)
        // The stash commit's first parent is the commit it was made on.
        try GitLog.writeDiff(repo: repo, commit: stash!, format: format, pathspecs: [], defaults: [.stat],
                             cols: cols, to: &out)
        out.flush()
        return 0
    }
}

#endif
