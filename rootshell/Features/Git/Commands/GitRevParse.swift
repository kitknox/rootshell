#if !targetEnvironment(macCatalyst)

import Foundation

/// `git rev-parse`: pick out and massage parameters.
enum GitRevParse: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git rev-parse [<options>] [<arg>...]\r
        \r
            Pick out and massage parameters\r
        \r
        Options:\r
            --verify [-q]            Require exactly one valid object name\r
            --short[=<n>]            Abbreviate object names\r
            --abbrev-ref             Short ref name (HEAD, @{u})\r
            --symbolic-full-name     Full ref name\r
            --default <rev>          Use <rev> when none is given\r
            --sq                     Quote revisions and arguments for the shell, on one line\r
            --sq-quote <arg>...      Only quote the arguments for the shell\r
            --all, --branches, --tags, --remotes\r
                                     Object names of those refs\r
            --git-dir, --absolute-git-dir, --git-common-dir, --git-path <path>\r
            --show-toplevel, --show-prefix, --show-cdup\r
            --is-inside-work-tree, --is-inside-git-dir, --is-bare-repository\r
            --is-shallow-repository, --show-object-format\r

        """
    }

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        // A mode of its own, which works outside a repository.
        if args.first == "--sq-quote" {
            output(args.dropFirst().map { " " + GitQuoting.shell.quote($0) }.joined() + "\r\n")
            return 0
        }
        guard let repo else { throw GitError.notARepository }
        var out = GitOutput(write: output)
        defer { out.flush() }

        var gitDir = git_repository_path(repo).map { String(cString: $0) } ?? ""
        if gitDir.count > 1, gitDir.hasSuffix("/") { gitDir.removeLast() }
        var topLevel = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
        if topLevel.count > 1, topLevel.hasSuffix("/") { topLevel.removeLast() }
        let prefix = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        let shell = GitPathspec.realPath(workingDirectory ?? FileManager.default.currentDirectoryPath)
        /// git prints the directory relative to the shell when it sits right there.
        func relativeGitDir() -> String {
            let resolved = GitPathspec.realPath(gitDir)
            return resolved == shell + "/.git" ? ".git" : (resolved == shell ? "." : resolved)
        }
        let resolvedTop = topLevel.isEmpty ? "" : GitPathspec.realPath(topLevel)

        var verify = false
        var quiet = false
        var short: Int?
        var abbrevRef = false
        var symbolic = false
        var symbolicFull = false
        var fallback: String?
        var sawRevision = false
        var onlyPaths = false
        var negate = false
        var shellQuote = false
        var verified: [String] = []

        /// Prints a revision or an echoed argument, the output `--sq` quotes.
        func show(_ text: String, hidden: Bool = false) {
            let mark = hidden ? "^" : ""
            if shellQuote {
                out.raw(mark + GitQuoting.shell.quote(text) + " ")
            } else {
                out.line(mark + text)
            }
        }
        /// Prints a revision, which `--not` flips.
        func showRevision(_ text: String, hidden: Bool) {
            show(text, hidden: hidden != negate)
        }
        func emit(_ oid: UnsafePointer<git_oid>, hidden: Bool = false) {
            let text = short.map { oidShortString(oid, length: max($0, 4)) } ?? oidFullString(oid)
            showRevision(text, hidden: hidden)
        }
        func refs(_ prefixes: [String], pattern: String? = nil) {
            for ref in GitRefs.list(repo: repo, prefixes: prefixes) {
                if let pattern, fnmatch(pattern, ref.short, 0) != 0, fnmatch(pattern, ref.name, 0) != 0 { continue }
                var oid = ref.oid
                emit(&oid)
                sawRevision = true
            }
        }
        /// Prints one revision argument; returns false when it isn't one.
        func revision(_ spec: String) throws -> Bool {
            if let range = GitRevisions.range(spec) {
                guard GitRevisions.isRevision(repo: repo, spec) else { return false }
                var from = try GitRevisions.oid(repo: repo, range.from)
                var to = try GitRevisions.oid(repo: repo, range.to)
                if range.symmetric {
                    emit(&from)
                    emit(&to)
                    var base = git_oid()
                    if git_merge_base(&base, repo, &from, &to) == 0 { emit(&base, hidden: true) }
                } else {
                    emit(&to)
                    emit(&from, hidden: true)
                }
                return true
            }
            let hidden = spec.hasPrefix("^") && spec.count > 1
            let name = hidden ? String(spec.dropFirst()) : spec
            var object: OpaquePointer?
            var reference: OpaquePointer?
            guard git_revparse_ext(&object, &reference, repo, name) == 0, let object else { return false }
            defer {
                git_object_free(object)
                git_reference_free(reference)
            }
            if abbrevRef || symbolicFull || symbolic {
                if let reference {
                    // HEAD names the branch it points at.
                    var resolved: OpaquePointer?
                    var full = String(cString: git_reference_name(reference))
                    if full == "HEAD", git_reference_lookup(&resolved, repo, "HEAD") == 0, let resolved {
                        full = git_reference_symbolic_target(resolved).map { String(cString: $0) } ?? "HEAD"
                        git_reference_free(resolved)
                    }
                    showRevision(symbolicFull ? full : (symbolic ? name : GitWorktreeStatus.shortRefName(full)), hidden: hidden)
                } else if symbolic {
                    showRevision(name, hidden: hidden)
                } else if abbrevRef, name == "HEAD" {
                    showRevision("HEAD", hidden: hidden)
                } else if symbolicFull {
                    return true
                } else {
                    emit(git_object_id(object), hidden: hidden)
                }
                return true
            }
            emit(git_object_id(object), hidden: hidden)
            return true
        }

        var index = 0
        while index < args.count {
            let arg = args[index]
            index += 1
            if onlyPaths {
                show(arg)
                continue
            }
            switch arg {
            case "--":
                onlyPaths = true
                if !verify { show("--") }
            case "--verify": verify = true
            case "-q", "--quiet": quiet = true
            case "--short": short = 7
            case "--abbrev-ref", "--abbrev-ref=strict", "--abbrev-ref=loose": abbrevRef = true
            case "--symbolic": symbolic = true
            case "--symbolic-full-name": symbolicFull = true
            case "--not": negate.toggle()
            case "--revs-only", "--no-revs", "--flags", "--no-flags", "--end-of-options": break
            case "--sq": shellQuote = true
            case "--default":
                guard index < args.count else { throw GitError.invalidArguments("--default requires an argument") }
                fallback = args[index]
                index += 1
            case "--git-dir": out.line(relativeGitDir())
            case "--absolute-git-dir": out.line(GitPathspec.realPath(gitDir))
            case "--git-common-dir":
                let common = git_repository_commondir(repo).map { String(cString: $0) } ?? gitDir
                let resolved = GitPathspec.realPath(common)
                out.line(resolved == shell + "/.git" ? ".git" : resolved)
            case "--git-path":
                guard index < args.count else { throw GitError.invalidArguments("--git-path requires an argument") }
                out.line(relativeGitDir() + "/" + args[index])
                index += 1
            case "--show-toplevel":
                guard !resolvedTop.isEmpty else { throw GitError.invalidArguments("this operation must be run in a work tree") }
                out.line(resolvedTop)
            case "--show-prefix": out.line(prefix.isEmpty ? "" : prefix.joined(separator: "/") + "/")
            case "--show-cdup": out.line(prefix.map { _ in "../" }.joined())
            case "--is-inside-work-tree":
                out.line(!resolvedTop.isEmpty && (shell == resolvedTop || shell.hasPrefix(resolvedTop + "/"))
                    && !shell.hasPrefix(resolvedTop + "/.git") ? "true" : "false")
            case "--is-inside-git-dir":
                let resolved = GitPathspec.realPath(gitDir)
                out.line(shell == resolved || shell.hasPrefix(resolved + "/") ? "true" : "false")
            case "--is-bare-repository": out.line(git_repository_is_bare(repo) != 0 ? "true" : "false")
            case "--is-shallow-repository": out.line(git_repository_is_shallow(repo) != 0 ? "true" : "false")
            case "--show-superproject-working-tree": break
            case "--show-object-format", "--show-object-format=storage", "--show-object-format=input",
                 "--show-object-format=output":
                out.line(git_repository_oid_type(repo) == GIT_OID_SHA256 ? "sha256" : "sha1")
            case "--all": refs(["refs/"])
            case "--branches": refs(["refs/heads/"])
            case "--tags": refs(["refs/tags/"])
            case "--remotes": refs(["refs/remotes/"])
            default:
                if arg.hasPrefix("--short=") {
                    short = Int(arg.dropFirst(8)) ?? 7
                } else if arg.hasPrefix("--branches=") {
                    refs(["refs/heads/"], pattern: String(arg.dropFirst(11)))
                } else if arg.hasPrefix("--tags=") {
                    refs(["refs/tags/"], pattern: String(arg.dropFirst(7)))
                } else if arg.hasPrefix("--remotes=") {
                    refs(["refs/remotes/"], pattern: String(arg.dropFirst(10)))
                } else if arg.hasPrefix("--glob=") {
                    refs(["refs/"], pattern: String(arg.dropFirst(7)))
                } else if arg.hasPrefix("--default=") {
                    fallback = String(arg.dropFirst(10))
                } else if arg.hasPrefix("--git-path=") {
                    out.line(relativeGitDir() + "/" + arg.dropFirst(11))
                } else if verify {
                    verified.append(arg)
                } else if arg.hasPrefix("-"), arg != "-" {
                    // Options meant for another command pass straight through.
                    show(arg)
                } else if try revision(arg) {
                    sawRevision = true
                } else {
                    // Not a revision: a file name is echoed, anything else is an error.
                    let base = workingDirectory ?? FileManager.default.currentDirectoryPath
                    let path = arg.hasPrefix("/") ? arg : (base as NSString).appendingPathComponent(arg)
                    if arg.hasSuffix("@{u}") || arg.hasSuffix("@{upstream}") {
                        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
                        throw GitError.invalidArguments("no upstream configured for branch '\(branch.name ?? "HEAD")'")
                    }
                    show(arg)
                    guard (try? FileManager.default.attributesOfItem(atPath: path)) != nil else {
                        out.flush()
                        throw GitError.invalidArguments(
                            "ambiguous argument '\(arg)': unknown revision or path not in the working tree.\n"
                            + "Use '--' to separate paths from revisions, like this:\n"
                            + "'git <command> [<revision>...] -- [<file>...]'")
                    }
                }
            }
        }

        if verify {
            let specs = verified.isEmpty ? (fallback.map { [$0] } ?? []) : verified
            guard specs.count == 1, try revision(specs[0]) else {
                if quiet { return 1 }
                throw GitError.invalidArguments("Needed a single revision")
            }
        } else if !sawRevision, let fallback, try revision(fallback) {
            return 0
        }
        return 0
    }
}

#endif
