#if !targetEnvironment(macCatalyst)

import Foundation

/// `git show-ref`: list references in the local repository.
enum GitShowRef: GitSubcommand {
    static var helpText: String {
        """
        usage: git show-ref [--head] [-d | --dereference] [-s | --hash[=<n>]] [--abbrev[=<n>]]\r
                            [--branches] [--tags] [--] [<pattern>...]\r
               git show-ref --verify [-q] [-d] [-s] [--] [<ref>...]\r
               git show-ref --exists <ref>\r
        \r
            List references in a local repository\r

        """
    }

    private static let options = GitOptions(["head", "d|dereference", "s|hash=?", "abbrev=?", "heads|branches", "tags",
                                             "verify", "exists", "q|quiet", "exclude-existing=?"])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        let patterns = parsed.positional + parsed.paths
        let length = (parsed.value("hash") ?? parsed.value("abbrev")).flatMap { Int($0) }
            ?? (parsed.has("abbrev") ? 7 : nil)
        var out = GitOutput(write: output)
        defer { out.flush() }

        func show(_ name: String, _ oid: git_oid, peeled: git_oid? = nil) {
            guard !parsed.has("quiet") else { return }
            func hash(_ value: git_oid) -> String {
                var value = value
                return length.map { oidShortString(&value, length: max($0, 4)) } ?? oidFullString(&value)
            }
            out.line(parsed.has("hash") ? hash(oid) : "\(hash(oid)) \(name)")
            if parsed.has("dereference"), let peeled {
                out.line(parsed.has("hash") ? hash(peeled) : "\(hash(peeled)) \(name)^{}")
            }
        }

        if parsed.has("exists") {
            guard let name = patterns.first else { throw GitError.usage("") }
            var oid = git_oid()
            guard git_reference_name_to_id(&oid, repo, name) == 0 else {
                GitDiagnostics.write("error: reference does not exist\r\n", fallback: output)
                return 2
            }
            return 0
        }
        if parsed.has("verify") {
            for name in patterns {
                var oid = git_oid()
                guard name.hasPrefix("refs/") || name == "HEAD", git_reference_name_to_id(&oid, repo, name) == 0 else {
                    if parsed.has("quiet") { return 1 }
                    throw GitError.invalidArguments("'\(name)' - not a valid ref")
                }
                show(name, oid)
            }
            return 0
        }

        var shown = 0
        if parsed.has("head") {
            var oid = git_oid()
            if git_reference_name_to_id(&oid, repo, "HEAD") == 0 {
                show("HEAD", oid)
                shown += 1
            }
        }
        var prefixes: [String] = []
        if parsed.has("branches") { prefixes.append("refs/heads/") }
        if parsed.has("tags") { prefixes.append("refs/tags/") }
        for ref in GitRefs.list(repo: repo, prefixes: prefixes.isEmpty ? ["refs/"] : prefixes) {
            // A pattern matches whole trailing path components.
            guard patterns.isEmpty || patterns.contains(where: { ref.name == $0 || ref.name.hasSuffix("/" + $0) }) else { continue }
            show(ref.name, ref.oid, peeled: ref.type == GIT_OBJECT_TAG ? ref.commit : nil)
            shown += 1
        }
        return shown == 0 ? 1 : 0
    }
}

#endif
