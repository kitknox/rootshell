#if !targetEnvironment(macCatalyst)

import Foundation

/// Applying commits one after another, for `cherry-pick` and `revert`.
/// Unfinished work is kept in `.git/sequencer` the way git lays it out.
enum GitSequencer {
    enum Kind {
        case cherryPick, revert

        var command: String { self == .cherryPick ? "cherry-pick" : "revert" }
        var verb: String { self == .cherryPick ? "pick" : "revert" }
        var headFile: String { self == .cherryPick ? "CHERRY_PICK_HEAD" : "REVERT_HEAD" }
    }

    static let optionSpec = [
        "n|no-commit", "m|mainline=", "e|edit", "no-edit", "s|signoff", "continue", "abort", "skip", "quit",
        "X|strategy-option=", "strategy=", "S|gpg-sign=?", "no-gpg-sign", "cleanup=", "allow-empty",
        "allow-empty-message", "keep-redundant-commits", "empty=", "rerere-autoupdate", "no-rerere-autoupdate",
        "reference",
    ]

    /// What a run was asked to do. Kept in `sequencer/opts`, in git's own
    /// format, so that --continue and --skip carry on the same way.
    struct Settings {
        var noCommit = false
        var signoff = false
        var recordOrigin = false
        var allowEmpty = false
        var keepRedundant = false
        var mainline: UInt32 = 0
        var strategyOptions: [String] = []
        /// nil follows the configuration; "" signs with the default key.
        var signingKey: String?
        /// git has no stored form for --no-gpg-sign, so it lasts one run.
        var noSign = false

        init() {}

        init(_ parsed: GitParsedArgs) throws {
            noCommit = parsed.has("no-commit")
            signoff = parsed.has("signoff")
            recordOrigin = parsed.has("x")
            allowEmpty = parsed.has("allow-empty")
            keepRedundant = parsed.has("keep-redundant-commits")
            strategyOptions = parsed.values("strategy-option")
            if let requested = parsed.value("mainline") {
                guard let number = UInt32(requested), number > 0 else {
                    throw GitError.status(129, "option `mainline' expects a number greater than zero")
                }
                mainline = number
            }
            for option in parsed.options {
                switch option.name {
                case "gpg-sign":
                    signingKey = option.value ?? ""
                    noSign = false
                case "no-gpg-sign":
                    signingKey = nil
                    noSign = true
                default: break
                }
            }
        }

        init?(file path: String) {
            var config: OpaquePointer?
            guard FileManager.default.fileExists(atPath: path), git_config_open_ondisk(&config, path) == 0 else {
                return nil
            }
            defer { git_config_free(config) }
            func flag(_ name: String) -> Bool {
                var value: Int32 = 0
                return git_config_get_bool(&value, config, "options." + name) == 0 && value != 0
            }
            noCommit = flag("no-commit")
            signoff = flag("signoff")
            recordOrigin = flag("record-origin")
            allowEmpty = flag("allow-empty")
            keepRedundant = flag("keep-redundant-commits")
            var number: Int32 = 0
            if git_config_get_int32(&number, config, "options.mainline") == 0, number > 0 { mainline = UInt32(number) }
            var key = git_buf()
            defer { git_buf_dispose(&key) }
            if git_config_get_string_buf(&key, config, "options.gpg-sign") == 0, let pointer = key.ptr {
                signingKey = String(cString: pointer)
            }
            var iterator: UnsafeMutablePointer<git_config_iterator>?
            if git_config_multivar_iterator_new(&iterator, config, "options.strategy-option", nil) == 0 {
                defer { git_config_iterator_free(iterator) }
                var entry: UnsafeMutablePointer<git_config_entry>?
                while git_config_next(&entry, iterator) == 0, let value = entry?.pointee.value {
                    strategyOptions.append(String(cString: value))
                }
            }
        }

