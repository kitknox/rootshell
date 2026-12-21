#if !targetEnvironment(macCatalyst)

import Foundation

/// `git rev-list`: list commit objects in reverse chronological order.
enum GitRevList: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git rev-list [<options>] <commit>... [--] [<path>...]\r
        \r
            Lists commit objects in reverse chronological order\r
        \r
        Options:\r
            -n <n>, --max-count=<n>, --skip=<n>\r
            --count                Print the number of commits instead\r
            --left-right           With --count on A...B, count each side\r
            --parents              Print each commit's parents after it\r
            --all, --branches, --tags, --remotes\r
            --author, --grep, --since, --until, --merges, --no-merges,\r
            --first-parent, --reverse\r
                                   Commit limiting, as in git log\r
            --oneline, --format=<format>, --abbrev-commit\r

        """
    }

    private static let options = GitOptions(GitHistoryQuery.optionSpec + [
        "count", "parents", "children", "timestamp", "quiet", "oneline", "pretty=?", "format=", "abbrev-commit",
        "abbrev=?", "objects", "objects-edge", "header", "date=", "no-commit-header", "stdin", "use-bitmap-index",
        "in-commit-order", "symmetric-difference",
    ], numeric: "max-count")

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["objects", "objects-edge", "stdin"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git rev-list --\(unsupported) is not supported in this build")
        }
        var query = GitHistoryQuery()
        var formatter = GitCommitFormatter()
        var formatted = false
        for option in parsed.options {
            if try query.consume(option) { continue }
            switch option.name {
            case "oneline":
                formatter.layout = .oneline
                formatter.abbrevCommit = true
                formatted = true
            case "pretty", "format":
                try formatter.setLayout(option.value, defaultTerminator: true)
                formatted = true
            case "abbrev-commit": formatter.abbrevCommit = true
            case "abbrev":
                if let text = option.value, let length = Int(text) { formatter.abbrev = min(max(length, 4), 40) }
            case "date": formatter.dateStyle = try GitDate.Style(option.value ?? "default")
            default: break
            }
        }

        let (revisions, paths) = try GitRevisions.split(repo: repo, workingDirectory: workingDirectory, parsed: parsed)
        guard !revisions.isEmpty || query.all || query.branches || query.tags || query.remotes else {
            throw GitError.usage("")
        }
        let pathspecs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths)

        // --left-right --count A...B counts each side of the fork.
        if parsed.has("count"), parsed.has("left-right"), revisions.count == 1,
           let range = GitRevisions.range(revisions[0]), range.symmetric {
            var left = try GitRevisions.oid(repo: repo, range.from)
            var right = try GitRevisions.oid(repo: repo, range.to)
            var ahead = 0
            var behind = 0
            try lg2Check(git_graph_ahead_behind(&ahead, &behind, repo, &left, &right), "failed to count commits")
            output("\(ahead)\t\(behind)\r\n")
            return 0
        }

        var out = GitOutput(write: output)
        var count = 0
        let quiet = parsed.has("quiet")
        try query.walk(repo: repo, revisions: revisions, pathspecs: pathspecs) { commit in
            count += 1
            guard !parsed.has("count"), !quiet else { return true }
            let oid = git_commit_id(commit)!
            if formatted {
                if !formatter.isOneLine { out.line("commit \(oidFullString(oid))") }
                out.line(formatter.render(commit).replacingOccurrences(of: "\n", with: "\r\n"))
            } else {
                var line = formatter.abbrevCommit ? oidShortString(oid, length: formatter.abbrev) : oidFullString(oid)
                if parsed.has("timestamp") { line = "\(git_commit_time(commit)) " + line }
                if parsed.has("parents") {
                    for index in 0..<git_commit_parentcount(commit) {
                        if let parent = git_commit_parent_id(commit, index) { line += " " + oidFullString(parent) }
                    }
                }
                out.line(line)
            }
            out.flush()
            return !GitDiagnostics.isOutputClosed
        }
        if parsed.has("count") { out.line("\(count)") }
        out.flush()
        return 0
    }
}

#endif
