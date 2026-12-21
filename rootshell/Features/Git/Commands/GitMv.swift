#if !targetEnvironment(macCatalyst)

import Foundation

/// `git mv`: move or rename a file, a directory, or a symlink.
enum GitMv: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git mv [<options>] <source>... <destination>\r
        \r
            Move or rename a file, a directory, or a symlink\r
        \r
        Options:\r
            -f, --force          Force move/rename even if target exists\r
            -k                   Skip move/rename errors\r
            -n, --dry-run        Dry run\r
            -v, --verbose        Be verbose\r

        """
    }

    private static let options = GitOptions(["f|force", "k", "n|dry-run", "v|verbose", "sparse"])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let operands = parsed.positional + parsed.paths
        guard operands.count >= 2 else {
            throw GitError.usage("")
        }
        guard let workdirC = git_repository_workdir(repo) else {
            throw GitError.invalidArguments("this operation must be run in a work tree")
        }
        let workdir = String(cString: workdirC)
        let manager = FileManager.default
        let force = parsed.has("force")
        let skipErrors = parsed.has("k")
        let dryRun = parsed.has("dry-run")

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        guard let index else { throw GitError.libgit2(code: -1, message: "index is nil", detail: "", extra: nil) }
        defer { git_index_free(index) }

        let destination = try GitPathspec.literal(repo: repo, workingDirectory: workingDirectory, path: operands.last!)
        var isDirectory: ObjCBool = false
        let destinationIsDirectory = manager.fileExists(atPath: workdir + destination, isDirectory: &isDirectory)
            && isDirectory.boolValue
        let sources = operands.dropLast()
        if sources.count > 1 && !destinationIsDirectory {
            throw GitError.invalidArguments("destination '\(operands.last!)' is not a directory")
        }

        for operand in sources {
            let source = try GitPathspec.literal(repo: repo, workingDirectory: workingDirectory, path: operand)
            var target = destination
            if destinationIsDirectory || operands.last!.hasSuffix("/") {
                target = destination.isEmpty ? (source as NSString).lastPathComponent
                    : destination + "/" + (source as NSString).lastPathComponent
            }
            func fail(_ reason: String) throws {
                if skipErrors { return }
                throw GitError.invalidArguments("\(reason), source=\(source), destination=\(target)")
            }

            var sourceIsDirectory: ObjCBool = false
            guard (try? manager.attributesOfItem(atPath: workdir + source)) != nil,
                  manager.fileExists(atPath: workdir + source, isDirectory: &sourceIsDirectory) || true else {
                try fail("bad source")
                continue
            }
            // Every tracked path under a directory moves with it.
            let tracked: [String]
            if sourceIsDirectory.boolValue {
                tracked = (0..<git_index_entrycount(index)).compactMap { position in
                    guard let path = git_index_get_byindex(index, position)?.pointee.path else { return nil }
                    let name = String(cString: path)
                    return name.hasPrefix(source + "/") ? name : nil
                }
                if tracked.isEmpty {
                    try fail("source directory is empty")
                    continue
                }
            } else {
                guard git_index_get_bypath(index, source, 0) != nil else {
                    if git_index_find_prefix(nil, index, source) == 0 || git_index_has_conflicts(index) != 0 {
                        try fail("conflicted")
                    } else {
                        try fail("not under version control")
                    }
                    continue
                }
                tracked = [source]
            }
            if source == target || target.hasPrefix(source + "/") {
                try fail("can not move directory into itself")
                continue
            }
            var existing = stat()
            if lstat(workdir + target, &existing) == 0 {
                guard force else {
                    try fail("destination exists")
                    continue
                }
                // -f replaces a file or a link with a file, never a directory.
                guard !sourceIsDirectory.boolValue else {
                    try fail("destination already exists")
                    continue
                }
                guard existing.st_mode & S_IFMT != S_IFDIR else {
                    try fail("Cannot overwrite")
                    continue
                }
            }

            if dryRun { output("Checking rename of '\(source)' to '\(target)'\r\n") }
            if parsed.has("verbose") || dryRun {
                output("Renaming \(source) to \(target)\r\n")
            }
            guard !dryRun else { continue }

            do {
                let parent = ((workdir + target) as NSString).deletingLastPathComponent
                try manager.createDirectory(atPath: parent, withIntermediateDirectories: true)
            } catch {
                throw GitError.invalidArguments("renaming '\(source)' failed: \(error.localizedDescription)")
            }
            // rename(2) replaces an existing file in one step, so a failed move loses nothing.
            guard rename(workdir + source, workdir + target) == 0 else {
                throw GitError.invalidArguments("renaming '\(source)' failed: \(String(cString: strerror(errno)))")
            }

            // Carry the staged entry over unchanged; content edits stay unstaged.
            for path in tracked {
                let moved = target + path.dropFirst(source.count)
                guard let entry = git_index_get_bypath(index, path, 0) else { continue }
                var copy = entry.pointee
                try moved.withCString { name in
                    copy.path = name
                    try lg2Check(git_index_add(index, &copy), "failed to add '\(moved)' to index")
                }
                try lg2Check(git_index_remove_bypath(index, path), "failed to update index")
            }
        }

        if !dryRun {
            try lg2Check(git_index_write(index), "failed to write index")
        }
        return 0
    }
}

#endif
