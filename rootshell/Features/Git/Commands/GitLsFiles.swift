#if !targetEnvironment(macCatalyst)

import Foundation

/// `git ls-files`: show information about files in the index and working tree.
enum GitLsFiles: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git ls-files [<options>] [--] [<file>...]\r
        \r
            Show information about files in the index and the working tree\r
        \r
        Options:\r
            -c, --cached           Show cached files (default)\r
            -d, --deleted          Show deleted files\r
            -m, --modified         Show modified files\r
            -o, --others           Show untracked files\r
            -i, --ignored          Show only ignored files (with -o or -c)\r
            -s, --stage            Show mode, object name and stage\r
            -u, --unmerged         Show unmerged files\r
            -t                     Prefix each line with a status tag\r
            -z                     Terminate entries with NUL\r
            --exclude-standard     Apply the usual ignore rules to -o\r
            --directory            Show an untracked directory as one entry\r
            --full-name            Show paths relative to the top of the tree\r
            --error-unmatch        Fail when a <file> matches nothing\r

        """
    }

    private static let options = GitOptions([
        "c|cached", "d|deleted", "m|modified", "o|others", "i|ignored", "s|stage", "u|unmerged", "k|killed",
        "t", "v", "f", "z", "exclude-standard", "x|exclude=", "X|exclude-from=", "exclude-per-directory=",
        "directory", "no-empty-directory", "full-name", "error-unmatch", "abbrev=?", "deduplicate",
        "recurse-submodules", "eol", "debug", "sparse", "format=",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let operands = parsed.positional + parsed.paths
        let prefix = parsed.has("full-name") ? [] : GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        let scope = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        let stage = parsed.has("stage") || parsed.has("unmerged")
        let tags = parsed.has("t") || parsed.has("v") || parsed.has("f")
        let showOthers = parsed.has("others")
        let showDeleted = parsed.has("deleted")
        let showModified = parsed.has("modified")
        let showCached = parsed.has("cached") || parsed.has("stage")
            || !(showOthers || showDeleted || showModified || parsed.has("unmerged") || parsed.has("killed"))
        let end = parsed.has("z") ? "\0" : "\r\n"
        let quoteNonASCII = GitRemoteSupport.configString(repo: repo, "core.quotepath") == "true"

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }

        // Without arguments only the shell directory's subtree is listed.
        var specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: operands, index: index)
        if specs.isEmpty, !scope.isEmpty { specs = [scope.joined(separator: "/") + "/*"] }
        var matched = Set<Int>()
        var compiled: OpaquePointer?
        defer { git_pathspec_free(compiled) }
        if !specs.isEmpty {
            try GitPathspec.withStrArray(specs) { array in
                try lg2Check(git_pathspec_new(&compiled, array), "invalid pathspec")
            }
        }
        func selected(_ path: String) -> Bool {
            guard let compiled else { return true }
            // Record which operand matched, for --error-unmatch.
            for (position, spec) in specs.enumerated() where !matched.contains(position) {
                let literal = spec.hasSuffix("/*") ? String(spec.dropLast(2)) : spec
                if path == literal || path.hasPrefix(literal + "/") || fnmatch(spec, path, 0) == 0 { matched.insert(position) }
            }
            return git_pathspec_matches_path(compiled, 0, path) != 0
        }
        func shown(_ path: String) -> String {
            let relative = GitPathspec.display(path, prefix: prefix)
            return parsed.has("z") ? relative : GitWorktreeStatus.quote(relative, quoteNonASCII: quoteNonASCII)
        }

        var out = GitOutput(write: output)
        var lines = 0
        func emit(_ tag: String, _ text: String) {
            out.raw((tags ? tag + " " : "") + text + end)
            lines += 1
        }

        if showOthers || parsed.has("ignored") && !showCached {
            var options = git_status_options()
            git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION))
            options.show = GIT_STATUS_SHOW_WORKDIR_ONLY
            options.flags = GIT_STATUS_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_SORT_CASE_SENSITIVELY.rawValue
            if !parsed.has("directory") { options.flags |= GIT_STATUS_RECURSE_UNTRACKED_DIRS.rawValue }
            // Without --exclude-standard, ignore rules do not apply at all.
            let honorIgnores = parsed.has("exclude-standard")
            if !honorIgnores || parsed.has("ignored") {
                options.flags |= GIT_STATUS_INCLUDE_IGNORED.rawValue
                if !parsed.has("directory") { options.flags |= GIT_STATUS_RECURSE_IGNORED_DIRS.rawValue }
            }
            var list: OpaquePointer?
            try lg2Check(git_status_workdir(&list, repo, &options), "failed to read working tree")
            defer { git_status_free(list) }
            for position in 0..<git_status_entrycount(list) {
                guard let entry = git_status_byindex(list, position)?.pointee,
                      let path = entry.index_to_workdir?.pointee.new_file.path.map({ String(cString: $0) }) else { continue }
                let ignored = entry.status.rawValue & GIT_STATUS_IGNORED.rawValue != 0
                let untracked = entry.status.rawValue & GIT_STATUS_WORKDIR_NEW.rawValue != 0
                guard ignored || untracked else { continue }
                if parsed.has("ignored") { guard ignored else { continue } }
                guard selected(path) else { continue }
                emit("?", shown(path))
            }
        }

        var changed: [String: git_delta_t] = [:]
        if showDeleted || showModified || tags {
            var diff: OpaquePointer?
            try lg2Check(git_diff_index_to_workdir(&diff, repo, index, nil), "failed to read working tree")
            defer { git_diff_free(diff) }
            for position in 0..<git_diff_num_deltas(diff) {
                guard let delta = git_diff_get_delta(diff, position)?.pointee, let path = delta.old_file.path else { continue }
                changed[String(cString: path)] = delta.status
            }
        }

        var cachedLines: [(tag: String, text: String)] = []
        var deletedLines: [(tag: String, text: String)] = []
        var modifiedLines: [(tag: String, text: String)] = []
        for position in 0..<git_index_entrycount(index) {
            guard let entry = git_index_get_byindex(index, position), let raw = entry.pointee.path else { continue }
            let path = String(cString: raw)
            let entryStage = git_index_entry_stage(entry)
            if parsed.has("unmerged"), entryStage == 0 { continue }
            guard selected(path) else { continue }
            var text = shown(path)
            if stage {
                var oid = entry.pointee.id
                let mode = String(entry.pointee.mode, radix: 8)
                text = String(repeating: "0", count: max(6 - mode.count, 0)) + mode + " \(oidFullString(&oid)) \(entryStage)\t" + text
            }
            if showCached || parsed.has("unmerged") {
                cachedLines.append((entryStage != 0 ? "M" : "H", text))
            }
            if let status = changed[path], entryStage == 0 {
                if showDeleted, status == GIT_DELTA_DELETED { deletedLines.append(("R", text)) }
                if showModified { modifiedLines.append(("C", text)) }
            }
        }
        for line in cachedLines + deletedLines + modifiedLines { emit(line.tag, line.text) }
        out.flush()

        if parsed.has("error-unmatch"), let missing = operands.indices.first(where: { !matched.contains($0) }) {
            throw GitError.failed("pathspec '\(operands[missing])' did not match any file(s) known to git\nDid you forget to 'git add'?")
        }
        return 0
    }
}

#endif
