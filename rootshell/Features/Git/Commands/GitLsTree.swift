#if !targetEnvironment(macCatalyst)

import Foundation

/// `git ls-tree`: list the contents of a tree object.
enum GitLsTree: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git ls-tree [<options>] <tree-ish> [<path>...]\r
        \r
            List the contents of a tree object\r
        \r
        Options:\r
            -r                   Recurse into subtrees\r
            -t                   Show trees when recursing\r
            -d                   Only show trees\r
            -l, --long           Include object size\r
            --name-only          List only file names\r
            --object-only        List only object names\r
            --full-name          Show paths from the top of the tree\r
            --full-tree          Do not limit the listing to the current directory\r
            --abbrev[=<n>]       Abbreviate object names\r
            -z                   Terminate entries with NUL\r

        """
    }

    private static let options = GitOptions(["r", "t", "d", "l|long", "name-status|name-only", "object-only",
                                             "full-name", "full-tree", "abbrev=?", "z", "format="])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        var words = parsed.positional + parsed.paths
        guard !words.isEmpty else { throw GitError.usage("") }
        let spec = words.removeFirst()
        guard GitRevisions.isRevision(repo: repo, spec) else {
            throw GitError.invalidArguments("Not a valid object name \(spec)")
        }
        let tree = try GitRevisions.tree(repo: repo, spec)
        defer { git_tree_free(tree) }

        let wholeTree = parsed.has("full-tree")
        let prefix = wholeTree ? [] : GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        let displayPrefix = parsed.has("full-name") ? [] : prefix
        // Paths narrow the listing; a directory named outright is shown, one
        // named with a trailing slash is opened.
        var wanted: [(path: String, open: Bool)] = try words.map { word in
            let path = wholeTree ? word.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                : try GitPathspec.literal(repo: repo, workingDirectory: workingDirectory, path: word)
            return (path, word.hasSuffix("/") || word == ".")
        }
        if wanted.isEmpty, !prefix.isEmpty { wanted = [(prefix.joined(separator: "/"), true)] }
        let end = parsed.has("z") ? "\0" : "\r\n"
        let abbrev = parsed.has("abbrev") ? Int(parsed.value("abbrev") ?? "7") ?? 7 : nil
        var out = GitOutput(write: output)

        func emit(_ entry: OpaquePointer, path: String) {
            let type = git_tree_entry_type(entry)
            if parsed.has("d"), type != GIT_OBJECT_TREE { return }
            let shown = GitPathspec.display(path, prefix: displayPrefix)
            let id = git_tree_entry_id(entry)!
            let hash = abbrev.map { oidShortString(id, length: max($0, 4)) } ?? oidFullString(id)
            if parsed.has("name-only") {
                out.raw(shown + end)
            } else if parsed.has("object-only") {
                out.raw(hash + end)
            } else {
                let mode = String(git_tree_entry_filemode_raw(entry).rawValue, radix: 8)
                var line = String(repeating: "0", count: max(6 - mode.count, 0)) + mode
                line += " \(git_object_type2string(type).map { String(cString: $0) } ?? "") \(hash)"
                if parsed.has("long") {
                    var size = "-"
                    var blob: OpaquePointer?
                    if type == GIT_OBJECT_BLOB, git_blob_lookup(&blob, repo, id) == 0 {
                        size = "\(git_blob_rawsize(blob))"
                        git_blob_free(blob)
                    }
                    line += " " + String(repeating: " ", count: max(7 - size.count, 0)) + size
                }
                out.raw(line + "\t" + shown + end)
            }
        }

        func walk(_ tree: OpaquePointer, base: String) {
            for index in 0..<git_tree_entrycount(tree) {
                guard let entry = git_tree_entry_byindex(tree, index) else { continue }
                let path = base + String(cString: git_tree_entry_name(entry))
                let isTree = git_tree_entry_type(entry) == GIT_OBJECT_TREE
                // Keep entries on the way to, at, or below a wanted path.
                let onPath = wanted.contains { $0.path.hasPrefix(path + "/") }
                let named = wanted.contains { $0.path == path }
                let below = wanted.isEmpty || wanted.contains { path.hasPrefix($0.path + "/") && ($0.open || parsed.has("r")) }
                guard onPath || named || below else { continue }
                let descend = isTree && (onPath || parsed.has("r") || wanted.contains { $0.path == path && $0.open })
                if !descend || (parsed.has("t") && (named || below)) || (parsed.has("d") && (named || below)) {
                    if named || below { emit(entry, path: path) }
                }
                if descend {
                    var subtree: OpaquePointer?
                    if git_tree_lookup(&subtree, repo, git_tree_entry_id(entry)) == 0, let subtree {
                        walk(subtree, base: path + "/")
                        git_tree_free(subtree)
                    }
                }
            }
        }
        walk(tree, base: "")
        out.flush()
        return 0
    }
}

#endif
