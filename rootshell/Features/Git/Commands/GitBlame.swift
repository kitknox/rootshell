#if !targetEnvironment(macCatalyst)

import Foundation

/// `git blame`: show what revision and author last modified each line.
enum GitBlame: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git blame [<options>] [<rev>] [--] <file>\r
        \r
            Show what revision and author last modified each line of a file\r
        \r
        Options:\r
            -L <start>,<end>     Annotate only the given line range (may repeat)\r
            -s                   Suppress author name and date\r
            -e, --show-email     Show author email instead of name\r
            -l                   Show the full commit hash\r
            -t                   Show raw timestamps\r
            -f, --show-name      Show the original file name\r
            -n, --show-number    Show the original line number\r
            -w                   Ignore whitespace changes\r
            -M, -C               Detect moved or copied lines\r
            -p, --porcelain      Machine-readable output\r
            --line-porcelain     Porcelain output with full details on every line\r
            --date=<format>      Date format, as in git log\r

        """
    }

    private static let options = GitOptions([
        "L=", "s", "e|show-email", "l", "t", "f|show-name", "n|show-number", "w", "M=?", "C=?", "p|porcelain",
        "line-porcelain", "date=", "abbrev=?", "root", "b", "c", "incremental", "first-parent", "reverse",
        "color-lines", "color-by-age", "minimal", "progress", "no-progress", "show-stats", "score-debug",
        "ignore-rev=", "ignore-revs-file=", "contents=", "S=",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["incremental", "reverse", "contents"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git blame --\(unsupported) is not supported in this build")
        }

        // `blame <rev> <file>`, `blame <file>`, or either with `--`.
        var revision: String?
        var operand: String?
        let words = parsed.positional + parsed.paths
        if parsed.hasSeparator {
            revision = parsed.positional.first
            operand = parsed.paths.first
        } else if words.count >= 2 {
            revision = words[0]
            operand = words[1]
        } else {
            operand = words.first
        }
        guard let operand else { throw GitError.usage("") }
        let path = try GitPathspec.literal(repo: repo, workingDirectory: workingDirectory, path: operand)

        var blameOptions = git_blame_options()
        git_blame_options_init(&blameOptions, UInt32(GIT_BLAME_OPTIONS_VERSION))
        if parsed.has("M") { blameOptions.flags |= GIT_BLAME_TRACK_COPIES_SAME_FILE.rawValue }
        if parsed.has("C") { blameOptions.flags |= GIT_BLAME_TRACK_COPIES_SAME_COMMIT_MOVES.rawValue }
        if parsed.has("w") { blameOptions.flags |= GIT_BLAME_IGNORE_WHITESPACE.rawValue }
        if parsed.has("first-parent") { blameOptions.flags |= GIT_BLAME_FIRST_PARENT.rawValue }
        let commit = try revision.map { try GitRevisions.commit(repo: repo, $0) } ?? GitRevisions.headCommit(repo: repo)
        defer { git_commit_free(commit) }
        guard let commit else { throw GitError.invalidArguments("no such ref: HEAD") }
        blameOptions.newest_commit = git_commit_id(commit).pointee

        var committed: OpaquePointer?
        guard git_blame_file(&committed, repo, path, &blameOptions) == 0, let committed else {
            throw GitError.invalidArguments("no such path '\(path)' in \(revision ?? "HEAD")")
        }
        defer { git_blame_free(committed) }

        // The text to annotate: the working file, or the blob at <rev>.
        var contents = Data()
        var blame = committed
        var buffered: OpaquePointer?
        defer { git_blame_free(buffered) }
        if revision == nil, let workdir = git_repository_workdir(repo).map({ String(cString: $0) }),
           let data = FileManager.default.contents(atPath: workdir + path) {
            contents = data
            // Lines not in HEAD yet come back with a zero commit id.
            let result = data.withUnsafeBytes { bytes in
                git_blame_buffer(&buffered, committed, bytes.bindMemory(to: CChar.self).baseAddress, bytes.count)
            }
            if result == 0, let buffered { blame = buffered }
        } else {
            var tree: OpaquePointer?
            try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
            defer { git_tree_free(tree) }
            var entry: OpaquePointer?
            try lg2Check(git_tree_entry_bypath(&entry, tree, path), "no such path '\(path)'")
            defer { git_tree_entry_free(entry) }
            var blob: OpaquePointer?
            try lg2Check(git_blob_lookup(&blob, repo, git_tree_entry_id(entry)), "failed to read file")
            defer { git_blob_free(blob) }
            contents = Data(bytes: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob)))
        }
        var lines = contents.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if lines.last == "" { lines.removeLast() }

        // -L ranges: "10,20", "10,+5", "10,-5", "10".
        var wanted: [ClosedRange<Int>] = []
        for spec in parsed.values("L") {
            let parts = spec.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let start = Int(parts[0]), start > 0, start < Int.max / 2 else {
                throw GitError.invalidArguments("-L argument '\(spec)' is not a line range")
            }
            var end = lines.count
            if parts.count > 1, !parts[1].isEmpty {
                // Counts are bounded by the file, so the arithmetic cannot overflow.
                func bounded(_ text: Substring) -> Int? { Int(text).map { min(max($0, 1), lines.count + 1) } }
                if parts[1].hasPrefix("+"), let extra = bounded(parts[1].dropFirst()) { end = start + extra - 1 }
                else if parts[1].hasPrefix("-"), let extra = bounded(parts[1].dropFirst()) { end = start; wanted.append(max(start - extra + 1, 1)...start); continue }
                else if let value = Int(parts[1]) { end = value }
            }
            guard start <= lines.count else {
                throw GitError.invalidArguments("file \(operand) has only \(lines.count) lines")
            }
            wanted.append(start...max(min(end, lines.count), start))
        }

        struct Row {
            var number: Int
            var hunk: git_blame_hunk
            var text: String
        }
        var rows: [Row] = []
        for (offset, text) in lines.enumerated() {
            let number = offset + 1
            if !wanted.isEmpty, !wanted.contains(where: { $0.contains(number) }) { continue }
            guard let hunk = git_blame_get_hunk_byline(blame, number)?.pointee else { continue }
            rows.append(Row(number: number, hunk: hunk, text: text))
        }

        var out = GitOutput(write: output)
        let now = git_time(time: git_time_t(time(nil)),
                           offset: Int32(TimeZone.current.secondsFromGMT() / 60), sign: 0)
        func isUncommitted(_ hunk: git_blame_hunk) -> Bool {
            var oid = hunk.final_commit_id
            return git_oid_is_zero(&oid) != 0
        }
        func person(_ signature: UnsafeMutablePointer<git_signature>?, uncommitted: Bool) -> (name: String, mail: String, when: git_time) {
            if uncommitted { return ("Not Committed Yet", "not.committed.yet", now) }
            guard let signature = signature?.pointee else { return ("", "", git_time()) }
            return (signature.name.map { String(cString: $0) } ?? "", signature.email.map { String(cString: $0) } ?? "", signature.when)
        }
        func zone(_ when: git_time) -> String {
            String(format: "%@%02d%02d", when.offset < 0 ? "-" : "+", abs(when.offset) / 60, abs(when.offset) % 60)
        }

        if parsed.has("porcelain") || parsed.has("line-porcelain") {
            var described: Set<String> = []
            var previous: (commit: String, line: Int)?
            for (position, row) in rows.enumerated() {
                var oid = row.hunk.final_commit_id
                let hex = oidFullString(&oid)
                let original = row.hunk.orig_start_line_number + (row.number - row.hunk.final_start_line_number)
                // The first line of a run carries the run's length.
                var header = "\(hex) \(original) \(row.number)"
                if previous?.commit != hex || previous?.line != row.number - 1 {
                    var length = 1
                    while position + length < rows.count {
                        var next = rows[position + length].hunk.final_commit_id
                        guard oidFullString(&next) == hex, rows[position + length].number == row.number + length else { break }
                        length += 1
                    }
                    header += " \(length)"
                }
                out.line(header)
                if parsed.has("line-porcelain") || described.insert(hex).inserted {
                    let uncommitted = isUncommitted(row.hunk)
                    let author = person(row.hunk.final_signature, uncommitted: uncommitted)
                    let committer = person(row.hunk.final_committer, uncommitted: uncommitted)
                    out.line("author \(author.name)")
                    out.line("author-mail <\(author.mail)>")
                    out.line("author-time \(author.when.time)")
                    out.line("author-tz \(zone(author.when))")
                    out.line("committer \(committer.name)")
                    out.line("committer-mail <\(committer.mail)>")
                    out.line("committer-time \(committer.when.time)")
                    out.line("committer-tz \(zone(committer.when))")
                    out.line("summary \(uncommitted ? "Version of \(path) from \(path)" : (row.hunk.summary.map { String(cString: $0) } ?? ""))")
                    if row.hunk.boundary != 0 { out.line("boundary") }
                    out.line("filename \(row.hunk.orig_path.map { String(cString: $0) } ?? path)")
                }
                out.line("\t" + row.text)
                previous = (hex, row.number)
                if GitDiagnostics.isOutputClosed { break }
            }
            out.flush()
            return 0
        }

        let long = parsed.has("l")
        let hashLength = long ? 40 : min(max(Int(parsed.value("abbrev") ?? "") ?? 7, 4), 39) + 1
        let dateStyle = try parsed.value("date").map { try GitDate.Style($0) } ?? GitDate.Style(mode: .iso)
        let showName = parsed.has("show-name") || rows.contains { row in
            row.hunk.orig_path.map { String(cString: $0) != path } ?? false
        }
        let authors = rows.map { row -> String in
            let who = person(row.hunk.final_signature, uncommitted: isUncommitted(row.hunk))
            return parsed.has("show-email") ? "<\(who.mail)>" : who.name
        }
        let authorWidth = authors.map(\.count).max() ?? 0
        let numberWidth = String(rows.last?.number ?? 1).count
        let nameWidth = rows.compactMap { $0.hunk.orig_path.map { String(cString: $0).count } }.max() ?? path.count

        for (row, author) in zip(rows, authors) {
            var oid = row.hunk.final_commit_id
            // A boundary commit is marked with a caret that takes one column.
            let boundary = row.hunk.boundary != 0 && !parsed.has("root")
            var line = boundary ? "^" + oidShortString(&oid, length: hashLength - 1) : oidShortString(&oid, length: hashLength)
            if showName {
                let name = row.hunk.orig_path.map { String(cString: $0) } ?? path
                line += " " + name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            }
            if parsed.has("show-number") {
                line += " \(row.hunk.orig_start_line_number + (row.number - row.hunk.final_start_line_number))"
            }
            let number = String(repeating: " ", count: numberWidth - String(row.number).count) + String(row.number)
            if parsed.has("s") {
                line += " \(number)) "
            } else {
                let who = person(row.hunk.final_signature, uncommitted: isUncommitted(row.hunk))
                let date = parsed.has("t") ? "\(who.when.time) \(zone(who.when))" : GitDate.format(who.when, style: dateStyle)
                line += " (" + author.padding(toLength: authorWidth, withPad: " ", startingAt: 0) + " \(date) \(number)) "
            }
            out.line(line + row.text)
            if GitDiagnostics.isOutputClosed { break }
        }
        out.flush()
        return 0
    }
}

#endif
