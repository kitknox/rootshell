#if !targetEnvironment(macCatalyst)

import Foundation

/// `git tag`: create, list, delete or verify tags.
enum GitTag: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git tag [-a | -m <msg> | -F <file>] [-f] <tagname> [<commit>]\r
               git tag -d <tagname>...\r
               git tag [-n[<num>]] [-l] [--contains <commit>] [--sort=<key>] [--format=<format>] [<pattern>...]\r
        \r
            Create, list, delete or verify a tag object\r
        \r
        Options:\r
            -a, --annotate       Make an annotated tag\r
            -m, --message <msg>  Tag message (implies -a)\r
            -F, --file <file>    Read the message from a file (implies -a)\r
            -f, --force          Replace the tag if it exists\r
            -d, --delete         Delete tags\r
            -l, --list           List tags, optionally matching patterns\r
            -n[<num>]            Print <num> lines of each tag message\r
            --sort=<key>         Sort by a field, e.g. -version:refname or creatordate\r
            --format=<format>    Format as in git for-each-ref\r
            --contains <commit>, --no-contains <commit>, --points-at <object>\r
            --merged [<commit>], --no-merged [<commit>]\r

        """
    }

    private static let options = GitOptions([
        "a|annotate", "m|message=", "F|file=", "f|force", "d|delete", "l|list", "n=?", "sort=", "format=",
        "contains=?", "no-contains=?", "merged=?", "no-merged=?", "points-at=?", "i|ignore-case",
        "s|sign", "u|local-user=", "no-sign", "v|verify", "column=?", "no-column", "color=?", "no-color",
        "create-reflog", "e|edit", "cleanup=",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }

        let normalized = GitOptions.attachingValues(args, to: ["--merged", "--no-merged", "--contains", "--no-contains", "--points-at"])
        let parsed = try options.parse(normalized)
        for unsupported in ["sign", "local-user", "verify", "edit"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git tag --\(unsupported) is not supported in this build")
        }
        let names = parsed.positional + parsed.paths

        if parsed.has("delete") {
            guard !names.isEmpty else { throw GitError.usage("") }
            var status: Int32 = 0
            for name in names {
                var oid = git_oid()
                guard git_reference_name_to_id(&oid, repo, "refs/tags/\(name)") == 0 else {
                    GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ") + "tag '\(name)' not found.\r\n",
                                         fallback: output)
                    status = 1
                    continue
                }
                try lg2Check(git_tag_delete(repo, name), "failed to delete tag '\(name)'")
                output("Deleted tag '\(name)' (was \(oidShortString(&oid)))\r\n")
            }
            return status
        }

        let listOptions = ["list", "n", "sort", "format", "contains", "no-contains", "merged", "no-merged", "points-at"]
        if names.isEmpty || listOptions.contains(where: parsed.has) {
            return try list(repo: repo, parsed: parsed, patterns: names, output: output)
        }
        guard names.count <= 2 else { throw GitError.invalidArguments("too many arguments") }
        return try create(repo: repo, workingDirectory: workingDirectory, parsed: parsed, name: names[0],
                          target: names.count > 1 ? names[1] : "HEAD", output: output)
    }

    private static func create(repo: OpaquePointer, workingDirectory: String?, parsed: GitParsedArgs,
                               name: String, target: String,
                               output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, target) == 0, let object else {
            throw GitError.invalidArguments("Failed to resolve '\(target)' as a valid ref.")
        }
        defer { git_object_free(object) }
        let force: Int32 = parsed.has("force") ? 1 : 0

        var message = parsed.values("message").joined(separator: "\n\n")
        if let file = parsed.value("file") {
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            let path = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw GitError.invalidArguments("could not open or read '\(file)'")
            }
            message = text
        }
        let annotated = parsed.has("annotate") || parsed.has("message") || parsed.has("file")

        var previous = git_oid()
        let replaced = force != 0 && git_reference_name_to_id(&previous, repo, "refs/tags/\(name)") == 0
        var oid = git_oid()
        let result: Int32
        if annotated {
            guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw GitError.invalidArguments("no tag message? Use -m <msg> to provide one.")
            }
            var tagger: UnsafeMutablePointer<git_signature>?
            guard git_signature_default(&tagger, repo) == 0, let tagger else {
                throw GitError.invalidArguments("unable to auto-detect email address\nhint: set user.name and user.email with git config")
            }
            defer { git_signature_free(tagger) }
            result = git_tag_create(&oid, repo, name, object, tagger, GitCommit.cleanup(message, stripComments: false), force)
        } else {
            result = git_tag_create_lightweight(&oid, repo, name, object, force)
        }
        if result == GIT_EEXISTS.rawValue {
            throw GitError.invalidArguments("tag '\(name)' already exists")
        }
        if result == GIT_EINVALIDSPEC.rawValue {
            throw GitError.invalidArguments("'\(name)' is not a valid tag name.")
        }
        try lg2Check(result, "failed to create tag '\(name)'")
        if replaced, git_oid_equal(&previous, &oid) == 0 {
            output("Updated tag '\(name)' (was \(oidShortString(&previous)))\r\n")
        }
        return 0
    }

    private static func list(repo: OpaquePointer, parsed: GitParsedArgs, patterns: [String],
                             output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        var refs = GitRefs.list(repo: repo, prefixes: ["refs/tags/"])
        refs = refs.filter { GitRefs.matches($0, patterns: patterns, short: true) }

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
        if var target = try commit("points-at") {
            refs = refs.filter { ref in
                var peeled = ref.commit ?? ref.oid
                return git_oid_equal(&peeled, &target) != 0
            }
        }
        try GitRefs.sort(&refs, keys: parsed.values("sort"), repo: repo)

        var out = GitOutput(write: output)
        let lines = parsed.has("n") ? max(Int(parsed.value("n") ?? "1") ?? 1, 1) : 0
        for ref in refs {
            if let format = parsed.value("format") {
                out.line(GitRefs.format(format, ref: ref, repo: repo, head: nil))
            } else if lines > 0 {
                // Annotation lines, or the commit subject for a lightweight tag.
                let message = GitRefs.format("%(contents)", ref: ref, repo: repo, head: nil)
                let shown = message.components(separatedBy: "\n").filter { !$0.isEmpty }.prefix(lines)
                let name = ref.short.padding(toLength: max(15, ref.short.count), withPad: " ", startingAt: 0)
                out.line("\(name) \(shown.first ?? "")")
                for extra in shown.dropFirst() { out.line("    \(extra)") }
            } else {
                out.line(ref.short)
            }
        }
        out.flush()
        return 0
    }
}

#endif
