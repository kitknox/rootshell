#if !targetEnvironment(macCatalyst)

import Foundation

/// `git diff`: shows changes between commits, the index and the working tree.
enum GitDiff: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git diff [<options>] [<commit>] [--] [<path>...]\r
               git diff [<options>] --cached [<commit>] [--] [<path>...]\r
               git diff [<options>] <commit> <commit> [--] [<path>...]\r
               git diff [<options>] <commit>...<commit> [--] [<path>...]\r
               git diff [<options>] --no-index [--] <path> <path>\r
        \r
            Show changes between commits, commit and working tree, etc\r
        \r
        Options:\r
            --cached, --staged      Show changes staged for commit\r
            -p, --patch             Generate a patch (default)\r
            -s, --no-patch          Suppress diff output\r
            --stat, --shortstat, --numstat, --summary\r
                                    Show a summary of the changes\r
            --name-only             Show only names of changed files\r
            --name-status           Show names and status of changed files\r
            -U<n>, --unified=<n>    Number of context lines (default 3)\r
            -w, -b                  Ignore whitespace differences\r
            --diff-filter=<filter>  Select by status letter (ADMRT)\r
            -M, --no-renames        Turn rename detection on or off\r
            -R                      Swap the two sides\r
            --exit-code             Exit with 1 when there are differences\r
            --quiet                 Like --exit-code, with no output\r
            --check                 Warn about whitespace errors\r

        """
    }

    private static let options = GitOptions(GitDiffOptions.optionSpec + [
        "staged|cached", "no-index", "exit-code", "quiet", "check", "merge-base", "z", "h",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        var format = GitDiffOptions()
        for option in parsed.options {
            _ = try format.consume(option)
        }
        let quiet = parsed.has("quiet")
        let exitCode = quiet || parsed.has("exit-code") || parsed.has("check")
        var out = GitOutput(write: output)

        if parsed.has("no-index") {
            let files = parsed.positional + parsed.paths
            guard files.count == 2 else {
                throw GitError.usage("git diff --no-index [<options>] <path> <path>")
            }
            return try diffFiles(files[0], files[1], workingDirectory: workingDirectory,
                                 format: format, quiet: quiet, out: &out)
        }

        let (revisions, paths) = try GitRevisions.split(repo: repo, workingDirectory: workingDirectory, parsed: parsed)
        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }
        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                            paths: paths, index: index)

        var diff: OpaquePointer?
        defer { git_diff_free(diff) }
        try format.withOptions(pathspecs: specs) { diffOptions in
            // Two endpoints, from `A B`, `A..B` or `A...B`.
            var endpoints: (from: String, to: String, symmetric: Bool)?
            if revisions.count == 1, let range = GitRevisions.range(revisions[0]) {
                endpoints = (range.from, range.to, range.symmetric)
            } else if revisions.count == 2 {
                endpoints = (revisions[0], revisions[1], false)
            } else if revisions.count > 2 {
                throw GitError.usage("git diff takes at most two commits")
            }

            if let endpoints {
                var fromTree = try GitRevisions.tree(repo: repo, endpoints.from)
                defer { git_tree_free(fromTree) }
                let toTree = try GitRevisions.tree(repo: repo, endpoints.to)
                defer { git_tree_free(toTree) }
                if endpoints.symmetric {
                    var from = try GitRevisions.oid(repo: repo, endpoints.from)
                    var to = try GitRevisions.oid(repo: repo, endpoints.to)
                    var base = git_oid()
                    try lg2Check(git_merge_base(&base, repo, &from, &to), "no merge base")
                    var baseCommit: OpaquePointer?
                    try lg2Check(git_commit_lookup(&baseCommit, repo, &base), "failed to read merge base")
                    defer { git_commit_free(baseCommit) }
                    git_tree_free(fromTree)
                    var baseTree: OpaquePointer?
                    try lg2Check(git_commit_tree(&baseTree, baseCommit), "failed to read merge base")
                    fromTree = baseTree!
                }
                try lg2Check(git_diff_tree_to_tree(&diff, repo, fromTree, toTree, diffOptions), "failed to diff trees")
            } else if parsed.has("cached") {
                let tree = try revisions.first.map { try GitRevisions.tree(repo: repo, $0) }
                    ?? GitRevisions.headTree(repo: repo)
                defer { git_tree_free(tree) }
                try lg2Check(git_diff_tree_to_index(&diff, repo, tree, index, diffOptions), "failed to diff index")
            } else if let revision = revisions.first {
                let tree = try GitRevisions.tree(repo: repo, revision)
                defer { git_tree_free(tree) }
                try lg2Check(git_diff_tree_to_workdir_with_index(&diff, repo, tree, diffOptions),
                             "failed to diff working tree")
            } else {
                try lg2Check(git_diff_index_to_workdir(&diff, repo, index, diffOptions), "failed to diff working tree")
            }
        }
        guard let diff else { return 0 }
        try format.findSimilar(diff)

        if parsed.has("check") {
            let problems = whitespaceProblems(diff: diff, format: format, out: &out)
            out.flush()
            return problems ? 2 : 0
        }
        if quiet {
            return format.selectedDeltas(diff).isEmpty ? 0 : 1
        }
        let changed = format.write(diff: diff, defaults: [.patch], cols: cols, to: &out)
        out.flush()
        return exitCode && changed ? 1 : 0
    }

    // MARK: - Two files outside the index

    private static func diffFiles(_ old: String, _ new: String, workingDirectory: String?, format: GitDiffOptions,
                                  quiet: Bool, out: inout GitOutput) throws -> Int32 {
        // /dev/null stands for a file that does not exist on that side.
        func read(_ path: String) throws -> Data? {
            if path == "/dev/null" { return nil }
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            let full = path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory) else {
                throw GitError.failed("Could not access '\(path)'")
            }
            guard !isDirectory.boolValue else {
                throw GitError.invalidArguments("git diff --no-index does not compare directories in this build")
            }
            guard let data = GitPathspec.readFile(full) else { throw GitError.failed("Could not access '\(path)'") }
            return data
        }
        let oldData = try read(old)
        let newData = try read(new)
        guard oldData != newData else { return 0 }
        guard !quiet else { return 1 }

        var patch: OpaquePointer?
        defer { git_patch_free(patch) }
        let empty = Data()
        try format.withOptions { diffOptions in
            try (oldData ?? empty).withUnsafeBytes { oldBytes in
                try (newData ?? empty).withUnsafeBytes { newBytes in
                    // A missing side passes no buffer, so the patch reads as
                    // a new or deleted file under the other side's name.
                    try lg2Check(git_patch_from_buffers(
                        &patch, oldData == nil ? nil : oldBytes.baseAddress, oldBytes.count, oldData == nil ? new : old,
                        newData == nil ? nil : newBytes.baseAddress, newBytes.count, newData == nil ? old : new,
                        diffOptions), "failed to compare files")
                    // The patch borrows both buffers, so print before they go away.
                    if let patch, !format.suppressed {
                        GitDiffOptions.print(patch: patch, to: &out)
                        out.flush()
                    }
                }
            }
        }
        return 1
    }

    // MARK: - --check

    /// Reports whitespace errors on added lines. Returns whether any were found.
    private static func whitespaceProblems(diff: OpaquePointer, format: GitDiffOptions, out: inout GitOutput) -> Bool {
        var found = false
        for index in format.selectedDeltas(diff) {
            var patch: OpaquePointer?
            guard git_patch_from_diff(&patch, diff, index) == 0, let patch else { continue }
            defer { git_patch_free(patch) }
            let path = git_patch_get_delta(patch)?.pointee.new_file.path.map { String(cString: $0) } ?? ""
            for hunk in 0..<git_patch_num_hunks(patch) {
                for lineIndex in 0..<Int(git_patch_num_lines_in_hunk(patch, hunk)) {
                    var linePointer: UnsafePointer<git_diff_line>?
                    guard git_patch_get_line_in_hunk(&linePointer, patch, hunk, lineIndex) == 0,
                          let line = linePointer?.pointee,
                          UInt8(bitPattern: line.origin) == UInt8(ascii: "+"), let content = line.content else { continue }
                    // Trim line endings as bytes; "\r\n" is one Swift character.
                    var length = line.content_len
                    while length > 0, [0x0A, 0x0D].contains(UInt8(bitPattern: content[length - 1])) { length -= 1 }
                    let text = String(decoding: UnsafeRawBufferPointer(start: content, count: length), as: UTF8.self)

                    var problems: [String] = []
                    if let last = text.last, last == " " || last == "\t" { problems.append("trailing whitespace") }
                    let indent = text.prefix { $0 == " " || $0 == "\t" }
                    if indent.contains(" \t") { problems.append("space before tab in indent") }
                    if text.hasPrefix("<<<<<<< ") || text.hasPrefix(">>>>>>> ") || text == "=======" {
                        problems = ["leftover conflict marker"]
                    }
                    guard !problems.isEmpty else { continue }
                    found = true
                    out.line("\(path):\(line.new_lineno): \(problems.joined(separator: ", ")).")
                    out.line(GitStyle.fg(GitStyle.added, "+" + text))
                }
            }
        }
        return found
    }
}

#endif