        /// The file to store, or nil when nothing differs from the defaults.
        var fileText: String? {
            func quoted(_ value: String) -> String {
                "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
            }
            var lines: [String] = []
            if noCommit { lines.append("no-commit = true") }
            if signoff { lines.append("signoff = true") }
            if recordOrigin { lines.append("record-origin = true") }
            if allowEmpty { lines.append("allow-empty = true") }
            if keepRedundant { lines.append("keep-redundant-commits = true") }
            if mainline > 0 { lines.append("mainline = \(mainline)") }
            if let signingKey { lines.append("gpg-sign = \(quoted(signingKey))") }
            for option in strategyOptions { lines.append("strategy-option = \(quoted(option))") }
            return lines.isEmpty ? nil : "[options]\n" + lines.map { "\t\($0)\n" }.joined()
        }

        func commitArguments(empty: Bool) -> [String] {
            var arguments = ["--no-edit"]
            if empty { arguments.append("--allow-empty") }
            if signoff { arguments.append("--signoff") }
            if let signingKey { arguments.append(signingKey.isEmpty ? "-S" : "-S\(signingKey)") }
            if noSign { arguments.append("--no-gpg-sign") }
            return arguments
        }
    }

    static func run(kind: Kind, repo: OpaquePointer, workingDirectory: String?, parsed: GitParsedArgs,
                    cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let gitDir = git_repository_path(repo).map { String(cString: $0) } ?? ""
        let manager = FileManager.default
        let inProgress = manager.fileExists(atPath: gitDir + kind.headFile)
            || manager.fileExists(atPath: gitDir + "sequencer/todo")

        func clearState() {
            git_repository_state_cleanup(repo)
            try? manager.removeItem(atPath: gitDir + "sequencer")
        }

        if parsed.has("quit") {
            clearState()
            return 0
        }
        if parsed.has("abort") {
            guard inProgress else {
                GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ") + "no cherry-pick or revert in progress\r\n",
                                     fallback: output)
                throw GitError.invalidArguments("\(kind.command) failed")
            }
            // Back to where the sequence began.
            if let start = try? String(contentsOfFile: gitDir + "sequencer/head", encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !start.isEmpty,
               let commit = try? GitRevisions.commit(repo: repo, start) {
                defer { git_commit_free(commit) }
                try GitMergeSupport.resetMerge(repo: repo, to: commit)
            } else {
                try GitMergeSupport.resetMerge(repo: repo)
            }
            clearState()
            return 0
        }

        func fail(_ reason: String) -> GitError {
            GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ") + reason.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n",
                                 fallback: output)
            return .invalidArguments("\(kind.command) failed")
        }

        // A stopped run goes on with the options it was started with.
        let resuming = parsed.has("continue") || parsed.has("skip")
        let settings = resuming ? Settings(file: gitDir + "sequencer/opts") ?? Settings() : try Settings(parsed)

