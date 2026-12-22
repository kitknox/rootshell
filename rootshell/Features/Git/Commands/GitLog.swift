#if !targetEnvironment(macCatalyst)

import Foundation

/// `git log`: shows commit history.
enum GitLog: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git log [<options>] [<revision-range>] [[--] <path>...]\r
        \r
            Show commit logs\r
        \r
        Options:\r
            -<n>, -n <n>, --max-count=<n>  Limit the number of commits\r
            --skip=<n>                Skip commits before starting output\r
            --oneline                 One line per commit\r
            --pretty=<fmt>, --format=<fmt>\r
                                      oneline, short, medium, full, fuller, raw, format:<string>\r
            --date=<fmt>              relative, local, iso, iso-strict, rfc, short, raw, unix, format:<strftime>\r
            --decorate[=short|full|no]  Show ref names\r
            --graph                   Draw the commit graph\r
            --all, --branches, --tags, --remotes\r
                                      Start from these refs\r
            --author=<pat>, --committer=<pat>, --grep=<pat>\r
                                      Filter commits (-i ignores case, --invert-grep)\r
            --since=<date>, --until=<date>\r
            --merges, --no-merges, --first-parent, --reverse\r
            --follow                  Continue past renames of a single file\r
            -S<string>, -G<regex>     Find commits that add or remove text\r
            -p, --stat, --shortstat, --numstat, --name-only, --name-status, --summary\r
                                      Show changes with each commit\r

        """
    }

    private static let options = GitOptions(GitHistoryQuery.optionSpec + GitDiffOptions.optionSpec + [
        "oneline", "pretty=?", "format=", "abbrev-commit", "no-abbrev-commit", "abbrev=?", "no-abbrev",
        "decorate=?", "no-decorate", "date=", "relative-date", "graph", "no-graph", "full-diff", "m", "c",
        "cc", "source", "show-signature", "no-show-signature", "no-notes", "notes=?", "g|walk-reflogs", "L=", "no-mailmap",
        "use-mailmap", "mailmap", "no-expand-tabs", "expand-tabs=?", "no-color", "color=?", "h",
    ], numeric: "max-count")

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["walk-reflogs", "L"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git log --\(unsupported) is not supported in this build")
        }

        var query = GitHistoryQuery()
        var diffFormat = GitDiffOptions()
        var formatter = GitCommitFormatter()
        var decorate: String? = GitDiagnostics.isTerminal ? "short" : nil
        var graph = false
        var showMergeDiffs = false

        for option in parsed.options {
            if try query.consume(option) { continue }
            if try diffFormat.consume(option) { continue }
            switch option.name {
            case "oneline":
                formatter.layout = .oneline
                formatter.abbrevCommit = true
            case "pretty": try formatter.setLayout(option.value, defaultTerminator: true)
            case "format": try formatter.setLayout(option.value, defaultTerminator: true)
            case "abbrev-commit": formatter.abbrevCommit = true
            case "no-abbrev-commit": formatter.abbrevCommit = false
            case "abbrev":
                if let text = option.value, let length = Int(text) { formatter.abbrev = min(max(length, 4), 40) }
            case "no-abbrev": formatter.abbrev = 40
            case "decorate":
                switch option.value ?? "short" {
                case "no": decorate = nil
                case "auto": break
                case "full": decorate = "full"
                default: decorate = "short"
                }
            case "no-decorate": decorate = nil
            case "date": formatter.dateStyle = try GitDate.Style(option.value ?? "default")
            case "relative-date": formatter.dateStyle = .init(mode: .relative)
            case "graph": graph = true
            case "no-graph": graph = false
            case "m", "c", "cc": showMergeDiffs = true
            default: break
            }
        }

        let (revisions, paths) = try GitRevisions.split(repo: repo, workingDirectory: workingDirectory, parsed: parsed)
        let pathspecs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths)
        if query.follow && pathspecs.count != 1 {
            throw GitError.invalidArguments("--follow requires exactly one pathspec")
        }

        var usesDecorations = decorate != nil
        if case .custom(let format, _) = formatter.layout {
            usesDecorations = format.contains("%d") || format.contains("%D")
        }
        if usesDecorations {
            formatter.decorations = GitDecorations(repo: repo)
            formatter.fullDecoration = decorate == "full"
        }

        let showsDiff = !diffFormat.suppressed && !diffFormat.parts.isEmpty
        let diffPathspecs = parsed.has("full-diff") ? [] : pathspecs
        var separatorOnly = false
        if case .custom(_, let terminator) = formatter.layout { separatorOnly = !terminator }
        let compact = formatter.isOneLine || formatter.isCustom

        var out = GitOutput(write: output)
        var lanes = GitGraph()
        var first = true

        try query.walk(repo: repo, revisions: revisions, pathspecs: pathspecs) { commit in
            var lines = formatter.render(commit).components(separatedBy: "\n")

            if showsDiff, showMergeDiffs || query.firstParent || git_commit_parentcount(commit) <= 1 {
                let diffText = try GitOutput.capture(stripStyle: false) { scratch in
                    try writeDiff(repo: repo, commit: commit, format: diffFormat, pathspecs: diffPathspecs,
                                  cols: cols, to: &scratch)
                }
                if !diffText.isEmpty {
                    if !formatter.isOneLine { lines.append("") }
                    lines.append(contentsOf: diffText.components(separatedBy: "\n").dropLast())
                }
            }

            if graph {
                var parents: [String] = []
                for index in 0..<git_commit_parentcount(commit) {
                    guard !query.firstParent || index == 0, let parent = git_commit_parent_id(commit, index) else { continue }
                    parents.append(oidFullString(parent))
                }
                // The blank line between commits belongs to the previous commit's lanes.
                if !first && !compact { out.line(lanes.padding) }
                let rows = lanes.advance(oid: oidFullString(git_commit_id(commit)), parents: parents)
                for (index, line) in lines.enumerated() {
                    out.line((index < rows.count ? rows[index] : lanes.padding) + line)
                }
                for row in rows.dropFirst(lines.count) { out.line(row) }
            } else {
                if !first && (!compact || separatorOnly) { out.line() }
                for (index, line) in lines.enumerated() {
                    if separatorOnly && index == lines.count - 1 {
                        out.raw(line)
                    } else {
                        out.line(line)
                    }
                }
            }
            first = false
            out.flush()
            return !GitDiagnostics.isOutputClosed
        }
        if separatorOnly, !first, GitDiagnostics.isTerminal, !graph { out.line() }
        out.flush()
        return 0
    }

    /// Writes the changes `commit` makes relative to its first parent.
    static func writeDiff(repo: OpaquePointer, commit: OpaquePointer, format: GitDiffOptions,
                          pathspecs: [String], defaults: [GitDiffOptions.Part] = [.patch], cols: UInt16,
                          to out: inout GitOutput) throws {
        var tree: OpaquePointer?
        try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
        defer { git_tree_free(tree) }
        var parentTree: OpaquePointer?
        defer { git_tree_free(parentTree) }
        if git_commit_parentcount(commit) > 0 {
            var parent: OpaquePointer?
            try lg2Check(git_commit_parent(&parent, commit, 0), "failed to read parent")
            defer { git_commit_free(parent) }
            try lg2Check(git_commit_tree(&parentTree, parent), "failed to read parent")
        }
        var diff: OpaquePointer?
        defer { git_diff_free(diff) }
        try format.withOptions(pathspecs: pathspecs) { options in
            try lg2Check(git_diff_tree_to_tree(&diff, repo, parentTree, tree, options), "failed to diff commit")
        }
        guard let diff else { return }
        try format.findSimilar(diff)
        format.write(diff: diff, defaults: defaults, cols: cols, to: &out)
    }

    /// Kept for callers that predate `GitDate`.
    static func relativeTime(from epochTime: git_time_t) -> String {
        GitDate.relative(epochTime)
    }
}

/// Lane bookkeeping for `git log --graph`.
struct GitGraph {
    /// The commit each lane is waiting for.
    private var columns: [String] = []

    /// Prefix for lines that sit beside the lanes without changing them.
    var padding: String {
        columns.map { _ in "| " }.joined()
    }

    /// Places a commit and returns the graph rows to print: the commit row,
    /// then any rows that fork or join lanes. Rows already end in a space.
    mutating func advance(oid: String, parents: [String]) -> [String] {
        var lane = columns.firstIndex(of: oid)
        if lane == nil {
            columns.append(oid)
            lane = columns.count - 1
        }
        guard let lane else { return [] }
        let before = columns.count

        var rows: [String] = []
        var commitRow = ""
        for index in columns.indices {
            commitRow += index == lane ? "* " : "| "
        }

        var transitions: [String] = []
        if parents.isEmpty {
            columns.remove(at: lane)
            if lane < columns.count {
                // Lanes to the right slide into the gap.
                var row = String(repeating: "| ", count: lane) + " "
                row += String(repeating: "/ ", count: columns.count - lane)
                transitions.append(row)
            }
        } else {
            columns[lane] = parents[0]
            let extra = parents.dropFirst().filter { !columns.contains($0) }
            if !extra.isEmpty {
                var row = String(repeating: "| ", count: lane) + "|"
                row += String(repeating: "\\ ", count: extra.count + (before - lane - 1))
                transitions.append(row)
                columns.insert(contentsOf: extra, at: lane + 1)
            }
            // A lane that now waits for a commit another lane already wants joins it.
            while let duplicate = columns.indices.first(where: { index in
                columns[..<index].contains(columns[index])
            }), let target = columns.firstIndex(of: columns[duplicate]) {
                var row = String(repeating: "| ", count: target) + "|"
                row += String(repeating: "_|", count: duplicate - target - 1) + "/ "
                row += String(repeating: "/ ", count: columns.count - duplicate - 1)
                transitions.append(row)
                columns.remove(at: duplicate)
            }
        }

        let width = 2 * max(before, columns.count, 1)
        func padded(_ row: String) -> String {
            row.count >= width ? row : row + String(repeating: " ", count: width - row.count)
        }
        rows.append(padded(commitRow))
        rows.append(contentsOf: transitions.map(padded))
        return rows
    }
}

#endif
