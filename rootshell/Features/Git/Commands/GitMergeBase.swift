#if !targetEnvironment(macCatalyst)

import Foundation

/// `git merge-base`: find the best common ancestors for a merge.
enum GitMergeBase: GitSubcommand {
    static var helpText: String {
        """
        usage: git merge-base [-a | --all] <commit> <commit>...\r
               git merge-base --is-ancestor <commit> <commit>\r
               git merge-base --octopus <commit>...\r
        \r
            Find as good common ancestors as possible for a merge\r

        """
    }

    private static let options = GitOptions(["a|all", "is-ancestor", "octopus", "independent", "fork-point"])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["independent", "fork-point"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git merge-base --\(unsupported) is not supported in this build")
        }
        var oids = try (parsed.positional + parsed.paths).map { spec -> git_oid in
            guard GitRevisions.isRevision(repo: repo, spec) else {
                throw GitError.invalidArguments("Not a valid object name \(spec)")
            }
            return try GitRevisions.oid(repo: repo, spec)
        }

        if parsed.has("is-ancestor") {
            guard oids.count == 2 else { throw GitError.usage("") }
            return GitRefs.isAncestor(repo: repo, oids[0], of: oids[1]) ? 0 : 1
        }
        guard oids.count >= 2 else { throw GitError.usage("") }

        if parsed.has("all") {
            var bases = git_oidarray()
            guard git_merge_bases_many(&bases, repo, oids.count, &oids) == 0 else { return 1 }
            defer { git_oidarray_dispose(&bases) }
            for index in 0..<bases.count { output("\(oidFullString(&bases.ids[index]))\r\n") }
            return 0
        }
        var base = git_oid()
        let result = parsed.has("octopus") ? git_merge_base_octopus(&base, repo, oids.count, &oids)
            : git_merge_base_many(&base, repo, oids.count, &oids)
        guard result == 0 else { return 1 }
        output("\(oidFullString(&base))\r\n")
        return 0
    }
}

#endif
