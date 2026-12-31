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
        if limit == 0 { return 1 }
        let showNames = !parsed.has("h")
        let showNumbers = parsed.has("line-number")
        let onlyMatching = parsed.has("only-matching")
        let invert = parsed.has("invert-match")
        let quiet = parsed.has("quiet")
        let listMissing = parsed.has("files-without-match")
        // These need one match per file, however many there are.
        let namesOnly = quiet || listMissing || parsed.has("files-with-matches")
        let counting = parsed.has("count") && !namesOnly
        var out = GitOutput(write: output)
        var anyMatch = false
        var readFailed = false
        let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""

        func ranges(in text: String) -> [Range<String.Index>] {
            regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
        }

        func isStopped() -> Bool {
            GitDiagnostics.isOutputClosed || ios_sessionCancelRequested()
        }

        func isDone() -> Bool {
            isStopped() || (quiet && anyMatch)
        }

        /// Searches one file. `label` is how the file is named in output.
        /// Returns false when it could not be read to the end.
        @discardableResult
        func search(label: String, source: @escaping GitGrepLines.Source) -> Bool {
            var lines = GitGrepLines(source: source)
            let binary = !parsed.has("text") && lines.isBinary()
            var scan = GitGrepScan(limit: limit)
            if namesOnly || (binary && !counting) {
                scan.limit = 1
            } else if !counting {
                scan.before = before
                scan.after = after
            }
            let printsLines = !namesOnly && !counting && !binary
            let hits = scan.run(&lines, matches: { text in
                (regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil) != invert
            }, emit: { event in
                guard printsLines else { return }
                guard case .line(let number, let text, let isHit) = event else {
                    out.line(GitStyle.fg(GitStyle.cyan, "--"))
                    return
                }
                let separator = GitStyle.fg(GitStyle.cyan, isHit ? ":" : "-")
                var line = showNames ? GitStyle.fg(GitStyle.accent, label) + separator : ""
                if showNumbers { line += GitStyle.fg(GitStyle.success, "\(number)") + separator }
                if onlyMatching, isHit, !invert {
                    for range in ranges(in: text) {
                        out.line(line + GitStyle.boldFg(GitStyle.error, String(text[range])))
                    }
                } else if isHit, !invert {
                    // Highlight what matched, as git does on a terminal.
                    var painted = ""
                    var cursor = text.startIndex
                    for range in ranges(in: text) where !range.isEmpty {
                        painted += text[cursor..<range.lowerBound] + GitStyle.boldFg(GitStyle.error, String(text[range]))
                        cursor = range.upperBound
                    }
                    out.line(line + painted + text[cursor...])
                } else {
                    out.line(line + text)
                }
                out.flushIfLarge()
            })
            if listMissing {
                // A file that could not be read is not known to lack a match.
                if hits == 0, !lines.failed {
                    if !quiet { out.line(GitStyle.fg(GitStyle.accent, label)) }
                    anyMatch = true
                }
                return !lines.failed
            }
            guard hits > 0 else { return !lines.failed }
            anyMatch = true
            if quiet { return !lines.failed }
            if namesOnly {
                out.raw(GitStyle.fg(GitStyle.accent, label) + (parsed.has("null") ? "\0" : "\r\n"))
            } else if counting {
                // Part of a count is a wrong answer.
                if !lines.failed {
                    out.line(GitStyle.fg(GitStyle.accent, label) + GitStyle.fg(GitStyle.cyan, ":") + "\(hits)")
                }
            } else if binary {
                out.line("Binary file \(label) matches")
            } else {
                out.flush()
            }
            return !lines.failed
        }

        func searchFile(atPath path: String, label: String) {
            // Nonblocking, so a FIFO in a tracked file's place cannot hang the open.
            let descriptor = open(path, O_RDONLY | O_NONBLOCK)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
            var failure: Int32 = 0
            let source = GitGrepLines.fileSource(size: Int(info.st_size), isStopped: isStopped) { buffer in
                let count = read(descriptor, buffer.baseAddress, buffer.count)
                if count < 0 { failure = errno }
                return count
            }
            if !search(label: label, source: source), !isStopped() {
                readFailed = true
                out.flush()
                GitDiagnostics.write(GitStyle.fg(GitStyle.errorColor, "error: ")
                                     + "failed to read '\(label)': \(String(cString: strerror(failure)))\r\n", fallback: output)
            }
        }

        func searchBlob(_ id: UnsafePointer<git_oid>?, label: String) {
            var blob: OpaquePointer?
            guard git_blob_lookup(&blob, repo, id) == 0 else { return }
            defer { git_blob_free(blob) }
            var rest = UnsafeRawBufferPointer(start: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob)))
            search(label: label) { buffer in
                if isStopped() { return -1 }
                let count = min(buffer.count, rest.count)
                buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: rest.prefix(count)))
                rest = UnsafeRawBufferPointer(rebasing: rest.dropFirst(count))
                return count
            }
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
                if isDone() { break }
                let label = GitPathspec.display(path, prefix: prefix)
                if parsed.has("cached"), let entry = git_index_get_bypath(index, path, 0) {
                    var oid = entry.pointee.id
                    searchBlob(&oid, label: label)
                } else {
                    searchFile(atPath: workdir + path, label: label)
                }
            }
        } else {
            for revision in revisions {
                if isDone() { break }
                let tree = try GitRevisions.tree(repo: repo, revision)
                defer { git_tree_free(tree) }
                func walk(_ tree: OpaquePointer, base: String) {
                    for position in 0..<git_tree_entrycount(tree) {
                        if isDone() { return }
                        guard let entry = git_tree_entry_byindex(tree, position) else { continue }
                        let path = base + String(cString: git_tree_entry_name(entry))
                        if git_tree_entry_type(entry) == GIT_OBJECT_TREE {
                            var subtree: OpaquePointer?
                            if git_tree_lookup(&subtree, repo, git_tree_entry_id(entry)) == 0, let subtree {
                                walk(subtree, base: path + "/")
                                git_tree_free(subtree)
                            }
                        } else if git_tree_entry_type(entry) == GIT_OBJECT_BLOB, selected(path) {
                            searchBlob(git_tree_entry_id(entry),
                                       label: "\(revision):\(GitPathspec.display(path, prefix: prefix))")
                        }
                    }
                }
                walk(tree, base: "")
            }
        }
        out.flush()
        if ios_sessionCancelRequested() { return 130 }
        // An unread file leaves the answer unknown, unless -q already has it.
        if readFailed, !(quiet && anyMatch) { return 128 }
        return anyMatch ? 0 : 1
    }
}

#endif
