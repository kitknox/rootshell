#if !targetEnvironment(macCatalyst)

import Foundation

/// `git symbolic-ref`: read, modify and delete symbolic refs.
enum GitSymbolicRef: GitSubcommand {
    static var helpText: String {
        """
        usage: git symbolic-ref [-m <reason>] <name> <ref>\r
               git symbolic-ref [-q] [--short] <name>\r
               git symbolic-ref --delete [-q] <name>\r
        \r
            Read, modify and delete symbolic refs\r

        """
    }

    private static let options = GitOptions(["q|quiet", "short", "d|delete", "m=", "no-recurse", "recurse"])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let names = parsed.positional + parsed.paths
        guard let name = names.first, names.count <= 2 else { throw GitError.usage("") }

        if names.count == 2 {
            guard names[1].hasPrefix("refs/") || name != "HEAD" else {
                throw GitError.invalidArguments("Refusing to point HEAD outside of refs/")
            }
            var created: OpaquePointer?
            try lg2Check(git_reference_symbolic_create(&created, repo, name, names[1], 1, parsed.value("m")),
                         "failed to update \(name)")
            git_reference_free(created)
            return 0
        }

        var reference: OpaquePointer?
        guard git_reference_lookup(&reference, repo, name) == 0, let reference else {
            if parsed.has("quiet") { return 1 }
            throw GitError.invalidArguments("No such ref: \(name)")
        }
        defer { git_reference_free(reference) }
        guard let target = git_reference_symbolic_target(reference).map({ String(cString: $0) }) else {
            if parsed.has("quiet") { return 1 }
            throw GitError.invalidArguments("ref \(name) is not a symbolic ref")
        }
        if parsed.has("delete") {
            guard name != "HEAD" else { throw GitError.invalidArguments("deleting 'HEAD' is not allowed") }
            try lg2Check(git_reference_delete(reference), "failed to delete \(name)")
            return 0
        }
        output("\(parsed.has("short") ? GitWorktreeStatus.shortRefName(target) : target)\r\n")
        return 0
    }
}

#endif
