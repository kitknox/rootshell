#if !targetEnvironment(macCatalyst)

import Foundation

/// `git for-each-ref`: output information on each ref.
enum GitForEachRef: GitSubcommand {
    static var helpText: String {
        """
        usage: git for-each-ref [<options>] [<pattern>...]\r
        \r
            Output information on each ref\r
        \r
        Options:\r
            --format=<format>    Fields to show, e.g. '%(refname:short) %(objectname:short)'\r
            --sort=<key>         Sort by a field (prefix with - to reverse)\r
            --count=<n>          Show only <n> matched refs\r
            --points-at <object>, --contains <commit>, --no-contains <commit>\r
            --merged [<commit>], --no-merged [<commit>]\r
            -s, --shell, -p, --perl, --python, --tcl\r
                                 Quote fields as string literals for that language\r

        """
    }

    private static let options = GitOptions([
        "format=", "sort=", "count=", "points-at=", "contains=?", "no-contains=?", "merged=?",
        "no-merged=?", "ignore-case", "exclude=", "s|shell", "p|perl", "python", "tcl",
        "color=?", "no-color", "omit-empty", "stdin",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(GitOptions.attachingValues(
            args, to: ["--merged", "--no-merged", "--contains", "--no-contains"]))
        let count = try parsed.int("count")
        if let count, count < 0 {
            throw GitError.invalidArguments("invalid --count argument: `\(count)'")
        }

        let quoting = GitQuoting.allCases.filter { parsed.has($0.rawValue) }
        guard quoting.count <= 1 else { throw GitError.usage("more than one quoting style?") }

        var refs = GitRefs.list(repo: repo)
        let patterns = parsed.positional + parsed.paths
        refs = refs.filter { GitRefs.matches($0, patterns: patterns, short: false) }
        let excluded = parsed.values("exclude")
        if !excluded.isEmpty {
            refs = refs.filter { !GitRefs.matches($0, patterns: excluded, short: false) }
        }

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
        if let pointsAt = parsed.value("points-at") {
            var target = try GitRevisions.oid(repo: repo, pointsAt)
            refs = refs.filter { ref in
                var direct = ref.oid
                var peeled = ref.commit ?? ref.oid
                return git_oid_equal(&direct, &target) != 0 || git_oid_equal(&peeled, &target) != 0
            }
        }
        try GitRefs.sort(&refs, keys: parsed.values("sort"), repo: repo)
        if let count, count > 0 { refs = Array(refs.prefix(count)) }

        let format = parsed.value("format") ?? "%(objectname) %(objecttype)\t%(refname)"
        let head = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false).name.map { "refs/heads/\($0)" }
        var out = GitOutput(write: output)
        for ref in refs {
            let line = GitRefs.format(format, ref: ref, repo: repo, head: head, quoting: quoting.first)
            if line.isEmpty && parsed.has("omit-empty") { continue }
            out.line(line)
        }
        out.flush()
        return 0
    }
}

#endif
