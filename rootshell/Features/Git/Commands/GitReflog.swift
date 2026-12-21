#if !targetEnvironment(macCatalyst)

import Foundation

/// `git reflog`: show the history of where a ref has pointed.
enum GitReflog: GitSubcommand {
    static var helpText: String {
        """
        usage: git reflog [show] [-n <n>] [--date=<format>] [<ref>]\r
               git reflog exists <ref>\r
        \r
            Manage reflog information\r

        """
    }

    private static let options = GitOptions(["n|max-count=", "date=", "oneline", "no-abbrev-commit", "abbrev-commit",
                                             "all", "decorate=?", "no-decorate", "format=", "pretty=?"],
                                            numeric: "max-count")

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        var rest = args
        let verb = rest.first.flatMap { ["show", "exists", "expire", "delete", "list"].contains($0) ? $0 : nil }
        if verb != nil { rest.removeFirst() }
        let parsed = try options.parse(rest)
        let names = parsed.positional + parsed.paths

        switch verb {
        case "expire", "delete":
            throw GitError.invalidArguments("git reflog \(verb!) is not supported in this build")
        case "list":
            for ref in ["HEAD"] + GitRefs.list(repo: repo).map(\.name) where hasLog(repo: repo, ref) {
                output("\(ref)\r\n")
            }
            return 0
        case "exists":
            guard let name = names.first else { throw GitError.usage("") }
            return hasLog(repo: repo, name) ? 0 : 1
        default:
            break
        }

        // The log belongs to a ref; a short name is resolved like any revision.
        let typed = names.first ?? "HEAD"
        var full = typed
        var reference: OpaquePointer?
        if typed != "HEAD", git_reference_dwim(&reference, repo, typed) == 0, let reference {
            full = String(cString: git_reference_name(reference))
            git_reference_free(reference)
        } else if typed != "HEAD" {
            throw GitError.invalidArguments("ambiguous argument '\(typed)': unknown revision or path not in the working tree.")
        }

        var reflog: OpaquePointer?
        try lg2Check(git_reflog_read(&reflog, repo, full), "failed to read reflog for '\(typed)'")
        defer { git_reflog_free(reflog) }
        // A negative count means no limit, as in git.
        let limit = try parsed.int("max-count").flatMap { $0 < 0 ? nil : $0 } ?? Int.max
        let dateStyle = try parsed.value("date").map { try GitDate.Style($0) }
        let decorations = GitDiagnostics.isTerminal && !parsed.has("no-decorate") ? GitDecorations(repo: repo) : nil

        var out = GitOutput(write: output)
        for index in 0..<min(git_reflog_entrycount(reflog), limit) {
            guard let entry = git_reflog_entry_byindex(reflog, index) else { continue }
            let oid = git_reflog_entry_id_new(entry)!
            var selector = "\(index)"
            if let dateStyle, let committer = git_reflog_entry_committer(entry) {
                selector = GitDate.format(committer.pointee.when, style: dateStyle)
            }
            var line = GitStyle.fg(GitStyle.hash, oidShortString(oid))
            if let text = decorations?.text(for: oidFullString(oid)), !text.isEmpty {
                line += " " + GitStyle.fg(GitStyle.hash, "(") + text + GitStyle.fg(GitStyle.hash, ")")
            }
            line += " \(typed)@{\(selector)}: \(git_reflog_entry_message(entry).map { String(cString: $0) } ?? "")"
            out.line(line)
            if GitDiagnostics.isOutputClosed { break }
        }
        out.flush()
        return 0
    }

    private static func hasLog(repo: OpaquePointer, _ name: String) -> Bool {
        var reflog: OpaquePointer?
        guard git_reflog_read(&reflog, repo, name) == 0 else { return false }
        defer { git_reflog_free(reflog) }
        return git_reflog_entrycount(reflog) > 0
    }
}

#endif
