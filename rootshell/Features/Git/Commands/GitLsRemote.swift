#if !targetEnvironment(macCatalyst)

import Foundation

/// `git ls-remote`: list references in a remote repository.
enum GitLsRemote: GitSubcommand {
    static var helpText: String {
        """
        usage: git ls-remote [--heads] [--tags] [--refs] [-q] [--exit-code] [--symref]\r
                             [<repository> [<patterns>...]]\r
        \r
            List references in a remote repository\r
        \r
        Options:\r
            -h, --heads, --branches  Limit to refs/heads\r
            -t, --tags               Limit to refs/tags\r
            --refs                   Do not show HEAD or peeled tags\r
            --symref                 Show what HEAD points at\r
            --exit-code              Exit with status 2 when nothing matches\r
            -q, --quiet              Do not print the remote URL\r

        """
    }

    private static let options = GitOptions([
        "h|heads|b|branches", "t|tags", "refs", "symref", "exit-code", "q|quiet", "get-url", "sort=",
        "o|server-option=", "upload-pack=",
    ])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try options.parse(args)
        var names = parsed.positional + parsed.paths
        let location = names.isEmpty ? nil : names.removeFirst()

        var remote: OpaquePointer?
        if let repo {
            guard let name = location ?? GitRemoteSupport.defaultRemote(repo: repo) else {
                throw GitError.invalidArguments("No remote configured to list refs from.")
            }
            remote = try GitRemoteSupport.open(repo: repo, name).remote
        } else {
            guard let location else { throw GitError.invalidArguments("No remote configured to list refs from.") }
            try lg2Check(git_remote_create_detached(&remote, location), "failed to open '\(location)'")
        }
        defer { git_remote_free(remote) }
        let url = git_remote_url(remote).map { String(cString: $0) } ?? ""
        if parsed.has("get-url") {
            output("\(url)\r\n")
            return 0
        }

        var connect = git_remote_connect_options()
        git_remote_connect_options_init(&connect, UInt32(GIT_REMOTE_CONNECT_OPTIONS_VERSION))
        guard git_remote_connect_ext(remote, GIT_DIRECTION_FETCH, &connect) == 0 else {
            throw GitRemoteSupport.transportFailure(url)
        }
        defer { git_remote_disconnect(remote) }
        var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
        var count = 0
        try lg2Check(git_remote_ls(&heads, &count, remote), "failed to list remote refs")

        // git names the remote it defaulted to.
        if location == nil, !parsed.has("quiet") {
            GitDiagnostics.write("From \(url)\r\n", fallback: output)
        }

        var out = GitOutput(write: output)
        var shown = 0
        for index in 0..<count {
            guard let head = heads?[index]?.pointee, let raw = head.name else { continue }
            let name = String(cString: raw)
            let isBranch = name.hasPrefix("refs/heads/")
            let isTag = name.hasPrefix("refs/tags/")
            if parsed.has("branches") || parsed.has("tags") {
                guard (parsed.has("branches") && isBranch) || (parsed.has("tags") && isTag) else { continue }
            }
            if parsed.has("refs"), name == "HEAD" || name.hasSuffix("^{}") { continue }
            // A pattern matches whole trailing path components, as in git.
            if !names.isEmpty, !names.contains(where: { pattern in
                name == pattern || name.hasSuffix("/" + pattern) || fnmatch("*/" + pattern, "/" + name, 0) == 0
            }) { continue }

            if parsed.has("symref"), let target = head.symref_target {
                out.line("ref: \(String(cString: target))\t\(name)")
            }
            var oid = head.oid
            out.line("\(oidFullString(&oid))\t\(name)")
            shown += 1
        }
        out.flush()
        return parsed.has("exit-code") && shown == 0 ? 2 : 0
    }
}

#endif
