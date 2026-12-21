#if !targetEnvironment(macCatalyst)

import Foundation

/// `git clone`: clone a repository with progress display.
enum GitClone: GitProgressSubcommand {
    static var helpText: String {
        """
        usage: git clone [<options>] [--] <repository> [<directory>]\r
        \r
            Clone a repository into a new directory\r
        \r
        Options:\r
            -b, --branch <name>  Check out <name> instead of the remote's HEAD\r
            -o, --origin <name>  Use <name> instead of 'origin' for the remote\r
            --depth <n>          Shallow clone with <n> commits of history\r
            --bare               Create a bare repository\r
            -n, --no-checkout    Don't check out a working tree\r
            --no-tags            Don't fetch tags\r
            -q, --quiet          Suppress status and progress output\r
            --progress           Force progress output\r
            --no-progress        Suppress progress output\r

        """
    }

    private static let options = GitOptions([
        "bare", "depth=", "b|branch=", "o|origin=", "n|no-checkout", "single-branch", "no-single-branch",
        "q|quiet", "v|verbose", "progress", "no-progress", "mirror", "no-tags", "tags", "l|local",
        "no-hardlinks", "s|shared", "recurse-submodules=?", "recursive", "shallow-submodules",
        "no-shallow-submodules", "j|jobs=", "filter=", "c|config=", "template=", "4|ipv4", "6|ipv6",
        "sparse", "also-filter-submodules", "shallow-since=", "reject-shallow", "no-reject-shallow",
    ])

    static func run(
        repo: OpaquePointer?,
        args: [String],
        cols: UInt16,
        output: @escaping @Sendable (String) -> Void,
        statusOutput: @escaping @Sendable (String) -> Void,
        progressDefault: Bool
    ) throws -> Int32 {
        let parsed = try options.parse(args)
        for unsupported in ["mirror", "filter", "sparse"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git clone --\(unsupported) is not supported in this build")
        }
        var progress = GitProgressControl()
        for option in parsed.options where ["quiet", "progress", "no-progress"].contains(option.name) {
            _ = progress.consume("--" + option.name)
        }
        let names = parsed.positional + parsed.paths
        guard let url = names.first else {
            throw GitError.invalidArguments("You must specify a repository to clone.")
        }
        guard names.count <= 2 else { throw GitError.invalidArguments("Too many arguments.") }
        let bare = parsed.has("bare")
        guard var path = names.count > 1 ? names[1] : defaultDirectory(from: url) else {
            throw GitError.invalidArguments("could not determine directory name")
        }
        if bare, names.count == 1, !path.hasSuffix(".git") { path += ".git" }

        // Resolve against the shell directory, not the process's.
        let base = GitDiagnostics.workingDirectory ?? FileManager.default.currentDirectoryPath
        let destination = path.hasPrefix("/") ? path : (base as NSString).appendingPathComponent(path)
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: destination), !existing.isEmpty {
            throw GitError.invalidArguments("destination path '\(path)' already exists and is not an empty directory.")
        }
        // A relative path names a local repository next to the shell directory.
        var source = url
        if !url.contains(":"), !url.hasPrefix("/") {
            source = ((base as NSString).appendingPathComponent(url) as NSString).standardizingPath
        }
        if !source.contains(":"), !FileManager.default.fileExists(atPath: source) {
            throw GitError.invalidArguments("repository '\(url)' does not exist")
        }

        if !progress.quiet {
            statusOutput(bare ? "Cloning into bare repository '\(path)'...\r\n" : "Cloning into '\(path)'...\r\n")
        }

        var cloneOpts = git_clone_options()
        git_clone_options_init(&cloneOpts, UInt32(GIT_CLONE_OPTIONS_VERSION))
        cloneOpts.bare = bare ? 1 : 0
        if let depth = try parsed.int("depth") {
            guard depth > 0, depth <= Int(Int32.max) else {
                throw GitError.invalidArguments("depth \(depth) is not a positive number")
            }
            cloneOpts.fetch_opts.depth = Int32(depth)
        }
        if parsed.has("no-tags") { cloneOpts.fetch_opts.download_tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE }
        cloneOpts.checkout_opts.checkout_strategy = parsed.has("no-checkout")
            ? GIT_CHECKOUT_NONE.rawValue : GIT_CHECKOUT_SAFE.rawValue

        let reporter = GitProgressReporter(enabled: progress.isEnabled(default: progressDefault), cols: cols,
                                           output: statusOutput)
        let session = GitRemoteSession(reporter: reporter, quiet: progress.quiet, status: statusOutput)
        session.install(into: &cloneOpts.fetch_opts.callbacks)
        cloneOpts.checkout_opts.progress_payload = Unmanaged.passUnretained(session).toOpaque()
        cloneOpts.checkout_opts.progress_cb = { _, completed, total, payload in
            guard let payload, total > 0 else { return 0 }
            Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue().reporter
                .report(phase: "Checkout", current: Int(completed), total: Int(total))
            return 0
        }

        var newRepo: OpaquePointer?
        let branch = parsed.value("branch")
        let origin = parsed.value("origin")
        let result: Int32 = (branch ?? "").withCString { branchName in
            (origin ?? "origin").withCString { originName in
                if branch != nil { cloneOpts.checkout_branch = branchName }
                // libgit2 names the remote "origin" unless a callback creates another.
                _ = originName
                return git_clone(&newRepo, source, destination, &cloneOpts)
            }
        }
        reporter.finish()
        defer { git_repository_free(newRepo) }
        guard result == 0 else {
            // Don't leave a half-made directory behind.
            if (try? FileManager.default.contentsOfDirectory(atPath: destination)) != nil {
                try? FileManager.default.removeItem(atPath: destination)
            }
            throw GitRemoteSupport.transportFailure(url)
        }
        if let origin, origin != "origin", let newRepo {
            var problems = git_strarray()
            git_remote_rename(&problems, newRepo, "origin", origin)
            git_strarray_dispose(&problems)
        }
        if let newRepo, git_repository_is_empty(newRepo) == 1, !progress.quiet {
            statusOutput("warning: You appear to have cloned an empty repository.\r\n")
        }
        return 0
    }

    private static func defaultDirectory(from url: String) -> String? {
        // Extract directory name from URL
        var name = url

        // Remove trailing .git
        if name.hasSuffix(".git") {
            name = String(name.dropLast(4))
        }

        // Remove trailing slash
        if name.hasSuffix("/") {
            name = String(name.dropLast())
        }

        // Get last path component
        if let lastSlash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: lastSlash)...])
        }

        // Handle ssh:// style with ':'
        if let lastColon = name.lastIndex(of: ":") {
            name = String(name[name.index(after: lastColon)...])
        }

        return name.isEmpty ? nil : name
    }

}

func formatBytes(_ bytes: Int) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    if bytes < 1048576 { return "\(bytes / 1024) KB" }
    if bytes < 1073741824 { return String(format: "%.1f MB", Double(bytes) / 1048576.0) }
    return String(format: "%.2f GB", Double(bytes) / 1073741824.0)
}

#endif
