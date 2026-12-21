#if !targetEnvironment(macCatalyst)

import Foundation

/// `git shortlog`: summarize `git log` output by author.
enum GitShortlog: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git shortlog [<options>] [<revision-range>] [[--] <path>...]\r
        \r
            Summarize 'git log' output\r
        \r
        Options:\r
            -s, --summary        Show only the commit count per author\r
            -n, --numbered       Sort by number of commits\r
            -e, --email          Show author email addresses\r
            -c, --committer      Group by committer instead of author\r

        """
    }

    private static let options = GitOptions(GitHistoryQuery.optionSpec.filter { !$0.hasPrefix("n|") } + [
        "s|summary", "n|numbered", "e|email", "c|committer", "w=?", "group=", "format=", "max-count=",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        var query = GitHistoryQuery()
        for option in parsed.options { _ = try query.consume(option) }
        let (revisions, paths) = try GitRevisions.split(repo: repo, workingDirectory: workingDirectory, parsed: parsed)
        let pathspecs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths)

        var groups: [String: [String]] = [:]
        try query.walk(repo: repo, revisions: revisions, pathspecs: pathspecs) { commit in
            let signature = parsed.has("committer") ? git_commit_committer(commit) : git_commit_author(commit)
            var name = signature?.pointee.name.map { String(cString: $0) } ?? ""
            if parsed.has("email") { name += " <\(signature?.pointee.email.map { String(cString: $0) } ?? "")>" }
            let subject = GitCommitFormatter.split(message: git_commit_message(commit).map { String(cString: $0) } ?? "").subject
            groups[name, default: []].append(subject)
            return true
        }

        var names = groups.keys.sorted { $0.compare($1, options: .caseInsensitive) == .orderedAscending }
        if parsed.has("numbered") {
            names.sort { (groups[$0]?.count ?? 0, $1) > (groups[$1]?.count ?? 0, $0) }
        }
        var out = GitOutput(write: output)
        for name in names {
            let subjects = groups[name] ?? []
            if parsed.has("summary") {
                let count = String(subjects.count)
                out.line(String(repeating: " ", count: max(6 - count.count, 0)) + count + "\t" + name)
            } else {
                out.line("\(name) (\(subjects.count)):")
                // Oldest first, as git lists them.
                for subject in subjects.reversed() { out.line("      \(subject)") }
                out.line()
            }
        }
        out.flush()
        return 0
    }
}

#endif
