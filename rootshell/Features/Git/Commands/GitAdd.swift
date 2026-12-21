#if !targetEnvironment(macCatalyst)

import Foundation

/// `git add`: stages files for commit.
enum GitAdd: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git add [<options>] [--] <pathspec>...\r
        \r
            Add file contents to the index\r
        \r
        Options:\r
            -n, --dry-run        Show what would be added\r
            -v, --verbose        Be verbose\r
            -f, --force          Allow adding otherwise ignored files\r
            -u, --update         Update tracked files only\r
            -A, --all            Add, modify and remove index entries to match the working tree\r
            --no-all             Ignore paths removed in the working tree\r
            --ignore-missing     With --dry-run, skip missing paths\r

        """
    }

    private static let options = GitOptions([
        "n|dry-run", "v|verbose", "f|force", "u|update", "A|no-ignore-removal|all",
        "ignore-removal|no-all", "ignore-errors", "ignore-missing", "refresh", "sparse",
        "i|interactive", "p|patch", "e|edit", "N|intent-to-add", "renormalize", "chmod=",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["interactive", "patch", "edit", "intent-to-add", "renormalize", "chmod"]
        where parsed.has(unsupported) {
            throw GitError.invalidArguments("git add --\(unsupported) is not supported in this build")
        }

        let dryRun = parsed.has("dry-run")
        let verbose = parsed.has("verbose")
        let force = parsed.has("force")
        let update = parsed.has("update")
        let all = parsed.has("all")
        let keepRemoved = parsed.options.last { $0.name == "all" || $0.name == "no-all" }?.name == "no-all"
        var operands = parsed.positional + parsed.paths

        if all && update {
            throw GitError.invalidArguments("options '-A' and '-u' cannot be used together")
        }
        if operands.isEmpty {
            guard all || update else {
                GitDiagnostics.write("Nothing specified, nothing added.\r\nhint: Maybe you wanted to say 'git add .'?\r\n",
                                     fallback: output)
                return 0
            }
            // -A and -u without a path cover the whole tree, not the shell directory.
            operands = [":/"]
        }

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        guard let index else { throw GitError.libgit2(code: -1, message: "index is nil", detail: "", extra: nil) }
        defer { git_index_free(index) }

        let specs: [String]
        if operands == [":/"] {
            specs = ["*"]
        } else {
            specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                            paths: operands, index: index)
            if !parsed.has("ignore-missing"),
               let missing = try GitPathspec.firstUnmatched(repo: repo, specs: specs, operands: operands,
                                                            index: index, includeWorkdir: !update) {
                throw GitError.invalidArguments("pathspec '\(missing)' did not match any files")
            }
        }

        // An ignored file named outright is an error; one swept up by a
        // directory or glob is skipped quietly.
        var ignoredOperands: [String] = []
        if !force && !update {
            for (spec, operand) in zip(specs, operands) where spec.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[\\")) == nil {
                var ignored: Int32 = 0
                if git_ignore_path_is_ignored(&ignored, repo, spec) == 0, ignored != 0,
                   git_index_get_bypath(index, spec, 0) == nil {
                    ignoredOperands.append(operand)
                }
            }
        }

        let workdir = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
        let context = Context(output: output, workdir: workdir, dryRun: dryRun,
                              verbose: verbose, keepRemoved: keepRemoved)
        let payload = Unmanaged.passUnretained(context).toOpaque()
        let callback: git_index_matched_path_cb = { path, _, payload in
            guard let path, let payload else { return 0 }
            let context = Unmanaged<Context>.fromOpaque(payload).takeUnretainedValue()
            let name = String(cString: path)
            let exists = (try? FileManager.default.attributesOfItem(atPath: context.workdir + name)) != nil
            if !exists && context.keepRemoved { return 1 }
            if context.dryRun || context.verbose {
                context.output("\(exists ? "add" : "remove") '\(name)'\r\n")
            }
            return context.dryRun ? 1 : 0
        }

        try GitPathspec.withStrArray(specs) { array in
            if update {
                try lg2Check(git_index_update_all(index, array, callback, payload), "failed to update files")
            } else {
                let flags = force ? GIT_INDEX_ADD_FORCE.rawValue : GIT_INDEX_ADD_DEFAULT.rawValue
                try lg2Check(git_index_add_all(index, array, flags, callback, payload), "failed to add files")
            }
        }

        if !dryRun {
            try lg2Check(git_index_write(index), "failed to write index")
        }

        if !ignoredOperands.isEmpty {
            let list = ignoredOperands.map { "\($0)\r\n" }.joined()
            GitDiagnostics.write("The following paths are ignored by one of your .gitignore files:\r\n\(list)"
                                 + "hint: Use -f if you really want to add them.\r\n", fallback: output)
            return 1
        }
        return 0
    }

    private final class Context {
        let output: @Sendable (String) -> Void
        let workdir: String
        let dryRun: Bool
        let verbose: Bool
        let keepRemoved: Bool

        init(output: @escaping @Sendable (String) -> Void, workdir: String, dryRun: Bool,
             verbose: Bool, keepRemoved: Bool) {
            self.output = output
            self.workdir = workdir
            self.dryRun = dryRun
            self.verbose = verbose
            self.keepRemoved = keepRemoved
        }
    }
}

/// Helper to pass output closure through C callbacks via Unmanaged.
nonisolated final class OutputBox: @unchecked Sendable {
    let write: @Sendable (String) -> Void
    init(_ write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }
}

#endif
