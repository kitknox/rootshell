#if !targetEnvironment(macCatalyst)

import Foundation

/// `git cat-file`: provide contents or details of repository objects.
enum GitCatFile: GitSubcommand {
    static var helpText: String {
        """
        usage: git cat-file (-t | -s | -e | -p) <object>\r
               git cat-file <type> <object>\r
        \r
            Provide contents or details of repository objects\r
        \r
        Options:\r
            -t                   Show the object type\r
            -s                   Show the object size\r
            -e                   Exit with zero status if the object exists\r
            -p                   Pretty-print the object's content\r

        """
    }

    private static let options = GitOptions(["t", "s", "e", "p", "textconv", "filters", "batch=?", "batch-check=?",
                                             "batch-command=?", "allow-unknown-type", "buffer", "follow-symlinks"])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["batch", "batch-check", "batch-command"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git cat-file --\(unsupported) is not supported in this build")
        }
        let names = parsed.positional + parsed.paths
        let mode = ["t", "s", "e", "p"].first(where: parsed.has)
        guard names.count == (mode == nil ? 2 : 1) else { throw GitError.usage("") }
        let spec = names.last!

        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, spec) == 0, var found = object else {
            throw GitError.invalidArguments("Not a valid object name \(spec)")
        }
        defer { git_object_free(found) }
        if mode == "e" { return 0 }

        // `cat-file commit v1.0` peels the tag to the requested type.
        if mode == nil {
            let wanted = git_object_string2type(names[0])
            guard wanted != GIT_OBJECT_INVALID else {
                throw GitError.invalidArguments("invalid object type \"\(names[0])\"")
            }
            if git_object_type(found) != wanted {
                var peeled: OpaquePointer?
                guard git_object_peel(&peeled, found, wanted) == 0, let peeled else {
                    throw GitError.invalidArguments("git cat-file \(spec): bad file")
                }
                git_object_free(found)
                found = peeled
            }
        }

        var database: OpaquePointer?
        try lg2Check(git_repository_odb(&database, repo), "failed to open object database")
        defer { git_odb_free(database) }
        var raw: OpaquePointer?
        try lg2Check(git_odb_read(&raw, database, git_object_id(found)), "failed to read object")
        defer { git_odb_object_free(raw) }
        let type = git_object_type(found)
        let size = git_odb_object_size(raw)

        switch mode {
        case "t":
            output("\(git_object_type2string(type).map { String(cString: $0) } ?? "")\r\n")
        case "s":
            output("\(size)\r\n")
        default:
            if type == GIT_OBJECT_TREE, mode == "p" {
                var out = GitOutput(write: output)
                for index in 0..<git_tree_entrycount(found) {
                    guard let entry = git_tree_entry_byindex(found, index) else { continue }
                    let mode = String(git_tree_entry_filemode_raw(entry).rawValue, radix: 8)
                    let kind = git_object_type2string(git_tree_entry_type(entry)).map { String(cString: $0) } ?? ""
                    out.line(String(repeating: "0", count: max(6 - mode.count, 0)) + mode
                        + " \(kind) \(oidFullString(git_tree_entry_id(entry)))\t\(String(cString: git_tree_entry_name(entry)))")
                }
                out.flush()
            } else {
                // Commits, tags and blobs are shown exactly as stored.
                GitDiagnostics.writeRaw(UnsafeRawBufferPointer(start: git_odb_object_data(raw), count: size), fallback: output)
            }
        }
        return 0
    }
}

#endif
