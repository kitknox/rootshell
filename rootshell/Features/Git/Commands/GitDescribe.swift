#if !targetEnvironment(macCatalyst)

import Foundation

/// `git describe`: give an object a human readable name based on a ref.
enum GitDescribe: GitSubcommand {
    static var helpText: String {
        """
        usage: git describe [<options>] [<commit-ish>...]\r
               git describe [<options>] --dirty\r
        \r
            Give an object a human readable name based on an available ref\r
        \r
        Options:\r
            --tags               Use any tag, even unannotated ones\r
            --all                Use any ref\r
            --always             Fall back to an abbreviated commit name\r
            --long               Always use the long format\r
            --abbrev=<n>         Use <n> digits for the commit name (0 hides it)\r
            --dirty[=<mark>]     Append <mark> when the working tree has changes\r
            --exact-match        Only output exact matches\r
            --match <pattern>    Only consider tags matching <pattern>\r
            --first-parent       Follow only the first parent\r
            --contains           Find the tag that comes after the commit\r

        """
    }

    private static let options = GitOptions([
        "tags", "all", "always", "long", "abbrev=?", "dirty=?", "broken=?", "exact-match", "match=", "exclude=",
        "first-parent", "contains", "candidates=", "debug",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let specs = parsed.positional + parsed.paths

        if parsed.has("contains") {
            for spec in specs.isEmpty ? ["HEAD"] : specs {
                output(try containing(repo: repo, spec: spec, tagsOnly: !parsed.has("all")) + "\r\n")
            }
            return 0
        }

        var describe = git_describe_options()
        git_describe_options_init(&describe, UInt32(GIT_DESCRIBE_OPTIONS_VERSION))
        if parsed.has("all") {
            describe.describe_strategy = GIT_DESCRIBE_ALL.rawValue
        } else if parsed.has("tags") {
            describe.describe_strategy = GIT_DESCRIBE_TAGS.rawValue
        }
        describe.only_follow_first_parent = parsed.has("first-parent") ? 1 : 0
        describe.show_commit_oid_as_fallback = parsed.has("always") ? 1 : 0
        if parsed.has("exact-match") { describe.max_candidates_tags = 0 }
        if let candidates = try parsed.int("candidates") { describe.max_candidates_tags = UInt32(clamping: candidates) }

        var format = git_describe_format_options()
        git_describe_format_options_init(&format, UInt32(GIT_DESCRIBE_FORMAT_OPTIONS_VERSION))
        if parsed.has("abbrev") { format.abbreviated_size = UInt32(clamping: Int(parsed.value("abbrev") ?? "7") ?? 7) }
        format.always_use_long_format = parsed.has("long") ? 1 : 0

        let pattern = parsed.value("match")
        let dirtyMark = parsed.has("dirty") ? (parsed.value("dirty") ?? "-dirty") : nil
        if dirtyMark != nil, !specs.isEmpty {
            throw GitError.invalidArguments("option '--dirty' and commit-ishes cannot be used together")
        }

        for spec in specs.isEmpty ? ["HEAD"] : specs {
            var result: OpaquePointer?
            defer { git_describe_result_free(result) }
            let commit = try GitRevisions.commit(repo: repo, spec)
            defer { git_commit_free(commit) }

            let status: Int32 = (pattern ?? "").withCString { patternText in
                if pattern != nil { describe.pattern = patternText }
                // --dirty describes HEAD together with the working tree.
                return dirtyMark != nil ? git_describe_workdir(&result, repo, &describe)
                    : git_describe_commit(&result, commit, &describe)
            }
            guard status == 0 else {
                let name = oidFullString(git_commit_id(commit))
                if GitRefs.list(repo: repo, prefixes: ["refs/tags/"]).isEmpty, !parsed.has("all") {
                    throw GitError.invalidArguments("No names found, cannot describe anything.")
                }
                if parsed.has("exact-match") {
                    throw GitError.invalidArguments("no tag exactly matches '\(name)'")
                }
                if !parsed.has("tags"), !parsed.has("all") {
                    throw GitError.invalidArguments("No annotated tags can describe '\(name)'.\nHowever, there were unannotated tags: try --tags.")
                }
                throw GitError.invalidArguments("No tags can describe '\(name)'.\nTry --always, or create some tags.")
            }

            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            let formatted: Int32 = (dirtyMark ?? "").withCString { mark in
                if dirtyMark != nil { format.dirty_suffix = mark }
                return git_describe_format(&buffer, result, &format)
            }
            try lg2Check(formatted, "failed to format description")
            output("\(buffer.ptr.map { String(cString: $0) } ?? "")\r\n")
        }
        return 0
    }

    /// `v1.0~2`: the nearest tag whose first-parent history reaches the commit.
    private static func containing(repo: OpaquePointer, spec: String, tagsOnly: Bool) throws -> String {
        var target = try GitRevisions.oid(repo: repo, spec)
        var best: (name: String, distance: Int)?
        for ref in GitRefs.list(repo: repo, prefixes: tagsOnly ? ["refs/tags/"] : ["refs/"]) {
            guard var tip = ref.commit, GitRefs.isAncestor(repo: repo, target, of: tip) else { continue }
            var distance = 0
            var found = false
            while distance < 100_000 {
                if git_oid_equal(&tip, &target) != 0 {
                    found = true
                    break
                }
                var commit: OpaquePointer?
                guard git_commit_lookup(&commit, repo, &tip) == 0 else { break }
                defer { git_commit_free(commit) }
                guard let parent = git_commit_parent_id(commit, 0) else { break }
                tip = parent.pointee
                distance += 1
            }
            if found, best == nil || distance < best!.distance { best = (ref.short, distance) }
        }
        guard let best else {
            throw GitError.invalidArguments("cannot describe '\(oidFullString(&target))'")
        }
        return best.distance == 0 ? best.name : "\(best.name)~\(best.distance)"
    }
}

#endif
