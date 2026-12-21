#if !targetEnvironment(macCatalyst)

import Foundation

/// `git status`: shows the working tree status.
enum GitStatus: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git status [<options>] [--] [<pathspec>...]\r
        \r
            Show the working tree status\r
        \r
        Options:\r
            -s, --short               Give output in short format\r
            -b, --branch              Show branch information in short format\r
            --porcelain[=<version>]   Machine-readable output (v1 or v2)\r
            --long                    Give output in long format (default)\r
            -z                        Terminate entries with NUL\r
            -u, --untracked-files[=<mode>]\r
                                      Show untracked files: all, normal, no\r
            --ignored                 Show ignored files\r
            --no-renames              Do not detect renames\r
            --no-ahead-behind         Do not count commits ahead of or behind upstream\r

        """
    }

    private static let options = GitOptions([
        "s|short", "b|branch", "porcelain=?", "long", "z|null", "v|verbose",
        "u|untracked-files=?", "ignored=?", "renames", "no-renames", "find-renames=?",
        "ahead-behind", "no-ahead-behind", "show-stash", "no-show-stash",
        "column=?", "no-column", "ignore-submodules=?", "no-optional-locks",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)

        enum Format { case long, short, porcelain, porcelainV2 }
        var format = Format.long
        for option in parsed.options {
            switch option.name {
            case "short": format = .short
            case "long": format = .long
            case "porcelain":
                switch option.value ?? "v1" {
                case "v1", "1": format = .porcelain
                case "v2", "2": format = .porcelainV2
                default: throw GitError.invalidArguments("unsupported porcelain version '\(option.value ?? "")'")
                }
            default: break
            }
        }
        // -z without a format means porcelain v1, as in git.
        let nulTerminated = parsed.has("null")
        if nulTerminated, format == .long { format = .porcelain }

        var query = GitWorktreeStatus.Query()
        if let mode = parsed.options.last(where: { $0.name == "untracked-files" }) {
            switch mode.value ?? "all" {
            case "no", "false": query.untracked = .none
            case "normal", "true": query.untracked = .normal
            case "all": query.untracked = .all
            default: throw GitError.invalidArguments("Invalid untracked files mode '\(mode.value ?? "")'")
            }
        }
        query.ignored = parsed.has("ignored")
        query.renames = parsed.toggle("renames", off: "no-renames", default: true)
        query.aheadBehind = parsed.toggle("ahead-behind", off: "no-ahead-behind", default: true)
        query.paths = parsed.positional + parsed.paths

        let status = try GitWorktreeStatus.collect(repo: repo, workingDirectory: workingDirectory, query: query)
        var out = GitOutput(write: output)
        switch format {
        case .long:
            status.writeLong(to: &out)
        case .short:
            status.writeShort(to: &out, branch: parsed.has("branch"), porcelain: false, nulTerminated: nulTerminated)
        case .porcelain:
            status.writeShort(to: &out, branch: parsed.has("branch"), porcelain: true, nulTerminated: nulTerminated)
        case .porcelainV2:
            status.writePorcelainV2(to: &out, branch: parsed.has("branch"), nulTerminated: nulTerminated)
        }
        out.flush()
        return 0
    }
}

// MARK: - Shared helpers for diff deltas and OIDs

func diffDeltaNewPath(_ delta: UnsafePointer<git_diff_delta>?) -> String {
    guard let delta, let path = delta.pointee.new_file.path else { return "" }
    return String(cString: path)
}

func diffDeltaOldPath(_ delta: UnsafePointer<git_diff_delta>?) -> String {
    guard let delta, let path = delta.pointee.old_file.path else { return "" }
    return String(cString: path)
}

func oidShortString(_ oid: UnsafePointer<git_oid>, length: Int = 7) -> String {
    let hexSize = Int(GIT_OID_MAX_HEXSIZE)
    let buf = UnsafeMutablePointer<Int8>.allocate(capacity: hexSize + 1)
    defer { buf.deallocate() }
    git_oid_tostr(buf, hexSize + 1, oid)
    let full = String(cString: buf)
    return String(full.prefix(max(length, 0)))
}

func oidFullString(_ oid: UnsafePointer<git_oid>) -> String {
    let hexSize = Int(GIT_OID_MAX_HEXSIZE)
    let buf = UnsafeMutablePointer<Int8>.allocate(capacity: hexSize + 1)
    defer { buf.deallocate() }
    git_oid_tostr(buf, hexSize + 1, oid)
    return String(cString: buf)
}

#endif
