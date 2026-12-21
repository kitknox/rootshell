#if !targetEnvironment(macCatalyst)

import Foundation

/// `git cherry-pick`: apply the changes introduced by existing commits.
enum GitCherryPick: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git cherry-pick [<options>] <commit>...\r
               git cherry-pick (--continue | --skip | --abort | --quit)\r
        \r
            Apply the changes introduced by some existing commits\r
        \r
        Options:\r
            -n, --no-commit      Apply changes without committing\r
            -x                   Append "(cherry picked from commit ...)" to the message\r
            -m, --mainline <n>   Parent number to diff against for a merge commit\r
            -s, --signoff        Add a Signed-off-by trailer\r
            -X <option>          Merge strategy option (ours, theirs, ...)\r
            --allow-empty        Keep commits that become empty\r
            --continue           Resume after resolving conflicts\r
            --skip               Skip the current commit and continue\r
            --abort              Cancel and return to the starting point\r

        """
    }

    private static let options = GitOptions(GitSequencer.optionSpec + ["x", "r", "ff"])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        return try GitSequencer.run(kind: .cherryPick, repo: repo, workingDirectory: workingDirectory,
                                    parsed: try options.parse(args), cols: cols, output: output)
    }
}

#endif
