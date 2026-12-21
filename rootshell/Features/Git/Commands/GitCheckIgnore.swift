#if !targetEnvironment(macCatalyst)

import Foundation

/// `git check-ignore`: report which paths the ignore rules exclude.
enum GitCheckIgnore: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git check-ignore [-q] [-n] [--no-index] <pathname>...\r
        \r
            Debug gitignore / exclude files\r

        """
    }

    private static let options = GitOptions(["q|quiet", "v|verbose", "n|non-matching", "no-index", "z", "stdin"])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        if parsed.has("stdin") { throw GitError.invalidArguments("git check-ignore --stdin is not supported in this build") }
        let operands = parsed.positional + parsed.paths
        guard !operands.isEmpty else { throw GitError.invalidArguments("no path specified") }
        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }

        var found = false
        for operand in operands {
            let path = try GitPathspec.literal(repo: repo, workingDirectory: workingDirectory, path: operand)
            var ignored: Int32 = 0
            try lg2Check(git_ignore_path_is_ignored(&ignored, repo, path), "failed to check '\(operand)'")
            // A tracked file is never reported, whatever the rules say.
            let tracked = !parsed.has("no-index") && git_index_get_bypath(index, path, 0) != nil
            if ignored != 0 && !tracked {
                found = true
                if !parsed.has("quiet") { output("\(operand)\(parsed.has("z") ? "\0" : "\r\n")") }
            } else if parsed.has("non-matching"), parsed.has("verbose"), !parsed.has("quiet") {
                output("::\t\(operand)\r\n")
            }
        }
        return found ? 0 : 1
    }
}

#endif
