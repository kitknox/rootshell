#if !targetEnvironment(macCatalyst)

import Foundation

/// `git apply`: apply a patch to files and/or to the index.
enum GitApply: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git apply [<options>] <patch>...\r
        \r
            Apply a patch to files and/or to the index\r
        \r
        Options:\r
            --check              Only check whether the patch applies\r
            --stat, --numstat, --summary\r
                                 Describe the patch instead of applying it\r
            --cached             Apply to the index only\r
            --index              Apply to the index and the working tree\r
            -R, --reverse        Apply the patch in reverse\r

        """
    }

    private static let options = GitOptions([
        "check", "stat", "numstat", "summary", "cached", "index", "R|reverse", "v|verbose", "q|quiet",
        "3|3way", "p=", "C=", "whitespace=", "ignore-space-change", "ignore-whitespace", "unidiff-zero",
        "apply", "no-add", "allow-empty", "recount", "inaccurate-eof", "reject", "z", "directory=", "exclude=",
        "include=", "unsafe-paths", "allow-overlap",
    ])

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        for unsupported in ["3way", "reject", "directory"] where parsed.has(unsupported) {
            throw GitError.invalidArguments("git apply --\(unsupported) is not supported in this build")
        }
        let files = parsed.positional + parsed.paths
        guard !files.isEmpty else {
            throw GitError.invalidArguments("reading a patch from standard input is not supported in this build")
        }
        let base = workingDirectory ?? FileManager.default.currentDirectoryPath
        let describing = ["stat", "numstat", "summary"].filter(parsed.has)
        var out = GitOutput(write: output)

        for file in files {
            let path = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            guard let data = GitPathspec.readFile(path) else {
                throw GitError.failed("can't open patch '\(file)': No such file or directory")
            }
            var text = String(decoding: data, as: UTF8.self)
            if parsed.has("reverse") { text = reversed(text) }

            var diff: OpaquePointer?
            guard git_diff_from_buffer(&diff, text, text.utf8.count) == 0, let diff else {
                throw GitError.failed("No valid patches in input (allow with \"--allow-empty\")")
            }
            defer { git_diff_free(diff) }

            if !describing.isEmpty {
                var format = GitDiffOptions()
                for name in describing { _ = try format.consume((name, nil)) }
                format.write(diff: diff, defaults: [.stat], cols: cols, to: &out)
                out.flush()
                if !parsed.has("apply") && !parsed.has("check") { continue }
            }

            var applyOptions = git_apply_options()
            git_apply_options_init(&applyOptions, UInt32(GIT_APPLY_OPTIONS_VERSION))
            if parsed.has("check") { applyOptions.flags = GIT_APPLY_CHECK.rawValue }
            let location = parsed.has("index") ? GIT_APPLY_LOCATION_BOTH
                : (parsed.has("cached") ? GIT_APPLY_LOCATION_INDEX : GIT_APPLY_LOCATION_WORKDIR)
            guard git_apply(repo, diff, location, &applyOptions) == 0 else {
                let detail = git_error_last()?.pointee.message.map { String(cString: $0) } ?? "unknown error"
                throw GitError.failed("patch does not apply: \(detail)")
            }
        }
        return 0
    }

    /// Swaps the two sides of a unified diff so applying it undoes the change.
    private static func reversed(_ patch: String) -> String {
        var result: [String] = []
        var inHunk = false
        var pendingOld: String?
        for line in patch.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") {
                inHunk = false
                result.append(line)
            } else if line.hasPrefix("@@ "), let end = line.range(of: " @@", range: line.index(line.startIndex, offsetBy: 2)..<line.endIndex) {
                inHunk = true
                let ranges = line[line.index(line.startIndex, offsetBy: 3)..<end.lowerBound].split(separator: " ")
                if ranges.count == 2 {
                    result.append("@@ -\(ranges[1].dropFirst()) +\(ranges[0].dropFirst()) @@" + line[end.upperBound...])
                } else {
                    result.append(line)
                }
            } else if inHunk, line.hasPrefix("+") {
                result.append("-" + line.dropFirst())
            } else if inHunk, line.hasPrefix("-") {
                result.append("+" + line.dropFirst())
            } else if !inHunk, line.hasPrefix("--- ") {
                pendingOld = line
            } else if !inHunk, line.hasPrefix("+++ "), let old = pendingOld {
                // "--- a/x" and "+++ b/x" trade places, keeping their prefixes.
                func swapped(_ text: Substring, to prefix: String) -> String {
                    text == "/dev/null" ? "/dev/null" : prefix + text.dropFirst(2)
                }
                result.append("--- " + swapped(line.dropFirst(4), to: "a/"))
                result.append("+++ " + swapped(old.dropFirst(4), to: "b/"))
                pendingOld = nil
            } else if !inHunk, line.hasPrefix("new file mode ") {
                result.append("deleted file mode " + line.dropFirst("new file mode ".count))
            } else if !inHunk, line.hasPrefix("deleted file mode ") {
                result.append("new file mode " + line.dropFirst("deleted file mode ".count))
            } else if !inHunk, line.hasPrefix("index "), let dots = line.range(of: "..") {
                let rest = line[dots.upperBound...]
                let newID = rest.prefix { $0 != " " }
                result.append("index \(newID)..\(line[line.index(line.startIndex, offsetBy: 6)..<dots.lowerBound])" + rest.dropFirst(newID.count))
            } else {
                result.append(line)
            }
        }
        return result.joined(separator: "\n")
    }
}

#endif
