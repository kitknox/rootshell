#if !targetEnvironment(macCatalyst)

import Foundation

/// `git update-ref`: update the object name stored in a ref safely.
enum GitUpdateRef: GitSubcommand {
    static var helpText: String {
        """
        usage: git update-ref [-m <reason>] [--no-deref] <ref> <new-oid> [<old-oid>]\r
               git update-ref -d [-m <reason>] [--no-deref] <ref> [<old-oid>]\r
        \r
            Update the object name stored in a ref safely\r

        """
    }

    private static let options = GitOptions(["m=", "d", "no-deref", "create-reflog", "stdin", "z"])

    static func run(repo: OpaquePointer?, args: [String], cols: UInt16, output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        guard let repo else { throw GitError.notARepository }
        let parsed = try options.parse(args)
        if parsed.has("stdin") { throw GitError.invalidArguments("git update-ref --stdin is not supported in this build") }
        let names = parsed.positional + parsed.paths
        guard let typed = names.first else { throw GitError.usage("") }
        var name = typed

        // HEAD is followed to the branch it names unless told otherwise.
        if !parsed.has("no-deref") {
            var reference: OpaquePointer?
            if git_reference_lookup(&reference, repo, name) == 0, let reference {
                if let target = git_reference_symbolic_target(reference) { name = String(cString: target) }
                git_reference_free(reference)
            }
        }
        /// The old value the caller insists on; all zeros or empty for "must not exist".
        func expected(_ spec: String?) throws -> git_oid? {
            guard let spec else { return nil }
            if spec.allSatisfy({ $0 == "0" }) { return git_oid() }
            let wanted = try GitRevisions.object(repo: repo, spec)
            defer { git_object_free(wanted) }
            return git_object_id(wanted).pointee
        }
        func mismatch(_ expected: git_oid) -> String {
            var expected = expected
            var current = git_oid()
            let exists = git_reference_name_to_id(&current, repo, name) == 0
            if git_oid_is_zero(&expected) != 0 { return "cannot lock ref '\(typed)': reference already exists" }
            return "cannot lock ref '\(typed)': " + (exists
                ? "is at \(oidFullString(&current)) but expected \(oidFullString(&expected))"
                : "unable to resolve reference '\(typed)'")
        }

        if parsed.has("d") {
            guard names.count <= 2 else { throw GitError.usage("") }
            let old = try expected(names.count > 1 ? names[1] : nil)
            var reference: OpaquePointer?
            guard git_reference_lookup(&reference, repo, name) == 0 else {
                if var old, git_oid_is_zero(&old) == 0 { throw GitError.failed(mismatch(old)) }
                return 0
            }
            defer { git_reference_free(reference) }
            // The delete is refused if the ref moved after this lookup.
            if var old {
                guard let current = git_reference_target(reference), git_oid_equal(current, &old) != 0 else {
                    throw GitError.failed(mismatch(old))
                }
            }
            try lg2Check(git_reference_delete(reference), "failed to delete \(name)")
            return 0
        }
        guard (2...3).contains(names.count) else { throw GitError.usage("") }
        let old = try expected(names.count > 2 ? names[2] : nil)
        let object = try GitRevisions.object(repo: repo, names[1])
        defer { git_object_free(object) }
        var created: OpaquePointer?
        defer { git_reference_free(created) }
        // The comparison with the old value happens under the ref lock.
        let result: Int32
        if var old {
            result = git_oid_is_zero(&old) != 0
                ? git_reference_create(&created, repo, name, git_object_id(object), 0, parsed.value("m"))
                : git_reference_create_matching(&created, repo, name, git_object_id(object), 1, &old, parsed.value("m"))
            if result == GIT_EMODIFIED.rawValue || result == GIT_EEXISTS.rawValue || result == GIT_ENOTFOUND.rawValue {
                throw GitError.invalidArguments("update_ref failed for ref '\(typed)': " + mismatch(old))
            }
        } else {
            result = git_reference_create(&created, repo, name, git_object_id(object), 1, parsed.value("m"))
        }
        try lg2Check(result, "failed to update \(name)")
        return 0
    }
}

#endif
