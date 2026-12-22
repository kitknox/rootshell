#if !targetEnvironment(macCatalyst)

import Foundation

/// `git grep`: print lines matching a pattern in tracked files.
enum GitGrep: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git grep [<options>] [-e] <pattern> [<rev>...] [[--] <path>...]\r
        \r
            Print lines matching a pattern\r
        \r
        Options:\r
            -i                   Ignore case\r
            -n                   Show line numbers\r
            -w                   Match whole words\r
            -v                   Select non-matching lines\r
            -F, -E, -P           Fixed strings, or extended / Perl regular expressions\r
            -l, -L               Show only names of files with / without matches\r
            -c                   Show the number of matches per file\r
            -h, -H               Hide or show file names\r
            -o                   Show only the matching part of a line\r
            -q                   Exit with status 0 when there is a match, print nothing\r
            --cached             Search the index instead of the working tree\r
            --untracked          Search untracked files as well\r
            -A, -B, -C <n>       Show context lines\r
            -m, --max-count <n>  Stop after <n> matches per file\r

        """
    }

    private static let options = GitOptions([
        "i|ignore-case", "n|line-number", "w|word-regexp", "v|invert-match", "F|fixed-strings",
        "E|extended-regexp", "G|basic-regexp", "P|perl-regexp", "l|name-only|files-with-matches",
        "L|files-without-match", "c|count", "h", "H", "o|only-matching", "q|quiet", "cached", "untracked",
        "no-index", "e=", "A|after-context=", "B|before-context=", "C|context=", "m|max-count=", "I", "a|text",
        "z|null", "heading", "break", "column", "full-name", "color=?", "no-color", "recurse-submodules",
        "threads=", "no-exclude-standard", "exclude-standard", "max-depth=", "r|recursive",
    ], numeric: "context")

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        var words = parsed.positional
        var patterns = parsed.values("e")
        if patterns.isEmpty {
            guard !words.isEmpty else { throw GitError.invalidArguments("no pattern given") }
            patterns = [words.removeFirst()]
        }

        // Remaining words are revisions until one isn't; the rest are paths.
        var revisions: [String] = []
        var paths = parsed.paths
        for word in words {
            if paths.isEmpty, GitRevisions.isRevision(repo: repo, word),
               !FileManager.default.fileExists(atPath: ((workingDirectory ?? "") as NSString).appendingPathComponent(word)) {
                revisions.append(word)
            } else {
                paths.append(word)
            }
        }

        var body = patterns.map { parsed.has("fixed-strings") ? NSRegularExpression.escapedPattern(for: $0) : $0 }
            .joined(separator: "|")
        if parsed.has("word-regexp") { body = "\\b(?:\(body))\\b" }
        guard let regex = try? NSRegularExpression(pattern: body, options: parsed.has("ignore-case") ? [.caseInsensitive] : []) else {
            throw GitError.invalidArguments("command line, '\(patterns[0])': invalid regular expression")
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }
        let prefix = parsed.has("full-name") ? [] : GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        let scope = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        var specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths, index: index)
        if specs.isEmpty, !scope.isEmpty { specs = [scope.joined(separator: "/") + "/*"] }
        var compiled: OpaquePointer?
        defer { git_pathspec_free(compiled) }
        if !specs.isEmpty {
            try GitPathspec.withStrArray(specs) { array in
                try lg2Check(git_pathspec_new(&compiled, array), "invalid pathspec")
            }
        }
        func selected(_ path: String) -> Bool {
            compiled.map { git_pathspec_matches_path($0, 0, path) != 0 } ?? true
        }

        let before = max(try parsed.int("before-context") ?? parsed.int("context") ?? 0, 0)
        let after = max(try parsed.int("after-context") ?? parsed.int("context") ?? 0, 0)
        let limit = try parsed.int("max-count").flatMap { $0 < 0 ? nil : $0 } ?? Int.max
        let showNames = !parsed.has("h")
        let invert = parsed.has("invert-match")
        var out = GitOutput(write: output)
        var anyMatch = false
        let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""

        /// Searches one file's bytes. `label` is how the file is named in output.
        func search(_ data: Data, label: String) {
            // Like git, treat a file with a NUL in its first block as binary.
            let binary = !parsed.has("text") && data.prefix(8000).contains(0)
            // Split on the line feed byte so CRLF files still have lines.
            let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            var hits: [Int] = []
            for (number, line) in lines.enumerated() where number < lines.count - 1 || !line.isEmpty {
                let text = line
                let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                if found != invert {
                    hits.append(number)
                    if hits.count >= limit { break }
                }
            }
            if parsed.has("files-without-match") {
                if hits.isEmpty {
                    out.line(GitStyle.fg(GitStyle.accent, label))
                    anyMatch = true
                }
                return
            }
            guard !hits.isEmpty else { return }
            anyMatch = true
            if parsed.has("quiet") { return }
            if parsed.has("files-with-matches") {
                out.raw(GitStyle.fg(GitStyle.accent, label) + (parsed.has("null") ? "\0" : "\r\n"))
                return
            }
            if parsed.has("count") {
                out.line(GitStyle.fg(GitStyle.accent, label) + GitStyle.fg(GitStyle.cyan, ":") + "\(hits.count)")
                return
            }
            if binary {
                out.line("Binary file \(label) matches")
                return
            }
            let hitSet = Set(hits)
            var printed = -1
            for hit in hits {
                let start = max(hit - before, printed + 1, 0)
                let end = hit + min(after, lines.count - 1 - hit)
                if (before > 0 || after > 0), printed >= 0, start > printed + 1 { out.line(GitStyle.fg(GitStyle.cyan, "--")) }
                guard start <= end else { continue }
                for number in start...end {
                    let isHit = hitSet.contains(number)
                    let separator = GitStyle.fg(GitStyle.cyan, isHit ? ":" : "-")
                    var line = showNames ? GitStyle.fg(GitStyle.accent, label) + separator : ""
                    if parsed.has("line-number") { line += GitStyle.fg(GitStyle.success, "\(number + 1)") + separator }
                    let text = String(lines[number])
                    if parsed.has("only-matching"), isHit, !invert {
                        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                            guard let range = Range(match.range, in: text) else { continue }
                            out.line(line + GitStyle.boldFg(GitStyle.error, String(text[range])))
                        }
                    } else if isHit, !invert {
                        // Highlight what matched, as git does on a terminal.
                        var painted = ""
                        var cursor = text.startIndex
                        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                            guard let range = Range(match.range, in: text), !range.isEmpty else { continue }
                            painted += text[cursor..<range.lowerBound] + GitStyle.boldFg(GitStyle.error, String(text[range]))
                            cursor = range.upperBound
                        }
                        out.line(line + painted + text[cursor...])
                    } else {
                        out.line(line + text)
                    }
                    printed = number
                }
            }
            out.flush()
        }

        if revisions.isEmpty {
            var candidates: [String] = []
            for position in 0..<git_index_entrycount(index) {
                guard let entry = git_index_get_byindex(index, position), git_index_entry_stage(entry) <= 1,
                      let raw = entry.pointee.path else { continue }
                let path = String(cString: raw)
                if selected(path), candidates.last != path { candidates.append(path) }
            }
            if parsed.has("untracked") {
                let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: workingDirectory,
                                                           query: .init(untracked: .all))
                candidates += status.untracked.filter(selected)
                candidates.sort()
            }
            for path in candidates {
                if GitDiagnostics.isOutputClosed { break }
                var data: Data?
                if parsed.has("cached"), let entry = git_index_get_bypath(index, path, 0) {
                    var blob: OpaquePointer?
                    var oid = entry.pointee.id
                    if git_blob_lookup(&blob, repo, &oid) == 0 {
                        data = Data(bytes: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob)))
                        git_blob_free(blob)
                    }
                } else {
                    data = FileManager.default.contents(atPath: workdir + path)
                }
                if let data { search(data, label: GitPathspec.display(path, prefix: prefix)) }
            }
        } else {
            for revision in revisions {
                let tree = try GitRevisions.tree(repo: repo, revision)
                defer { git_tree_free(tree) }
                func walk(_ tree: OpaquePointer, base: String) {
                    for position in 0..<git_tree_entrycount(tree) {
                        guard let entry = git_tree_entry_byindex(tree, position), !GitDiagnostics.isOutputClosed else { continue }
                        let path = base + String(cString: git_tree_entry_name(entry))
                        if git_tree_entry_type(entry) == GIT_OBJECT_TREE {
                            var subtree: OpaquePointer?
                            if git_tree_lookup(&subtree, repo, git_tree_entry_id(entry)) == 0, let subtree {
                                walk(subtree, base: path + "/")
                                git_tree_free(subtree)
                            }
                        } else if git_tree_entry_type(entry) == GIT_OBJECT_BLOB, selected(path) {
                            var blob: OpaquePointer?
                            guard git_blob_lookup(&blob, repo, git_tree_entry_id(entry)) == 0 else { continue }
                            let data = Data(bytes: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob)))
                            git_blob_free(blob)
                            search(data, label: "\(revision):\(GitPathspec.display(path, prefix: prefix))")
                        }
                    }
                }
                walk(tree, base: "")
            }
        }
        out.flush()
        return anyMatch ? 0 : 1
    }
}

#endif
