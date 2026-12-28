#if !targetEnvironment(macCatalyst)

import Foundation

/// `git show`: show commits, tags, trees and file contents.
enum GitShow: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git show [<options>] [<object>...] [[--] <path>...]\r
        \r
            Show various types of objects\r
        \r
            <commit>              Log message and diff\r
            <tag>                 Tag message and the tagged object\r
            <commit>:<path>       Contents of a file or listing of a directory\r
        \r
        Options:\r
            --oneline, --pretty=<fmt>, --format=<fmt>, --date=<fmt>\r
                                  Commit header format, as in git log\r
            -s, --no-patch        Suppress diff output\r
            --stat, --shortstat, --numstat, --name-only, --name-status, --summary\r
                                  Summarize the changes instead of a patch\r
            -U<n>, -w, -b, -M     Diff options, as in git diff\r

        """
    }

    /// Matches git's default `core.maxTreeDepth`.
    private static let maxTagDepth = 2048

    private static let options = GitOptions(GitDiffOptions.optionSpec + [
        "oneline", "pretty=?", "format=", "abbrev-commit", "no-abbrev-commit", "abbrev=?",
        "decorate=?", "no-decorate", "date=", "q|quiet", "m", "c", "cc", "first-parent",
        "show-signature", "no-notes", "notes=?", "textconv", "no-textconv", "h",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)

        var diffFormat = GitDiffOptions()
        var formatter = GitCommitFormatter()
        var decorate: String? = GitDiagnostics.isTerminal ? "short" : nil
        for option in parsed.options {
            if try diffFormat.consume(option) { continue }
            switch option.name {
            case "oneline":
                formatter.layout = .oneline
                formatter.abbrevCommit = true
            case "pretty", "format": try formatter.setLayout(option.value, defaultTerminator: true)
            case "abbrev-commit": formatter.abbrevCommit = true
            case "no-abbrev-commit": formatter.abbrevCommit = false
            case "abbrev":
                if let text = option.value, let length = Int(text) { formatter.abbrev = min(max(length, 4), 40) }
            case "decorate": decorate = option.value == "no" ? nil : (option.value == "full" ? "full" : "short")
            case "no-decorate": decorate = nil
            case "date": formatter.dateStyle = try GitDate.Style(option.value ?? "default")
            case "quiet": _ = try diffFormat.consume(("no-patch", nil))
            default: break
            }
        }
        var usesDecorations = decorate != nil
        if case .custom(let format, _) = formatter.layout {
            usesDecorations = format.contains("%d") || format.contains("%D")
        }
        if usesDecorations {
            formatter.decorations = GitDecorations(repo: repo)
            formatter.fullDecoration = decorate == "full"
        }

        // `rev:path` contains a path, so it never passes the file test.
        var specs: [String] = []
        var paths = parsed.paths
        for argument in parsed.positional {
            if !parsed.hasSeparator, !paths.isEmpty || !isObject(repo: repo, workingDirectory: workingDirectory, argument) {
                guard !paths.isEmpty || FileManager.default.fileExists(atPath: absolute(argument, workingDirectory)) else {
                    _ = try GitRevisions.object(repo: repo, argument)
                    continue
                }
                paths.append(argument)
            } else {
                specs.append(argument)
            }
        }
        if specs.isEmpty { specs = ["HEAD"] }
        let pathspecs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: paths)
        let prefix = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)

        var out = GitOutput(write: output)
        var progress = Progress()
        for spec in specs {
            let object = try GitRevisions.object(repo: repo, normalized(spec, prefix: prefix))
            defer { git_object_free(object) }
            try show(repo: repo, object: object, spec: spec, formatter: formatter, diffFormat: diffFormat,
                     pathspecs: pathspecs, showMergeDiff: parsed.has("m") || parsed.has("first-parent"),
                     cols: cols, progress: &progress, out: &out, output: output)
        }
        if progress.lineOpen, GitDiagnostics.isTerminal { out.line() }
        out.flush()
        return 0
    }

    /// What earlier objects printed, which decides the separators and the
    /// commits to skip.
    private struct Progress {
        var shownCommits: Set<String> = []
        var shownOne = false
        /// A `format:` commit ended without a line break.
        var lineOpen = false

        /// Starts a tag or tree, which always gets a line break before it.
        mutating func beginObject(_ out: inout GitOutput) {
            if shownOne { out.line() }
            shownOne = true
            lineOpen = false
        }
    }

    private static func absolute(_ path: String, _ workingDirectory: String?) -> String {
        let base = workingDirectory ?? FileManager.default.currentDirectoryPath
        return path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
    }

    /// `rev:./file` and `rev:../file` are relative to the shell directory.
    private static func normalized(_ spec: String, prefix: [String]) -> String {
        guard let colon = spec.firstIndex(of: ":") else { return spec }
        let path = String(spec[spec.index(after: colon)...])
        guard path.hasPrefix("./") || path.hasPrefix("../") || path == "." else { return spec }
        var parts = prefix
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return String(spec[...colon]) + parts.joined(separator: "/")
    }

    private static func isObject(repo: OpaquePointer, workingDirectory: String?, _ spec: String) -> Bool {
        let prefix = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        var object: OpaquePointer?
        defer { git_object_free(object) }
        return git_revparse_single(&object, repo, normalized(spec, prefix: prefix)) == 0
    }

    private static func showTag(_ object: OpaquePointer, spec: String, formatter: GitCommitFormatter,
                                out: inout GitOutput) {
        out.line(GitStyle.fg(GitStyle.hash, "tag \(git_tag_name(object).map { String(cString: $0) } ?? spec)"))
        if let tagger = git_tag_tagger(object)?.pointee {
            let name = tagger.name.map { String(cString: $0) } ?? ""
            let email = tagger.email.map { String(cString: $0) } ?? ""
            let date = GitDate.format(tagger.when, style: formatter.dateStyle)
            switch formatter.layout {
            case .oneline:
                break
            case .medium:
                out.line("Tagger: \(name) <\(email)>")
                out.line("Date:   \(date)")
            case .fuller:
                out.line("Tagger:     \(name) <\(email)>")
                out.line("TaggerDate: \(date)")
            case .short, .full, .raw, .custom:
                out.line("Tagger: \(name) <\(email)>")
            }
        }
        out.line()
        var message = git_tag_message(object).map { String(cString: $0) } ?? ""
        while message.hasSuffix("\n") { message.removeLast() }
        for line in message.components(separatedBy: "\n") { out.line(line) }
    }

    private static func show(repo: OpaquePointer, object: OpaquePointer, spec: String,
                             formatter: GitCommitFormatter, diffFormat: GitDiffOptions, pathspecs: [String],
                             showMergeDiff: Bool, cols: UInt16, progress: inout Progress,
                             out: inout GitOutput, output: @escaping @Sendable (String) -> Void) throws {
        // Tags can point at tags, and a cloned chain can be any length.
        var object = object
        var ownedTarget: OpaquePointer?
        defer { git_object_free(ownedTarget) }
        var depth = 0
        while git_object_type(object) == GIT_OBJECT_TAG {
            guard depth < maxTagDepth else {
                throw GitError.invalidArguments("tag '\(spec)' is nested more than \(maxTagDepth) levels deep")
            }
            depth += 1
            progress.beginObject(&out)
            showTag(object, spec: spec, formatter: formatter, out: &out)
            out.flush()
            if GitDiagnostics.isOutputClosed { return }

            var target: OpaquePointer?
            try lg2Check(git_tag_target(&target, object), "failed to read tag target")
            guard let target else { return }
            git_object_free(ownedTarget)
            ownedTarget = target
            object = target
        }

        switch git_object_type(object) {
        case GIT_OBJECT_COMMIT:
            guard progress.shownCommits.insert(oidFullString(git_object_id(object))).inserted else { return }
            // With paths, a commit that leaves them alone is not shown at all.
            if !pathspecs.isEmpty, try !GitHistoryQuery.touches(repo: repo, commit: object, pathspecs: pathspecs) {
                return
            }
            var separatorOnly = false
            if case .custom(_, let terminator) = formatter.layout { separatorOnly = !terminator }
            if progress.shownOne, separatorOnly || !(formatter.isOneLine || formatter.isCustom) { out.line() }
            progress.shownOne = true
            out.raw(formatter.render(object).replacingOccurrences(of: "\n", with: "\r\n"))
            progress.lineOpen = separatorOnly
            if !separatorOnly { out.line() }
            // Without a combined diff, a merge shows only its summary formats,
            // against the first parent.
            var diffFormat = diffFormat
            let isPlainMerge = !showMergeDiff && git_commit_parentcount(object) > 1
            if isPlainMerge { diffFormat.parts.removeAll { ![.stat, .shortstat, .numstat, .summary].contains($0) } }
            let diffText = isPlainMerge && diffFormat.parts.isEmpty ? "" : try GitOutput.capture(stripStyle: false) { scratch in
                try GitLog.writeDiff(repo: repo, commit: object, format: diffFormat, pathspecs: pathspecs,
                                     cols: cols, to: &scratch)
            }
            if isPlainMerge ? !diffFormat.suppressed : !diffText.isEmpty && !formatter.isOneLine {
                out.line()
                progress.lineOpen = false
            }
            out.raw(diffText.replacingOccurrences(of: "\n", with: "\r\n"))

        case GIT_OBJECT_TREE:
            progress.beginObject(&out)
            out.line(GitStyle.fg(GitStyle.hash, "tree \(spec)"))
            out.line()
            for index in 0..<git_tree_entrycount(object) {
                guard let entry = git_tree_entry_byindex(object, index) else { continue }
                let name = String(cString: git_tree_entry_name(entry))
                out.line(git_tree_entry_type(entry) == GIT_OBJECT_TREE ? name + "/" : name)
            }

        case GIT_OBJECT_BLOB:
            progress.lineOpen = false
            out.flush()
            let size = Int(git_blob_rawsize(object))
            GitDiagnostics.writeRaw(UnsafeRawBufferPointer(start: git_blob_rawcontent(object), count: size),
                                    fallback: output)

        default:
            throw GitError.invalidArguments("unknown object type for '\(spec)'")
        }
    }
}

#endif
