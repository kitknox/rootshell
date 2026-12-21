#if !targetEnvironment(macCatalyst)

import Foundation

/// `git init`: create an empty Git repository or reinitialize an existing one.
enum GitInit: GitSubcommand {
    static var helpText: String {
        """
        usage: git init [-q | --quiet] [--bare] [-b <branch-name>] [<directory>]\r
        \r
            Create an empty Git repository or reinitialize an existing one\r
        \r
        Options:\r
            --bare                   Create a bare repository\r
            -b, --initial-branch <name>\r
                                     Name of the first branch\r
            -q, --quiet              Be quiet\r

        """
    }

    private static let options = GitOptions(["bare", "b|initial-branch=", "q|quiet", "template=", "shared=?",
                                             "separate-git-dir=", "object-format=", "ref-format="])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try options.parse(args)
        if parsed.has("separate-git-dir") {
            throw GitError.invalidArguments("git init --separate-git-dir is not supported in this build")
        }
        let names = parsed.positional + parsed.paths
        guard names.count <= 1 else { throw GitError.usage("") }
        let base = GitDiagnostics.workingDirectory ?? FileManager.default.currentDirectoryPath
        let target = names.first ?? "."
        let path = target.hasPrefix("/") ? target : ((base as NSString).appendingPathComponent(target) as NSString).standardizingPath
        let bare = parsed.has("bare")
        let existed = FileManager.default.fileExists(atPath: bare ? path + "/HEAD" : path + "/.git/HEAD")

        var initOptions = git_repository_init_options()
        git_repository_init_options_init(&initOptions, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION))
        initOptions.flags = GIT_REPOSITORY_INIT_MKPATH.rawValue | (bare ? GIT_REPOSITORY_INIT_BARE.rawValue : 0)

        var created: OpaquePointer?
        let result: Int32 = (parsed.value("initial-branch") ?? "").withCString { branch in
            if parsed.has("initial-branch") { initOptions.initial_head = branch }
            return git_repository_init_ext(&created, path, &initOptions)
        }
        try lg2Check(result, "failed to initialize repository")
        defer { git_repository_free(created) }

        if !parsed.has("quiet") {
            let location = git_repository_path(created).map { String(cString: $0) } ?? path
            output("\(existed ? "Reinitialized existing" : "Initialized empty") Git repository in \(location)\r\n")
        }
        return 0
    }
}

#endif
