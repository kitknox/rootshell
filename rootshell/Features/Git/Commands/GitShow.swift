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
        for (index, spec) in specs.enumerated() {
            let object = try GitRevisions.object(repo: repo, normalized(spec, prefix: prefix))
            defer { git_object_free(object) }
            if index > 0, !(formatter.isOneLine && git_object_type(object) == GIT_OBJECT_COMMIT) { out.line() }
            try show(repo: repo, object: object, spec: spec, formatter: formatter, diffFormat: diffFormat,
                     pathspecs: pathspecs, showMergeDiff: parsed.has("m") || parsed.has("first-parent"),
                     cols: cols, out: &out, output: output)
        }
        out.flush()
        return 0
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

    private static func show(repo: OpaquePointer, object: OpaquePointer, spec: String,
                             formatter: GitCommitFormatter, diffFormat: GitDiffOptions, pathspecs: [String],
                             showMergeDiff: Bool, cols: UInt16, out: inout GitOutput,
                             output: @escaping @Sendable (String) -> Void) throws {
        switch git_object_type(object) {
        case GIT_OBJECT_COMMIT:
            // With paths, a commit that leaves them alone is not shown at all.
            if !pathspecs.isEmpty, try !GitHistoryQuery.touches(repo: repo, commit: object, pathspecs: pathspecs) {
                return
            }
            let text = formatter.render(object)
            var separatorOnly = false
            if case .custom(_, let terminator) = formatter.layout { separatorOnly = !terminator }
            out.line(text.replacingOccurrences(of: "\n", with: "\r\n"))
            guard showMergeDiff || git_commit_parentcount(object) <= 1 else {
                if !formatter.isOneLine && !formatter.isCustom && !diffFormat.suppressed { out.line() }
                return
            }
            let diffText = try GitOutput.capture(stripStyle: false) { scratch in
                try GitLog.writeDiff(repo: repo, commit: object, format: diffFormat, pathspecs: pathspecs,
                                     cols: cols, to: &scratch)
            }
            guard !diffText.isEmpty else { return }
            if !formatter.isOneLine && !separatorOnly { out.line() }
            out.raw(diffText.replacingOccurrences(of: "\n", with: "\r\n"))

        case GIT_OBJECT_TAG:
            out.line(GitStyle.fg(GitStyle.hash, "tag \(git_tag_name(object).map { String(cString: $0) } ?? spec)"))
            if let tagger = git_tag_tagger(object)?.pointee {
                let name = tagger.name.map { String(cString: $0) } ?? ""
                let email = tagger.email.map { String(cString: $0) } ?? ""
                out.line("Tagger: \(name) <\(email)>")
                out.line("Date:   \(GitDate.format(tagger.when, style: formatter.dateStyle))")
            }
            out.line()
            var message = git_tag_message(object).map { String(cString: $0) } ?? ""
            while message.hasSuffix("\n") { message.removeLast() }
            for line in message.components(separatedBy: "\n") { out.line(line) }
            out.line()
            var target: OpaquePointer?
            try lg2Check(git_tag_target(&target, object), "failed to read tag target")
            defer { git_object_free(target) }
            if let target {
                try show(repo: repo, object: target, spec: spec, formatter: formatter, diffFormat: diffFormat,
                         pathspecs: pathspecs, showMergeDiff: showMergeDiff, cols: cols, out: &out, output: output)
            }

        case GIT_OBJECT_TREE:
            out.line(GitStyle.fg(GitStyle.hash, "tree \(spec)"))
            out.line()
            for index in 0..<git_tree_entrycount(object) {
                guard let entry = git_tree_entry_byindex(object, index) else { continue }
                let name = String(cString: git_tree_entry_name(entry))
                out.line(git_tree_entry_type(entry) == GIT_OBJECT_TREE ? name + "/" : name)
            }

        case GIT_OBJECT_BLOB:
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
