#if !targetEnvironment(macCatalyst)

import Foundation

/// `git revert`: create commits that undo earlier ones.
enum GitRevert: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git revert [<options>] <commit>...\r
               git revert (--continue | --skip | --abort | --quit)\r
        \r
            Revert some existing commits\r
        \r
        Options:\r
            -n, --no-commit      Apply changes without committing\r
            -m, --mainline <n>   Parent number to revert to for a merge commit\r
            -s, --signoff        Add a Signed-off-by trailer\r
            -X <option>          Merge strategy option (ours, theirs, ...)\r
            --continue           Resume after resolving conflicts\r
            --skip               Skip the current commit and continue\r
            --abort              Cancel and return to the starting point\r

        """
    }

    private static let options = GitOptions(GitSequencer.optionSpec)

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        return try GitSequencer.run(kind: .revert, repo: repo, workingDirectory: workingDirectory,
                                    parsed: try options.parse(args), cols: cols, output: output)
    }
}

#endif
