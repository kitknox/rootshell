#if !targetEnvironment(macCatalyst)

import Foundation

/// `git hash-object`: compute an object id, optionally storing the object.
enum GitHashObject: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git hash-object [-t <type>] [-w] [--] <file>...\r
        \r
            Compute object ID and optionally create an object from a file\r

        """
    }

    private static let options = GitOptions(["t=", "w", "stdin", "stdin-paths", "path=", "no-filters", "literally"])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try options.parse(args)
        for unsupported in ["stdin", "stdin-paths"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git hash-object --\(unsupported) is not supported in this build")
        }
        let type = git_object_string2type(parsed.value("t") ?? "blob")
        guard type != GIT_OBJECT_INVALID else {
            throw GitError.invalidArguments("invalid object type \"\(parsed.value("t") ?? "")\"")
        }
        let files = parsed.positional + parsed.paths
        guard !files.isEmpty else { throw GitError.usage("") }
        let base = workingDirectory ?? FileManager.default.currentDirectoryPath

        for file in files {
            let path = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            guard let data = GitPathspec.readFile(path) else {
                throw GitError.invalidArguments("could not open '\(file)' for reading: No such file or directory")
            }
            var oid = git_oid()
            try data.withUnsafeBytes { bytes in
                if parsed.has("w") {
                    guard let repo else { throw GitError.notARepository }
                    var database: OpaquePointer?
                    try lg2Check(git_repository_odb(&database, repo), "failed to open object database")
                    defer { git_odb_free(database) }
                    try lg2Check(git_odb_write(&oid, database, bytes.baseAddress, bytes.count, type), "failed to write object")
                } else {
                    try lg2Check(git_odb_hash(&oid, bytes.baseAddress, bytes.count, type), "failed to hash object")
                }
            }
            output("\(oidFullString(&oid))\r\n")
        }
        return 0
    }
}

#endif
