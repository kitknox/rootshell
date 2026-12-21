#if !targetEnvironment(macCatalyst)

import Foundation

/// `git switch`: switch branches.
enum GitSwitch: GitSubcommand {
    static var helpText: String {
        """
        usage: git switch [<options>] <branch>\r
               git switch [<options>] --detach [<start-point>]\r
               git switch [<options>] (-c | -C) <new-branch> [<start-point>]\r
               git switch [<options>] --orphan <new-branch>\r
        \r
            Switch branches\r
        \r
        Options:\r
            -c, --create <branch>        Create and switch to a new branch\r
            -C, --force-create <branch>  Create or reset and switch to a branch\r
            -d, --detach                 Detach HEAD at the named commit\r
            --orphan <branch>            Start a new branch with no history\r
            -t, --track                  Set up tracking for the new branch\r
            --no-guess                   Do not create a branch from a remote of the same name\r
            -f, --discard-changes        Throw away local modifications\r
            -q, --quiet                  Suppress progress reporting\r
            -                            The branch checked out before this one\r

        """
    }

    private static let options = GitOptions([
        "c|create=", "C|force-create=", "d|detach", "orphan=", "f|force|discard-changes", "t|track=?",
        "no-track", "guess", "no-guess", "q|quiet", "m|merge", "progress", "no-progress", "conflict=",
        "recurse-submodules=?", "no-recurse-submodules", "ignore-other-worktrees",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["merge", "conflict"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git switch --\(unsupported) is not supported in this build")
        }
        let names = parsed.positional + parsed.paths
        guard names.count <= 1 else {
            throw GitError.invalidArguments("only one reference expected")
        }

        var request = GitHeadSwitch.Request()
        request.target = names.first
        request.create = parsed.value("force-create") ?? parsed.value("create")
        request.forceCreate = parsed.has("force-create")
        request.orphan = parsed.value("orphan")
        request.detach = parsed.has("detach")
        request.force = parsed.has("discard-changes")
        request.track = parsed.has("track") ? true : (parsed.has("no-track") ? false : nil)
        request.guess = parsed.toggle("guess", off: "no-guess", default: true)
        request.quiet = parsed.has("quiet")
        request.orphanStartsEmpty = true
        if request.detach, request.target == nil { request.target = "HEAD" }
        if request.target == nil, request.create == nil, request.orphan == nil {
            throw GitError.invalidArguments("missing branch or commit argument")
        }

        switch try GitHeadSwitch.run(repo: repo, request: request, output: output) {
        case .done(let code): return code
        case .notARevision: throw GitError.invalidArguments("invalid reference: \(names.first ?? "")")
        }
    }
}

#endif