        var todo: [String] = []
        // Where a sequence of several commits began, for --abort.
        var start: String?
        if resuming {
            guard inProgress else {
                throw fail(parsed.has("skip") ? "no \(kind.command) in progress" : "no cherry-pick or revert in progress")
            }
            // Read what is left first: concluding the commit clears the state.
            todo = (try? String(contentsOfFile: gitDir + "sequencer/todo", encoding: .utf8))?
                .split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) } ?? []
            start = try? String(contentsOfFile: gitDir + "sequencer/head", encoding: .utf8)
            if parsed.has("skip") {
                // A commit refused before it was applied is still first in line.
                if !manager.fileExists(atPath: gitDir + kind.headFile), !todo.isEmpty { todo.removeFirst() }
                try GitMergeSupport.resetMerge(repo: repo)
                git_repository_state_cleanup(repo)
            } else if manager.fileExists(atPath: gitDir + kind.headFile) {
                var index: OpaquePointer?
                try lg2Check(git_repository_index(&index, repo), "failed to open index")
                let unresolved = git_index_has_conflicts(index) != 0
                git_index_free(index)
                if settings.noCommit {
                    // -n never commits: the resolution has to be committed
                    // or stashed by hand before the rest can go on.
                    if unresolved { throw fail("Committing is not possible because you have unmerged files.") }
                    try GitMergeSupport.requireClean(repo: repo, kind: kind, output: output)
                } else {
                    // Conclude the stopped commit with the prepared message,
                    // minus the conflict list left in it as comments.
                    let code = try GitCommit.run(repo: repo, workingDirectory: workingDirectory,
                                                 args: settings.commitArguments(empty: false) + ["--cleanup=strip"],
                                                 cols: cols, output: output)
                    if code != 0 { return code }
                }
            }
        } else {
            if inProgress {
                throw fail("\(kind.command) is already in progress\n"
                    + "hint: try \"git \(kind.command) (--continue | --abort | --quit)\"")
            }
            // Options left by a run that was abandoned must not leak into this one.
            try? manager.removeItem(atPath: gitDir + "sequencer")
            let specs = parsed.positional + parsed.paths
            guard !specs.isEmpty else { throw GitError.usage("") }
            for spec in specs {
                guard GitRevisions.isRevision(repo: repo, spec) else {
                    throw GitError.invalidArguments("bad revision '\(spec)'")
                }
                if GitRevisions.range(spec) != nil {
                    // A range is applied oldest first, or reverted newest first.
                    var query = GitHistoryQuery()
                    query.reverse = kind == .cherryPick
                    try query.walk(repo: repo, revisions: [spec], pathspecs: []) { commit in
                        todo.append(oidFullString(git_commit_id(commit)))
                        return true
                    }
                } else {
                    var oid = try GitRevisions.oid(repo: repo, spec)
                    todo.append(oidFullString(&oid))
                }
            }
            guard !todo.isEmpty else { throw fail("empty commit set passed") }
            try GitMergeSupport.requireClean(repo: repo, kind: kind, output: output)
        }

        if start == nil, todo.count > 1 {
            var head = git_oid()
            if git_reference_name_to_id(&head, repo, "HEAD") == 0 { start = oidFullString(&head) + "\n" }
        }

        let noCommit = settings.noCommit
        let mergeOptions = try GitMergeSupport.mergeOptions(strategyOptions: settings.strategyOptions)
        let mainline = settings.mainline
        let savedSettings = settings.fileText
        /// Writes what is still to do. Each commit made clears the directory,
        /// so the starting point is written again.
        func persist(_ remaining: [String]) {
            guard start != nil || !remaining.isEmpty || savedSettings != nil else { return }
            try? manager.createDirectory(atPath: gitDir + "sequencer", withIntermediateDirectories: true)
            try? savedSettings?.write(toFile: gitDir + "sequencer/opts", atomically: true, encoding: .utf8)
            try? start?.write(toFile: gitDir + "sequencer/head", atomically: true, encoding: .utf8)
            if remaining.isEmpty {
                try? manager.removeItem(atPath: gitDir + "sequencer/todo")
            } else {
                let lines = remaining.map { "\(kind.verb) \($0)\n" }.joined()
                try? lines.write(toFile: gitDir + "sequencer/todo", atomically: true, encoding: .utf8)
            }
        }

        while let hex = todo.first {
            let commit = try GitRevisions.commit(repo: repo, hex)
            defer { git_commit_free(commit) }
            let (short, subject) = GitMergeSupport.describe(commit)

            // A commit that cannot be applied stays first in line, so that
            // --continue tries it again instead of passing over it.
            func refuse() {
                if start != nil { persist(todo) }
            }
            let parentCount = git_commit_parentcount(commit)
            if parentCount > 1 && mainline == 0 {
                refuse()
                throw fail("commit \(hex) is a merge but no -m option was given.")
            }
            if mainline > max(parentCount, 1) {
                refuse()
                throw fail("commit \(hex) does not have parent \(mainline)")
            }
            // `-m 1` on an ordinary commit is allowed and means nothing.
            let parentNumber = parentCount > 1 ? mainline : 0

            // What this commit will write must not collide with local files.
            var commitTree: OpaquePointer?
            var parentTree: OpaquePointer?
            try lg2Check(git_commit_tree(&commitTree, commit), "failed to read commit")
            if parentCount > 0 {
                var parent: OpaquePointer?
                try lg2Check(git_commit_parent(&parent, commit, parentNumber > 0 ? parentNumber - 1 : 0), "failed to read parent")
                git_commit_tree(&parentTree, parent)
                git_commit_free(parent)
            }
            defer {
                git_tree_free(commitTree)
                git_tree_free(parentTree)
            }
            let incoming = kind == .cherryPick
                ? try GitCheckoutBlockers(repo: repo, incomingFrom: parentTree, to: commitTree)
                : try GitCheckoutBlockers(repo: repo, incomingFrom: commitTree, to: parentTree)
            if !incoming.isEmpty {
                refuse()
                incoming.report(action: "merge", before: "merge", output: output)
                throw GitError.invalidArguments("\(kind.command) failed")
            }
            let headTree = try GitRevisions.headTree(repo: repo)
            let autoMerged = kind == .cherryPick
                ? GitMergeSupport.autoMergedPaths(repo: repo, base: parentTree, ours: headTree, theirs: commitTree)
                : GitMergeSupport.autoMergedPaths(repo: repo, base: commitTree, ours: headTree, theirs: parentTree)
            git_tree_free(headTree)

            let blockers = GitCheckoutBlockers()
            let theirLabel = kind == .cherryPick ? "\(short) (\(subject))" : "parent of \(short) (\(subject))"
            let result = GitMergeSupport.withCheckout(ours: "HEAD", theirs: theirLabel, blockers: blockers) { checkout in
                switch kind {
                case .cherryPick:
                    var options = git_cherrypick_options()
                    git_cherrypick_options_init(&options, UInt32(GIT_CHERRYPICK_OPTIONS_VERSION))
                    options.mainline = parentNumber
                    options.merge_opts = mergeOptions
                    options.checkout_opts = checkout
                    return git_cherrypick(repo, commit, &options)
                case .revert:
                    var options = git_revert_options()
                    git_revert_options_init(&options, UInt32(GIT_REVERT_OPTIONS_VERSION))
                    options.mainline = parentNumber
                    options.merge_opts = mergeOptions
                    options.checkout_opts = checkout
                    return git_revert(repo, commit, &options)
                }
            }
            if result != 0 {
                let detail = git_error_last()?.pointee.message.map { String(cString: $0) }
                git_repository_state_cleanup(repo)
                refuse()
                if !blockers.isEmpty {
                    blockers.report(action: "merge", before: "merge", output: output)
                    throw GitError.invalidArguments("\(kind.command) failed")
                }
                throw fail(detail.flatMap { $0 == "no error" ? nil : $0 } ?? "could not apply \(short)... \(subject)")
            }
            // Applied, cleanly or with conflicts: it is no longer to do.
            todo.removeFirst()
            persist(todo)

            if settings.recordOrigin, kind == .cherryPick,
               var message = try? String(contentsOfFile: gitDir + "MERGE_MSG", encoding: .utf8) {
                while message.hasSuffix("\n") { message.removeLast() }
                message += "\n\n(cherry picked from commit \(hex))\n"
                try? message.write(toFile: gitDir + "MERGE_MSG", atomically: true, encoding: .utf8)
            }

            let conflicts = GitMergeSupport.conflictLines(repo: repo, ours: "HEAD", theirs: theirLabel)
            if !conflicts.isEmpty || !autoMerged.isEmpty {
                var announce = GitOutput(write: output)
                let both = GitMergeSupport.conflictedPaths(repo: repo).filter { $0.ours && $0.theirs }.map(\.path)
                for path in Set(autoMerged).union(both).sorted() { announce.line("Auto-merging \(path)") }
                announce.flush()
            }
            if !conflicts.isEmpty {
                // libgit2 writes the conflict list as "#Conflicts:"; git has a space there.
                if let prepared = try? String(contentsOfFile: gitDir + "MERGE_MSG", encoding: .utf8) {
                    try? prepared.replacingOccurrences(of: "\n#Conflicts:\n", with: "\n# Conflicts:\n")
                        .write(toFile: gitDir + "MERGE_MSG", atomically: true, encoding: .utf8)
                }
                var out = GitOutput(write: output)
                for line in conflicts { out.line(line) }
                out.flush()
                let verb = kind == .cherryPick ? "apply" : "revert"
                GitDiagnostics.write(
                    GitStyle.fg(GitStyle.errorColor, "error: ") + "could not \(verb) \(short)... \(subject)\r\n"
                    + "hint: After resolving the conflicts, mark them with\r\n"
                    + "hint: \"git add/rm <pathspec>\", then run\r\n"
                    + "hint: \"git \(kind.command) --continue\".\r\n"
                    + "hint: You can instead skip this commit with \"git \(kind.command) --skip\".\r\n"
                    + "hint: To abort and get back to the state before \"git \(kind.command)\",\r\n"
                    + "hint: run \"git \(kind.command) --abort\".\r\n", fallback: output)
                return 1
            }

            if noCommit {
                // Leave the change staged. A revert keeps its marker so the
                // next `git commit` picks up the prepared message.
                if kind == .cherryPick { try? manager.removeItem(atPath: gitDir + kind.headFile) }
                continue
            }

            // A commit that changes nothing stops the sequence, as in git.
            var index: OpaquePointer?
            try lg2Check(git_repository_index(&index, repo), "failed to open index")
            let tree = try GitRevisions.headTree(repo: repo)
            var diff: OpaquePointer?
            git_diff_tree_to_index(&diff, repo, tree, index, nil)
            let empty = diff.map { git_diff_num_deltas($0) == 0 } ?? false
            git_diff_free(diff)
            git_tree_free(tree)
            git_index_free(index)
            if empty && !settings.allowEmpty && !settings.keepRedundant {
                GitDiagnostics.write(
                    "The previous \(kind.command) is now empty, possibly due to conflict resolution.\r\n"
                    + "If you wish to commit it anyway, use:\r\n\r\n    git commit --allow-empty\r\n\r\n"
                    + "Otherwise, please use 'git \(kind.command) --skip'\r\n", fallback: output)
                let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: workingDirectory, query: .init())
                var out = GitOutput(write: output)
                status.writeLong(to: &out)
                out.flush()
                return 1
            }

            let code = try GitCommit.run(repo: repo, workingDirectory: workingDirectory,
                                         args: settings.commitArguments(empty: empty), cols: cols, output: output)
            if code != 0 { return code }
        }

        try? manager.removeItem(atPath: gitDir + "sequencer")
        if noCommit, kind == .cherryPick { git_repository_state_cleanup(repo) }
        return 0
    }
}

extension GitMergeSupport {
    /// cherry-pick and revert refuse to start over uncommitted changes.
    static func requireClean(repo: OpaquePointer, kind: GitSequencer.Kind,
                             output: @escaping @Sendable (String) -> Void) throws {
        let tree = try GitRevisions.headTree(repo: repo)
        defer { git_tree_free(tree) }
        var staged: OpaquePointer?
        try lg2Check(git_diff_tree_to_index(&staged, repo, tree, nil, nil), "failed to read index")
        defer { git_diff_free(staged) }
        guard git_diff_num_deltas(staged) > 0 else { return }
        GitDiagnostics.write(
            GitStyle.fg(GitStyle.errorColor, "error: ")
            + "your local changes would be overwritten by \(kind.command).\r\n"
            + "hint: commit your changes or stash them to proceed.\r\n", fallback: output)
        throw GitError.invalidArguments("\(kind.command) failed")
    }
}

#endif
