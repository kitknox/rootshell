#if !targetEnvironment(macCatalyst)

import Foundation

/// `git rm`: remove files from the working tree and from the index.
enum GitRm: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git rm [<options>] [--] <pathspec>...\r
        \r
            Remove files from the working tree and from the index\r
        \r
        Options:\r
            --cached             Only remove from the index\r
            -f, --force          Override the up-to-date check\r
            -r                   Allow recursive removal\r
            -n, --dry-run        Dry run\r
            -q, --quiet          Do not list removed files\r
            --ignore-unmatch     Exit with a zero status even if nothing matched\r

        """
    }

    private static let options = GitOptions([
        "cached", "f|force", "r", "n|dry-run", "q|quiet", "ignore-unmatch", "sparse",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let cached = parsed.has("cached")
        let force = parsed.has("force")
        let dryRun = parsed.has("dry-run")
        let quiet = parsed.has("quiet")
        let operands = parsed.positional + parsed.paths
        guard !operands.isEmpty else {
            throw GitError.invalidArguments("No pathspec was given. Which files should I remove?")
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        guard let index else { throw GitError.libgit2(code: -1, message: "index is nil", detail: "", extra: nil) }
        defer { git_index_free(index) }
        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                            paths: operands, index: index)

        // Collect the tracked files each operand names.
        var targets: [String] = []
        for (spec, operand) in zip(specs, operands) {
            let matches = try GitPathspec.withStrArray([spec]) { array -> [String] in
                var compiled: OpaquePointer?
                try lg2Check(git_pathspec_new(&compiled, array), "invalid pathspec")
                defer { git_pathspec_free(compiled) }
                var list: OpaquePointer?
                try lg2Check(git_pathspec_match_index(&list, index, 0, compiled), "failed to match paths")
                defer { git_pathspec_match_list_free(list) }
                return (0..<git_pathspec_match_list_entrycount(list)).compactMap {
                    git_pathspec_match_list_entry(list, $0).map { String(cString: $0) }
                }
            }
            if matches.isEmpty {
                if parsed.has("ignore-unmatch") { continue }
                throw GitError.invalidArguments("pathspec '\(operand)' did not match any files")
            }
            let literal = spec.hasSuffix("/*") ? String(spec.dropLast(2)) : spec
            if !parsed.has("r"), matches.contains(where: { $0 != literal && $0.hasPrefix(literal + "/") }) {
                throw GitError.invalidArguments("not removing '\(operand)' recursively without -r")
            }
            for path in matches where !targets.contains(path) { targets.append(path) }
        }

        // Refuse to lose work unless forced.
        if !force {
            var stagedAndModified: [String] = []
            var staged: [String] = []
            var modified: [String] = []
            for path in targets {
                var flags: UInt32 = 0
                guard git_status_file(&flags, repo, path) == 0 else { continue }
                let inIndex = flags & (GIT_STATUS_INDEX_NEW.rawValue | GIT_STATUS_INDEX_MODIFIED.rawValue
                    | GIT_STATUS_INDEX_RENAMED.rawValue | GIT_STATUS_INDEX_TYPECHANGE.rawValue) != 0
                let inWorktree = flags & (GIT_STATUS_WORKDIR_MODIFIED.rawValue | GIT_STATUS_WORKDIR_TYPECHANGE.rawValue) != 0
                if inIndex && inWorktree {
                    stagedAndModified.append(path)
                } else if inIndex && !cached {
                    staged.append(path)
                } else if inWorktree && !cached {
                    modified.append(path)
                }
            }
            func refuse(_ paths: [String], _ what: String, hint: String) -> String {
                let plural = paths.count == 1 ? "file has" : "files have"
                return "the following \(plural) \(what):\n" + paths.map { "    \($0)\n" }.joined() + hint
            }
            let keepHint = "(use --cached to keep the file, or -f to force removal)"
            if !stagedAndModified.isEmpty {
                throw GitError.failed(refuse(stagedAndModified, "staged content different from both the\nfile and the HEAD",
                                             hint: "(use -f to force removal)"))
            }
            if !staged.isEmpty { throw GitError.failed(refuse(staged, "changes staged in the index", hint: keepHint)) }
            if !modified.isEmpty { throw GitError.failed(refuse(modified, "local modifications", hint: keepHint)) }
        }

        let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
        let manager = FileManager.default
        // The shell's own directory stays even when it ends up empty.
        let shellPath = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory).joined(separator: "/")
        for path in targets {
            if !quiet { output("rm '\(path)'\r\n") }
            guard !dryRun else { continue }
            try lg2Check(git_index_remove_bypath(index, path), "unable to remove '\(path)' from index")
            guard !cached, !workdir.isEmpty else { continue }
            let full = workdir + path
            if (try? manager.attributesOfItem(atPath: full)) != nil {
                do {
                    try manager.removeItem(atPath: full)
                } catch {
                    throw GitError.invalidArguments("git rm: '\(path)': \(error.localizedDescription)")
                }
            }
            // Drop directories the removal left empty, as git does.
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty, shellPath != parent, !shellPath.hasPrefix(parent + "/"),
                  (try? manager.contentsOfDirectory(atPath: workdir + parent))?.isEmpty == true {
                try? manager.removeItem(atPath: workdir + parent)
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        if !dryRun {
            try lg2Check(git_index_write(index), "failed to write index")
        }
        return 0
    }
}

#endif
