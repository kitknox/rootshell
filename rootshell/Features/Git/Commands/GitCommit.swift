#if !targetEnvironment(macCatalyst)

import Foundation

/// `git commit`: record changes to the repository.
enum GitCommit: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git commit [<options>] [--] [<pathspec>...]\r
        \r
            Record changes to the repository\r
        \r
        Options:\r
            -m, --message <msg>       Use the given message (repeat for more paragraphs)\r
            -F, --file <file>         Read the message from a file\r
            -a, --all                 Stage modified and deleted files first\r
            --amend                   Replace the tip of the current branch\r
            --no-edit                 Keep the existing message (amend, merge)\r
            -e, --edit                Open the editor even with a message\r
            -C, --reuse-message <commit>\r
                                      Reuse the message and author of a commit\r
            -c, --reedit-message <commit>\r
                                      Like -C, but open the editor\r
            --fixup <commit>          Create a "fixup!" commit for <commit>\r
            --squash <commit>         Create a "squash!" commit for <commit>\r
            --author <author>         Override the author ("Name <email>")\r
            --date <date>             Override the author date\r
            --reset-author            Take authorship when amending or reusing\r
            -s, --signoff             Add a Signed-off-by trailer\r
            -o, --only                Commit only the given paths (default with paths)\r
            -i, --include             Stage the given paths, then commit everything staged\r
            --allow-empty             Allow recording an empty commit\r
            --allow-empty-message     Allow an empty message\r
            --dry-run                 Show what would be committed\r
            -q, --quiet               Suppress the summary\r
            -S, --gpg-sign[=<keyid>]  Sign the commit (GPG or SSH, per gpg.format)\r
            --no-gpg-sign             Do not sign the commit\r

        """
    }

    private static let options = GitOptions([
        "m|message=", "F|file=", "a|all", "amend", "no-edit", "e|edit", "C|reuse-message=",
        "c|reedit-message=", "fixup=", "squash=", "author=", "date=", "reset-author", "s|signoff",
        "no-signoff", "o|only", "i|include", "allow-empty", "allow-empty-message", "dry-run",
        "q|quiet", "v|verbose", "S|gpg-sign=?", "no-gpg-sign", "n|no-verify", "verify", "cleanup=",
        "status", "no-status", "u|untracked-files=?", "no-post-rewrite", "t|template=", "trailer=",
        "p|patch", "interactive", "short", "porcelain", "long", "branch", "z|null",
    ])

    /// Whether `git commit <args>` may open the editor. The shell routes those
    /// commands to the interactive path; answering true when unsure is safe.
    nonisolated static func mayNeedEditor(_ args: [String]) -> Bool {
        var hasMessage = false
        for arg in args {
            if arg == "--" { break }
            if arg.hasPrefix("--") {
                let name = arg.dropFirst(2).prefix { $0 != "=" }
                switch name {
                case "edit", "reedit-message", "template": return true
                case "message", "file", "reuse-message", "no-edit", "fixup", "squash", "dry-run", "help",
                     "short", "porcelain", "long", "null":
                    hasMessage = true
                default: break
                }
            } else if arg.hasPrefix("-"), arg.count > 1 {
                scan: for flag in arg.dropFirst() {
                    switch flag {
                    case "e", "c", "t": return true
                    case "m", "F", "C", "h":
                        hasMessage = true
                        break scan
                    case "S", "u": break scan
                    default: continue
                    }
                }
            }
        }
        return !hasMessage
    }

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["patch", "interactive", "template", "trailer"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git commit --\(unsupported) is not supported in this build")
        }

        var signing = SigningOptions()
        for option in parsed.options {
            switch option.name {
            case "gpg-sign":
                signing.explicitSign = true
                signing.keyOverride = option.value
            case "no-gpg-sign":
                signing.explicitSign = false
                signing.keyOverride = nil
            default: break
            }
        }

        let amend = parsed.has("amend")
        let all = parsed.has("all")
        let include = parsed.has("include")
        let allowEmpty = parsed.has("allow-empty")
        let quiet = parsed.has("quiet")
        // The status formats only make sense for a preview, so they imply one.
        let dryRun = ["dry-run", "short", "porcelain", "long", "null"].contains { parsed.has($0) }
        let operands = parsed.positional + parsed.paths
        let state = git_repository_state_t(UInt32(git_repository_state(repo)))
        let merging = state == GIT_REPOSITORY_STATE_MERGE
        let picking = state == GIT_REPOSITORY_STATE_CHERRYPICK || state == GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE

        for (short, name) in [("-C", "reuse-message"), ("-c", "reedit-message"), ("-F", "file")]
        where parsed.has("message") && parsed.has(name) {
            throw GitError.invalidArguments("options '-m' and '\(short)' cannot be used together")
        }
        if all && !operands.isEmpty {
            throw GitError.invalidArguments("paths '\(operands.joined(separator: " ")) ...' with -a does not make sense")
        }
        if parsed.has("only") && operands.isEmpty && !amend {
            throw GitError.invalidArguments("No paths with --include/--only does not make sense.")
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        guard let index else { throw GitError.libgit2(code: -1, message: "index is nil", detail: "", extra: nil) }
        defer { git_index_free(index) }

        if git_index_has_conflicts(index) != 0 {
            GitDiagnostics.write(
                GitStyle.fg(GitStyle.errorColor, "error: ") + "Committing is not possible because you have unmerged files.\r\n"
                + "hint: Fix them up in the work tree, and then use 'git add/rm <file>'\r\n"
                + "hint: as appropriate to mark resolution and make a commit.\r\n", fallback: output)
            throw GitError.invalidArguments("Exiting because of an unresolved conflict.")
        }

        let headCommit = GitRevisions.headCommit(repo: repo)
        defer { git_commit_free(headCommit) }
        if amend {
            guard headCommit != nil else { throw GitError.invalidArguments("You have nothing to amend.") }
            if merging { throw GitError.invalidArguments("You are in the middle of a merge -- cannot amend.") }
            if picking { throw GitError.invalidArguments("You are in the middle of a cherry-pick -- cannot amend.") }
        }

        // Stage what the command line asks for.
        var onlySpecs: [String] = []
        if all {
            try GitPathspec.withStrArray(["*"]) { array in
                try lg2Check(git_index_update_all(index, array, nil, nil), "failed to update files")
            }
            if !dryRun { try lg2Check(git_index_write(index), "failed to write index") }
        } else if !operands.isEmpty {
            if merging && !include {
                throw GitError.invalidArguments("cannot do a partial commit during a merge.")
            }
            let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                                paths: operands, index: index)
            if let missing = try GitPathspec.firstUnmatched(repo: repo, specs: specs, operands: operands,
                                                            index: index, includeWorkdir: false) {
                throw GitError.failed("pathspec '\(missing)' did not match any file(s) known to git")
            }
            try GitPathspec.withStrArray(specs) { array in
                try lg2Check(git_index_update_all(index, array, nil, nil), "failed to update files")
            }
            if !dryRun { try lg2Check(git_index_write(index), "failed to write index") }
            if !include { onlySpecs = specs }
        }

        // The tree to record: the whole index, or HEAD plus the named paths.
        var treeOid = git_oid()
        if amend, parsed.has("only"), operands.isEmpty, let headCommit {
            // --amend --only without paths: reword, leaving staged changes staged.
            treeOid = git_commit_tree_id(headCommit).pointee
        } else if onlySpecs.isEmpty {
            try lg2Check(git_index_write_tree(&treeOid, index), "failed to write tree")
        } else {
            treeOid = try partialTree(repo: repo, index: index, head: headCommit, specs: onlySpecs)
        }
        var tree: OpaquePointer?
        try lg2Check(git_tree_lookup(&tree, repo, &treeOid), "failed to lookup tree")
        defer { git_tree_free(tree) }

        // Parents.
        var parents: [OpaquePointer?] = []
        defer { parents.forEach { git_commit_free($0) } }
        if amend, let headCommit {
            for i in 0..<git_commit_parentcount(headCommit) {
                var parent: OpaquePointer?
                try lg2Check(git_commit_parent(&parent, headCommit, i), "failed to read parent")
                parents.append(parent)
            }
        } else {
            if let headCommit {
                var copy: OpaquePointer?
                try lg2Check(git_commit_dup(&copy, headCommit), "failed to read HEAD")
                parents.append(copy)
            }
            if merging {
                for oid in mergeHeads(repo: repo) {
                    var oid = oid
                    var parent: OpaquePointer?
                    try lg2Check(git_commit_lookup(&parent, repo, &oid), "failed to read MERGE_HEAD")
                    parents.append(parent)
                }
            }
        }

        // Anything to record?
        let baseTree: OpaquePointer? = try {
            guard let first = parents.first, let first else { return nil }
            var base: OpaquePointer?
            try lg2Check(git_commit_tree(&base, first), "failed to read parent tree")
            return base
        }()
        defer { git_tree_free(baseTree) }
        let unchanged: Bool
        if let baseTree {
            unchanged = git_oid_equal(git_tree_id(baseTree), &treeOid) != 0
        } else {
            unchanged = git_tree_entrycount(tree) == 0
        }
        if (unchanged && !allowEmpty && !amend && !merging) || dryRun {
            var query = GitWorktreeStatus.Query()
            if let mode = parsed.value("untracked-files"), mode == "no" { query.untracked = .none }
            let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: workingDirectory, query: query)
            var out = GitOutput(write: output)
            if parsed.has("porcelain") || parsed.has("short") || (parsed.has("null") && !parsed.has("long")) {
                status.writeShort(to: &out, branch: parsed.has("branch"), porcelain: !parsed.has("short"),
                                  nulTerminated: parsed.has("null"))
            } else {
                status.writeLong(to: &out)
            }
            out.flush()
            return unchanged && !allowEmpty && !amend && !merging ? 1 : 0
        }

        // Message and authorship sources.
        var message = parsed.values("message").joined(separator: "\n\n")
        var hasMessage = parsed.has("message")
        var reusedAuthor: OpaquePointer?
        defer { git_commit_free(reusedAuthor) }
        var needsEditor = parsed.has("edit")

        if let file = parsed.value("file") {
            guard file != "-" else {
                throw GitError.invalidArguments("reading the commit message from standard input is not supported")
            }
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            let path = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw GitError.invalidArguments("could not read log file '\(file)'")
            }
            message = text
            hasMessage = true
        }
        if let reuse = parsed.value("reuse-message") ?? parsed.value("reedit-message") {
            let source = try GitRevisions.commit(repo: repo, reuse)
            message = git_commit_message(source).map { String(cString: $0) } ?? ""
            hasMessage = true
            reusedAuthor = source
            if parsed.has("reedit-message") { needsEditor = true }
        }
        for kind in ["fixup", "squash"] {
            guard let target = parsed.value(kind) else { continue }
            let commit = try GitRevisions.commit(repo: repo, target)
            defer { git_commit_free(commit) }
            let subject = GitCommitFormatter.split(message: git_commit_message(commit).map { String(cString: $0) } ?? "").subject
            message = "\(kind)! \(subject)" + (message.isEmpty ? "" : "\n\n" + message)
            hasMessage = true
        }

        let gitDir = git_repository_path(repo).map { String(cString: $0) } ?? ""
        var template = ""
        if !hasMessage {
            if amend, let headCommit {
                template = git_commit_message(headCommit).map { String(cString: $0) } ?? ""
                if parsed.has("no-edit") {
                    message = template
                    hasMessage = true
                }
            } else if state != GIT_REPOSITORY_STATE_NONE,
                      let prepared = try? String(contentsOfFile: gitDir + "MERGE_MSG", encoding: .utf8) {
                template = prepared
                if parsed.has("no-edit") {
                    message = prepared
                    hasMessage = true
                }
            }
        }
        if amend, reusedAuthor == nil, !parsed.has("reset-author"), let headCommit {
            try lg2Check(git_commit_dup(&reusedAuthor, headCommit), "failed to read HEAD")
        } else if picking, reusedAuthor == nil, !parsed.has("reset-author") {
            var oid = git_oid()
            if git_reference_name_to_id(&oid, repo, "CHERRY_PICK_HEAD") == 0 {
                git_commit_lookup(&reusedAuthor, repo, &oid)
            }
        }

        if !hasMessage || needsEditor {
            return try requestEditor(repo: repo, gitDir: gitDir, workingDirectory: workingDirectory,
                                     initial: hasMessage ? message : template, parsed: parsed,
                                     signing: signing, operands: operands)
        }

        let cleanupMode = parsed.value("cleanup") ?? "whitespace"
        if cleanupMode != "verbatim" {
            message = Self.cleanup(message, stripComments: cleanupMode == "strip")
        }
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !parsed.has("allow-empty-message") {
            GitDiagnostics.write("Aborting commit due to empty commit message.\r\n", fallback: output)
            return 1
        }

        // Identity.
        // GIT_AUTHOR_* and GIT_COMMITTER_* override the configured identity.
        var author: UnsafeMutablePointer<git_signature>?
        var defaultCommitter: UnsafeMutablePointer<git_signature>?
        defer {
            git_signature_free(author)
            git_signature_free(defaultCommitter)
        }
        guard git_signature_default_from_env(&author, &defaultCommitter, repo) == 0,
              let committer = defaultCommitter else {
            GitDiagnostics.write(
                "Author identity unknown\r\n\r\n*** Please tell me who you are.\r\n\r\nRun\r\n\r\n"
                + "  git config --global user.email \"you@example.com\"\r\n"
                + "  git config --global user.name \"Your Name\"\r\n\r\n"
                + "to set your account's default identity.\r\n"
                + "Omit --global to set the identity only in this repository.\r\n\r\n", fallback: output)
            throw GitError.invalidArguments("unable to auto-detect email address")
        }
        if let reusedAuthor, !parsed.has("reset-author"), let original = git_commit_author(reusedAuthor) {
            git_signature_free(author)
            author = nil
            try lg2Check(git_signature_dup(&author, original), "failed to copy author")
        }
        if let override = parsed.value("author") {
            let (name, email) = try resolveAuthor(repo: repo, override)
            var replaced: UnsafeMutablePointer<git_signature>?
            try lg2Check(git_signature_new(&replaced, name, email, author!.pointee.when.time, author!.pointee.when.offset),
                         "invalid author")
            git_signature_free(author)
            author = replaced
        }
        if let dateText = parsed.value("date") {
            guard let when = GitDate.parse(dateText) else {
                throw GitError.invalidArguments("invalid date format: \(dateText)")
            }
            author!.pointee.when = when
        }
        guard let author else { throw GitError.invalidArguments("unable to determine the author") }

        if parsed.toggle("signoff", off: "no-signoff", default: false) {
            let name = committer.pointee.name.map { String(cString: $0) } ?? ""
            let email = committer.pointee.email.map { String(cString: $0) } ?? ""
            message = Self.appendSignoff(message, "Signed-off-by: \(name) <\(email)>")
        }

        // Write the commit, then move HEAD.
        let config = readSigningConfig(repo: repo)
        var commitOid = git_oid()
        let parentCount = parents.count
        if signing.explicitSign ?? config.gpgsign {
            var buf = git_buf()
            defer { git_buf_dispose(&buf) }
            try lg2Check(parents.withUnsafeMutableBufferPointer { pointer in
                git_commit_create_buffer(&buf, repo, author, committer, nil, message, tree, parentCount,
                                         parentCount == 0 ? nil : pointer.baseAddress)
            }, "failed to create commit buffer")
            guard let ptr = buf.ptr else {
                throw GitError.libgit2(code: -1, message: "empty commit buffer", detail: "", extra: nil)
            }
            let content = String(cString: ptr)
            // Use the committer time as the signature creation time so the
            // OpenPGP signature timestamp matches the commit.
            let signatureTime = Date(timeIntervalSince1970: TimeInterval(committer.pointee.when.time))
            let workDir = git_repository_workdir(repo).map { String(cString: $0) }
            let armored: String
            switch GitCommitSigner.signBlocking(content: content, format: config.format,
                                                signingKey: signing.keyOverride ?? config.signingKey,
                                                signatureTime: signatureTime, workingDirectory: workDir) {
            case .success(let signature):
                armored = signature
            case .failure(let error):
                let detail = (error as? GitSignError)?.errorDescription ?? error.localizedDescription
                GitDiagnostics.write(
                    GitStyle.fg(GitStyle.errorColor, "error: gpg failed to sign the data\r\nerror: \(detail)\r\n"),
                    fallback: output)
                throw GitError.invalidArguments("failed to write commit object")
            }
            try lg2Check(git_commit_create_with_signature(&commitOid, repo, content, armored, "gpgsig"),
                         "failed to write signed commit")
        } else {
            try lg2Check(parents.withUnsafeMutableBufferPointer { pointer in
                git_commit_create(&commitOid, repo, nil, author, committer, nil, message, tree, parentCount,
                                  parentCount == 0 ? nil : pointer.baseAddress)
            }, "failed to create commit")
        }

        let subject = GitCommitFormatter.split(message: message).subject
        let action: String
        if amend { action = "commit (amend)" }
        else if merging { action = "commit (merge)" }
        else if picking { action = "commit (cherry-pick)" }
        else if parents.isEmpty { action = "commit (initial)" }
        else { action = "commit" }
        try updateHead(repo: repo, oid: &commitOid,
                       logMessage: "\(action): \(subject.trimmingCharacters(in: .whitespaces))")
        if state != GIT_REPOSITORY_STATE_NONE {
            // A sequence with commits still to apply outlives this one, so
            // that --continue can go on after a commit made by hand.
            let sequence = gitDir + "sequencer/"
            let kept = FileManager.default.fileExists(atPath: sequence + "todo")
                ? ["todo", "head", "opts"].compactMap { name in
                    FileManager.default.contents(atPath: sequence + name).map { (name, $0) }
                } : []
            git_repository_state_cleanup(repo)
            if !kept.isEmpty {
                try? FileManager.default.createDirectory(atPath: sequence, withIntermediateDirectories: true)
                for (name, data) in kept { FileManager.default.createFile(atPath: sequence + name, contents: data) }
            }
        }

        guard !quiet else { return 0 }
        var out = GitOutput(write: output)
        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
        var heading = "[" + GitStyle.fg(GitStyle.branch, branch.name ?? "detached HEAD")
        if parents.isEmpty { heading += " (root-commit)" }
        out.line(heading + " " + GitStyle.fg(GitStyle.hash, oidShortString(&commitOid)) + "] " + subject)

        func identity(_ signature: UnsafePointer<git_signature>) -> String {
            "\(signature.pointee.name.map { String(cString: $0) } ?? "") <\(signature.pointee.email.map { String(cString: $0) } ?? "")>"
        }
        if identity(author) != identity(committer) {
            out.line(" Author: \(identity(author))")
        }
        if reusedAuthor != nil || parsed.has("date") {
            out.line(" Date: \(GitDate.format(author.pointee.when))")
        }
        if parents.count <= 1 {
            var diff: OpaquePointer?
            let format = GitDiffOptions()
            try format.withOptions { diffOptions in
                try lg2Check(git_diff_tree_to_tree(&diff, repo, baseTree, tree, diffOptions), "failed to summarize commit")
            }
            defer { git_diff_free(diff) }
            if let diff {
                try format.findSimilar(diff)
                if let line = GitDiffOptions.shortstat(diff: diff) { out.line(line) }
                for line in GitDiffOptions.summaryLines(diff: diff) { out.line(line) }
            }
        }
        out.flush()
        return 0
    }

    // MARK: - Message helpers

    /// git's default cleanup: trim trailing whitespace, drop leading and
    /// trailing blank lines, collapse runs of blank lines.
    static func cleanup(_ message: String, stripComments: Bool) -> String {
        var lines: [String] = []
        for raw in message.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if stripComments && raw.hasPrefix("#") { continue }
            var line = raw
            while let last = line.last, last == " " || last == "\t" { line.removeLast() }
            if line.isEmpty && (lines.isEmpty || lines.last == "") { continue }
            lines.append(line)
        }
        while lines.last == "" { lines.removeLast() }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    private static func appendSignoff(_ message: String, _ trailer: String) -> String {
        var body = message
        while body.hasSuffix("\n") { body.removeLast() }
        let lines = body.components(separatedBy: "\n")
        guard !lines.contains(trailer) else { return body + "\n" }
        // Join an existing trailer block instead of starting a new paragraph.
        let lastParagraph = lines.reversed().prefix { !$0.isEmpty }
        let isTrailerBlock = lines.count > lastParagraph.count && !lastParagraph.isEmpty && lastParagraph.allSatisfy {
            $0.range(of: #"^[A-Za-z0-9-]+: "#, options: .regularExpression) != nil
                || $0.hasPrefix("(cherry picked from commit ")
        }
        return body + (isTrailerBlock ? "\n" : "\n\n") + trailer + "\n"
    }

    /// `Name <email>`, or a pattern matched against existing authors.
    private static func resolveAuthor(repo: OpaquePointer, _ text: String) throws -> (String, String) {
        if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
            let name = text[..<open].trimmingCharacters(in: .whitespaces)
            return (name, String(text[text.index(after: open)..<close]))
        }
        var walk: OpaquePointer?
        if git_revwalk_new(&walk, repo) == 0, git_revwalk_push_head(walk) == 0 {
            defer { git_revwalk_free(walk) }
            var oid = git_oid()
            while git_revwalk_next(&oid, walk) == 0 {
                var commit: OpaquePointer?
                guard git_commit_lookup(&commit, repo, &oid) == 0 else { continue }
                defer { git_commit_free(commit) }
                guard let signature = git_commit_author(commit)?.pointee else { continue }
                let name = signature.name.map { String(cString: $0) } ?? ""
                let email = signature.email.map { String(cString: $0) } ?? ""
                if "\(name) <\(email)>".localizedCaseInsensitiveContains(text) { return (name, email) }
            }
        }
        throw GitError.invalidArguments("--author '\(text)' is not 'Name <email>' and matches no existing author")
    }

    private static func mergeHeads(repo: OpaquePointer) -> [git_oid] {
        final class Box { var oids: [git_oid] = [] }
        let box = Box()
        git_repository_mergehead_foreach(repo, { oid, payload in
            guard let oid, let payload else { return 0 }
            Unmanaged<Box>.fromOpaque(payload).takeUnretainedValue().oids.append(oid.pointee)
            return 0
        }, Unmanaged.passUnretained(box).toOpaque())
        return box.oids
    }

    /// HEAD's tree with only the paths matching `specs` taken from the index.
    private static func partialTree(repo: OpaquePointer, index: OpaquePointer, head: OpaquePointer?,
                                    specs: [String]) throws -> git_oid {
        var scratch: OpaquePointer?
        try lg2Check(git_index_new(&scratch), "failed to create index")
        defer { git_index_free(scratch) }
        if let head {
            var headTree: OpaquePointer?
            try lg2Check(git_commit_tree(&headTree, head), "failed to read HEAD")
            defer { git_tree_free(headTree) }
            try lg2Check(git_index_read_tree(scratch, headTree), "failed to read HEAD")
        }
        return try GitPathspec.withStrArray(specs) { array in
            var spec: OpaquePointer?
            try lg2Check(git_pathspec_new(&spec, array), "invalid pathspec")
            defer { git_pathspec_free(spec) }

            var stale: [String] = []
            for i in 0..<git_index_entrycount(scratch) {
                guard let path = git_index_get_byindex(scratch, i)?.pointee.path,
                      git_pathspec_matches_path(spec, 0, path) != 0,
                      git_index_get_bypath(index, path, 0) == nil else { continue }
                stale.append(String(cString: path))
            }
            for path in stale {
                try lg2Check(git_index_remove_bypath(scratch, path), "failed to update tree")
            }
            for i in 0..<git_index_entrycount(index) {
                guard let entry = git_index_get_byindex(index, i), let path = entry.pointee.path,
                      git_pathspec_matches_path(spec, 0, path) != 0 else { continue }
                try lg2Check(git_index_add(scratch, entry), "failed to update tree")
            }
            var oid = git_oid()
            try lg2Check(git_index_write_tree_to(&oid, scratch, repo), "failed to write tree")
            return oid
        }
    }

    // MARK: - Signing options

    /// Commit-signing flags parsed from the command line. The resolved
    /// decision (whether to sign, in which format, with which key) combines
    /// these with `commit.gpgsign` / `gpg.format` / `user.signingkey`.
    private struct SigningOptions {
        /// The latest explicit signing decision on the command line:
        /// `true` for `-S` / `--gpg-sign[=key]`, `false` for
        /// `--no-gpg-sign`, `nil` when neither appeared. The last flag wins.
        var explicitSign: Bool?
        /// Inline key id from the latest `-S<key>` / `--gpg-sign=<key>`.
        var keyOverride: String?

        /// Re-emit the flags so they survive the editor / AI-commit
        /// re-dispatch (`git commit -m <msg>` + passthroughArgs).
        var passthroughArgs: [String] {
            switch explicitSign {
            case .some(false):
                return ["--no-gpg-sign"]
            case .some(true):
                if let key = keyOverride, !key.isEmpty { return ["-S\(key)"] }
                return ["-S"]
            case .none:
                return []
            }
        }
    }

    // MARK: - Editor-based commit

    /// Write a COMMIT_EDITMSG template and throw `editorNeeded` to launch the
    /// editor. The shell re-runs `git commit -m <edited> <passthrough>`.
    private static func requestEditor(repo: OpaquePointer, gitDir: String, workingDirectory: String?,
                                      initial: String, parsed: GitParsedArgs, signing: SigningOptions,
                                      operands: [String]) throws -> Int32 {
        guard !gitDir.isEmpty else {
            throw GitError.libgit2(code: -1, message: "cannot determine .git directory", detail: "", extra: nil)
        }
        guard let workDirC = git_repository_workdir(repo) else {
            throw GitError.libgit2(code: -1, message: "cannot determine working directory", detail: "", extra: nil)
        }
        var workDir = String(cString: workDirC)
        if workDir.hasSuffix("/") { workDir = String(workDir.dropLast()) }
        let shellDirectory = workingDirectory ?? workDir

        var body = initial
        while body.hasSuffix("\n") { body.removeLast() }
        var template = body.isEmpty ? "\n" : body + "\n\n"
        template += "# Please enter the commit message for your changes. Lines starting\n"
        template += "# with '#' will be ignored, and an empty message aborts the commit.\n"
        template += "#\n"

        // The same summary `git status` prints, commented out.
        let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: shellDirectory, query: .init())
        let captured = GitOutput.capture { status.writeLong(to: &$0) }
        for line in captured.components(separatedBy: "\n").dropLast() {
            template += line.isEmpty ? "#\n" : (line.hasPrefix("\t") ? "#\(line)\n" : "# \(line)\n")
        }

        let path = (gitDir as NSString).appendingPathComponent("COMMIT_EDITMSG")
        try template.write(toFile: path, atomically: true, encoding: .utf8)

        var passthrough: [String] = []
        for flag in ["allow-empty", "allow-empty-message", "amend", "reset-author", "signoff", "quiet", "include", "only"]
        where parsed.has(flag) {
            passthrough.append("--\(flag)")
        }
        for name in ["author", "date", "cleanup"] {
            if let value = parsed.value(name) { passthrough.append("--\(name)=\(value)") }
        }
        // -c, or -C with -e: the edited text comes back as -m, so only the
        // authorship of the reused commit is carried over.
        if let reuse = parsed.value("reuse-message") ?? parsed.value("reedit-message"), !parsed.has("reset-author"),
           let source = try? GitRevisions.commit(repo: repo, reuse) {
            defer { git_commit_free(source) }
            if let author = git_commit_author(source)?.pointee {
                let name = author.name.map { String(cString: $0) } ?? ""
                let email = author.email.map { String(cString: $0) } ?? ""
                if parsed.value("author") == nil { passthrough.append("--author=\(name) <\(email)>") }
                if parsed.value("date") == nil, author.when.time >= 0 {
                    let minutes = abs(Int(author.when.offset))
                    let zone = String(format: "%@%02d%02d", author.when.offset < 0 ? "-" : "+", minutes / 60, minutes % 60)
                    passthrough.append("--date=@\(author.when.time) \(zone)")
                }
            }
        }
        passthrough.append(contentsOf: signing.passthroughArgs)
        if !operands.isEmpty {
            passthrough.append("--")
            passthrough.append(contentsOf: operands)
        }

        throw GitError.editorNeeded(request: GitEditorRequest(
            filePath: path,
            workingDirectory: shellDirectory,
            passthroughArgs: passthrough,
            hasInitialMessage: !body.isEmpty
        ))
    }

    // MARK: - Signing config + ref update

    /// Read the signing-related config from the merged repo config.
    private static func readSigningConfig(repo: OpaquePointer) -> (gpgsign: Bool, format: GitSignFormat, signingKey: String?) {
        var cfg: OpaquePointer?
        guard git_repository_config(&cfg, repo) == 0, let cfg else {
            return (false, .openpgp, nil)
        }
        defer { git_config_free(cfg) }

        var gpgsign = false
        var boolVal: Int32 = 0
        if git_config_get_bool(&boolVal, cfg, "commit.gpgsign") == 0 {
            gpgsign = boolVal != 0
        }

        var format: GitSignFormat = .openpgp
        if let fmt = configString(cfg, "gpg.format"), fmt.lowercased() == "ssh" {
            format = .ssh
        }

        return (gpgsign, format, configString(cfg, "user.signingkey"))
    }

    /// Read a string config value into an owned Swift string (copies via
    /// git_buf so the value outlives the config handle).
    private static func configString(_ cfg: OpaquePointer, _ key: String) -> String? {
        var buf = git_buf()
        defer { git_buf_dispose(&buf) }
        guard git_config_get_string_buf(&buf, cfg, key) == 0, let ptr = buf.ptr else {
            return nil
        }
        let value = String(cString: ptr)
        return value.isEmpty ? nil : value
    }

    /// Point HEAD's branch (or a detached HEAD) at the new commit and write
    /// the reflog entry git would.
    private static func updateHead(repo: OpaquePointer, oid: inout git_oid, logMessage: String) throws {
        var headRef: OpaquePointer?
        guard git_reference_lookup(&headRef, repo, "HEAD") == 0, let headRef else {
            throw GitError.libgit2(code: -1, message: "cannot resolve HEAD", detail: "", extra: nil)
        }
        defer { git_reference_free(headRef) }

        var newRef: OpaquePointer?
        defer { git_reference_free(newRef) }
        if let target = git_reference_symbolic_target(headRef) {
            // Force-create covers an existing branch and an unborn one.
            try lg2Check(git_reference_create(&newRef, repo, target, &oid, 1, logMessage),
                         "failed to update branch reference")
        } else {
            try lg2Check(git_reference_create(&newRef, repo, "HEAD", &oid, 1, logMessage),
                         "failed to update detached HEAD")
        }
    }

    // MARK: - Staged Diff Text (for AI commit messages)

    /// Get the staged diff as plain patch text for AI commit message generation.
    /// Can be called from any thread — manages its own libgit2 lifecycle.
    /// Returns nil if there are no staged changes or if diff extraction fails.
    static func stagedDiffText(workingDirectory: String, maxLength: Int = 15000) -> String? {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        var repo: OpaquePointer?
        guard git_repository_open_ext(&repo, workingDirectory, 0, nil) == 0, let repo else {
            return nil
        }
        defer { git_repository_free(repo) }

        var index: OpaquePointer?
        guard git_repository_index(&index, repo) == 0, let index else {
            return nil
        }
        defer { git_index_free(index) }

        // Get HEAD tree (nil for initial commit)
        let headTree = try? GitRevisions.headTree(repo: repo)
        defer { git_tree_free(headTree) }

        // Diff tree-to-index (staged changes)
        var diff: OpaquePointer?
        guard git_diff_tree_to_index(&diff, repo, headTree, index, nil) == 0, let diff else {
            return nil
        }
        defer { git_diff_free(diff) }

        guard git_diff_num_deltas(diff) > 0 else { return nil }

        // Format as patch text
        var buf = git_buf()
        guard git_diff_to_buf(&buf, diff, GIT_DIFF_FORMAT_PATCH) == 0 else {
            return nil
        }
        defer { git_buf_dispose(&buf) }

        guard let ptr = buf.ptr else { return nil }
        var text = String(cString: ptr)

        if text.count > maxLength {
            text = String(text.prefix(maxLength)) + "\n... (diff truncated)"
        }

        return text
    }
}

#endif
