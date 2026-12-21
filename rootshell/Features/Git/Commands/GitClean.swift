#if !targetEnvironment(macCatalyst)

import Foundation

/// `git clean`: remove untracked files from the working tree.
enum GitClean: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git clean [-d] [-f] [-n] [-q] [-x | -X] [--] [<pathspec>...]\r
        \r
            Remove untracked files from the working tree\r
        \r
        Options:\r
            -n, --dry-run        Show what would be removed\r
            -f, --force          Required to actually remove files\r
            -d                   Remove whole untracked directories too\r
            -x                   Remove ignored files as well\r
            -X                   Remove only ignored files\r
            -e, --exclude <pattern>\r
                                 Keep paths matching the pattern\r
            -q, --quiet          Do not print names of files removed\r

        """
    }

    private static let options = GitOptions(["n|dry-run", "f|force", "d", "x", "X", "q|quiet", "i|interactive",
                                             "e|exclude="])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        if parsed.has("interactive") {
            throw GitError.invalidArguments("git clean --interactive is not supported in this build")
        }
        if parsed.has("x") && parsed.has("X") {
            throw GitError.invalidArguments("options '-x' and '-X' cannot be used together")
        }
        let dryRun = parsed.has("dry-run")
        let requireForce = GitRemoteSupport.configString(repo: repo, "clean.requireforce") != "false"
        guard dryRun || parsed.has("force") || !requireForce else {
            throw GitError.invalidArguments("clean.requireForce is true and -f not given: refusing to clean")
        }
        guard let workdirC = git_repository_workdir(repo) else {
            throw GitError.invalidArguments("this operation must be run in a work tree")
        }
        let workdir = String(cString: workdirC)
        let operands = parsed.positional + parsed.paths
        let prefix = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        var specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory, paths: operands)
        // Like most commands, clean only looks below the shell directory.
        if specs.isEmpty, !prefix.isEmpty { specs = [prefix.joined(separator: "/") + "/*"] }

        let manager = FileManager.default
        let removeIgnored = parsed.has("x")
        let onlyIgnored = parsed.has("X")
        let excludes = parsed.values("exclude").map { pattern -> String in
            var pattern = pattern
            if pattern.hasPrefix("/") { pattern.removeFirst() }
            if pattern.hasSuffix("/") { pattern.removeLast() }
            return pattern
        }
        // -e patterns act as extra ignore rules, on the path or any parent.
        func excluded(_ path: String) -> Bool {
            guard !excludes.isEmpty else { return false }
            let parts = path.split(separator: "/").map(String.init)
            return parts.indices.contains { position in
                let partial = parts[...position].joined(separator: "/")
                return excludes.contains { pattern in
                    pattern.contains("/") ? fnmatch(pattern, partial, FNM_PATHNAME) == 0
                        : fnmatch(pattern, parts[position], 0) == 0
                }
            }
        }
        func isIgnored(_ path: String) -> Bool {
            var ignored: Int32 = 0
            return git_ignore_path_is_ignored(&ignored, repo, path) == 0 && ignored != 0
        }
        func wanted(_ path: String, ignored: @autoclosure () -> Bool) -> Bool {
            if removeIgnored { return !excluded(path) }
            let skipped = excluded(path) || ignored()
            return onlyIgnored ? skipped : !skipped
        }
        func isDirectory(_ path: String) -> Bool {
            var info = stat()
            return lstat(workdir + path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }

        var matcher: OpaquePointer?
        defer { git_pathspec_free(matcher) }
        if !specs.isEmpty {
            try GitPathspec.withStrArray(specs) { array in
                try lg2Check(git_pathspec_new(&matcher, array), "invalid pathspec")
            }
        }
        func selected(_ path: String) -> Bool {
            let path = path.hasSuffix("/") ? String(path.dropLast()) : path
            return matcher.map { git_pathspec_matches_path($0, 0, path) != 0 } ?? true
        }
        func isGlob(_ spec: String) -> Bool { spec.contains(where: { "*?[".contains($0) }) }
        // A directory goes as a whole with -d, or when a pathspec matches it.
        func removableWhole(_ directory: String) -> Bool {
            operands.isEmpty ? parsed.has("d") : selected(directory)
        }
        // Nested repositories are reported and left alone.
        var skipped: Set<String> = []

        /// What may go below an untracked directory: the directory itself when
        /// nothing under it has to stay, otherwise the entries that qualify.
        func sweep(_ directory: String) -> [String] {
            if !removeIgnored, !onlyIgnored, isIgnored(directory) { return [] }
            guard let children = try? manager.contentsOfDirectory(atPath: workdir + directory) else { return [] }
            if children.isEmpty {
                return removableWhole(directory) && selected(directory)
                    && wanted(directory, ignored: isIgnored(directory)) ? [directory] : []
            }
            var removable: [String] = []
            var keepsSomething = false
            for child in children.sorted() {
                let path = directory + child
                if isDirectory(path) {
                    if manager.fileExists(atPath: workdir + path + "/.git") {
                        skipped.insert(path)
                        keepsSomething = true
                        continue
                    }
                    let below = sweep(path + "/")
                    if below != [path + "/"] { keepsSomething = true }
                    removable += below
                } else if selected(path), wanted(path, ignored: isIgnored(path)) {
                    removable.append(path)
                } else {
                    keepsSomething = true
                }
            }
            return keepsSomething || !removableWhole(directory) ? removable : [directory]
        }

        var status = git_status_options()
        git_status_options_init(&status, UInt32(GIT_STATUS_OPTIONS_VERSION))
        status.show = GIT_STATUS_SHOW_WORKDIR_ONLY
        status.flags = GIT_STATUS_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_SORT_CASE_SENSITIVELY.rawValue
        if removeIgnored || onlyIgnored { status.flags |= GIT_STATUS_INCLUDE_IGNORED.rawValue }

        // The pathspec is applied here: status does not report an untracked
        // directory for a path that lies inside it.
        var targets: [String] = []
        var list: OpaquePointer?
        try lg2Check(git_status_workdir(&list, repo, &status), "failed to read working tree")
        defer { git_status_free(list) }
        for position in 0..<git_status_entrycount(list) {
            guard let entry = git_status_byindex(list, position)?.pointee,
                  let path = entry.index_to_workdir?.pointee.new_file.path.map({ String(cString: $0) }) else { continue }
            let ignored = entry.status.rawValue & GIT_STATUS_IGNORED.rawValue != 0
            let untracked = entry.status.rawValue & GIT_STATUS_WORKDIR_NEW.rawValue != 0
            guard untracked || ignored else { continue }
            guard path.hasSuffix("/") else {
                if selected(path), wanted(path, ignored: ignored) { targets.append(path) }
                continue
            }
            // Directories go with -d, or when a pathspec reaches into them.
            let reached = selected(path) || specs.contains { $0.hasPrefix(path) || isGlob($0) }
            guard operands.isEmpty ? parsed.has("d") : reached else { continue }
            if manager.fileExists(atPath: workdir + path + ".git") {
                skipped.insert(String(path.dropLast()))
                continue
            }
            // Its contents are checked one by one: ignored files stay.
            targets += sweep(path)
        }

        var failed = false
        for target in (targets + skipped).sorted() {
            let shown = GitPathspec.display(target, prefix: prefix)
            if skipped.contains(target) {
                output("\(dryRun ? "Would skip" : "Skipping") repository \(shown)\r\n")
                continue
            }
            if dryRun {
                output("Would remove \(shown)\r\n")
                continue
            }
            do {
                try manager.removeItem(atPath: workdir + target)
                if !parsed.has("quiet") { output("Removing \(shown)\r\n") }
            } catch {
                GitDiagnostics.write("warning: failed to remove \(shown): \(error.localizedDescription)\r\n", fallback: output)
                failed = true
            }
        }
        return failed ? 1 : 0
    }
}

#endif
