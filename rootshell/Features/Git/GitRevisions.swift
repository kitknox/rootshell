#if !targetEnvironment(macCatalyst)

import Foundation

/// Revision arguments: lookup with git's error text, ranges, and the rule
/// that separates revisions from paths on a command line.
enum GitRevisions {
    /// `A..B` or `A...B`; an omitted side means HEAD.
    struct Range {
        var from: String
        var to: String
        var symmetric: Bool
    }

    static func range(_ spec: String) -> Range? {
        if let dots = spec.range(of: "...") {
            let from = String(spec[..<dots.lowerBound])
            let to = String(spec[dots.upperBound...])
            return Range(from: from.isEmpty ? "HEAD" : from, to: to.isEmpty ? "HEAD" : to, symmetric: true)
        }
        if let dots = spec.range(of: "..") {
            let from = String(spec[..<dots.lowerBound])
            let to = String(spec[dots.upperBound...])
            return Range(from: from.isEmpty ? "HEAD" : from, to: to.isEmpty ? "HEAD" : to, symmetric: false)
        }
        return nil
    }

    static func isRevision(repo: OpaquePointer, _ spec: String) -> Bool {
        if let range = range(spec) {
            return isRevision(repo: repo, range.from) && isRevision(repo: repo, range.to)
        }
        var name = spec
        if name.hasPrefix("^") { name.removeFirst() }
        guard !name.isEmpty else { return false }
        var object: OpaquePointer?
        defer { git_object_free(object) }
        return git_revparse_single(&object, repo, name) == 0
    }

    /// Looks up `spec`. The caller frees the object.
    static func object(repo: OpaquePointer, _ spec: String) throws -> OpaquePointer {
        var object: OpaquePointer?
        guard git_revparse_single(&object, repo, spec) == 0, let object else {
            if let colon = spec.firstIndex(of: ":"), colon != spec.startIndex {
                let revision = String(spec[..<colon])
                if isRevision(repo: repo, revision) {
                    throw GitError.invalidArguments(
                        "path '\(spec[spec.index(after: colon)...])' does not exist in '\(revision)'")
                }
            }
            throw GitError.invalidArguments(
                "ambiguous argument '\(spec)': unknown revision or path not in the working tree.\n"
                + "Use '--' to separate paths from revisions, like this:\n"
                + "'git <command> [<revision>...] -- [<file>...]'")
        }
        return object
    }

    /// Looks up `spec` and peels it to a commit. The caller frees it.
    static func commit(repo: OpaquePointer, _ spec: String) throws -> OpaquePointer {
        let found = try object(repo: repo, spec)
        defer { git_object_free(found) }
        var commit: OpaquePointer?
        guard git_object_peel(&commit, found, GIT_OBJECT_COMMIT) == 0, let commit else {
            throw GitError.invalidArguments("'\(spec)' does not point to a commit")
        }
        return commit
    }

    /// Looks up `spec` and peels it to a tree. The caller frees it.
    static func tree(repo: OpaquePointer, _ spec: String) throws -> OpaquePointer {
        let found = try object(repo: repo, spec)
        defer { git_object_free(found) }
        var tree: OpaquePointer?
        guard git_object_peel(&tree, found, GIT_OBJECT_TREE) == 0, let tree else {
            throw GitError.invalidArguments("'\(spec)' does not name a tree")
        }
        return tree
    }

    static func oid(repo: OpaquePointer, _ spec: String) throws -> git_oid {
        let found = try commit(repo: repo, spec)
        defer { git_object_free(found) }
        return git_object_id(found).pointee
    }

    /// The tree HEAD points at, or nil on an unborn branch. The caller frees it.
    static func headTree(repo: OpaquePointer) throws -> OpaquePointer? {
        var head: OpaquePointer?
        let result = git_repository_head(&head, repo)
        defer { git_reference_free(head) }
        if result == GIT_EUNBORNBRANCH.rawValue || result == GIT_ENOTFOUND.rawValue { return nil }
        try lg2Check(result, "failed to resolve HEAD")
        var tree: OpaquePointer?
        try lg2Check(git_reference_peel(&tree, head, GIT_OBJECT_TREE), "failed to read HEAD")
        return tree
    }

    /// The commit HEAD points at, or nil on an unborn branch. The caller frees it.
    static func headCommit(repo: OpaquePointer) -> OpaquePointer? {
        var head: OpaquePointer?
        guard git_repository_head(&head, repo) == 0 else { return nil }
        defer { git_reference_free(head) }
        var commit: OpaquePointer?
        guard git_reference_peel(&commit, head, GIT_OBJECT_COMMIT) == 0 else { return nil }
        return commit
    }

    /// Splits positional arguments into revisions and paths. Without `--`,
    /// arguments are revisions until the first one that isn't; from there on
    /// each must name something in the working tree.
    static func split(repo: OpaquePointer, workingDirectory: String?,
                      parsed: GitParsedArgs) throws -> (revisions: [String], paths: [String]) {
        if parsed.hasSeparator {
            for spec in parsed.positional where !isRevision(repo: repo, spec) {
                throw GitError.invalidArguments("bad revision '\(spec)'")
            }
            return (parsed.positional, parsed.paths)
        }
        var revisions: [String] = []
        var paths: [String] = []
        for argument in parsed.positional {
            if paths.isEmpty, isRevision(repo: repo, argument) {
                revisions.append(argument)
                continue
            }
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            let full = argument.hasPrefix("/") ? argument : (base as NSString).appendingPathComponent(argument)
            let isPattern = argument.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[")) != nil
            guard isPattern || (try? FileManager.default.attributesOfItem(atPath: full)) != nil
                    || isTracked(repo: repo, workingDirectory: workingDirectory, path: argument) else {
                _ = try object(repo: repo, argument)
                continue
            }
            paths.append(argument)
        }
        return (revisions, paths)
    }

    /// Whether `path` names something in the index (a deleted file still counts as a path).
    private static func isTracked(repo: OpaquePointer, workingDirectory: String?, path: String) -> Bool {
        var index: OpaquePointer?
        guard git_repository_index(&index, repo) == 0 else { return false }
        defer { git_index_free(index) }
        guard let spec = try? GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                                  paths: [path], index: index).first else { return false }
        let literal = spec.hasSuffix("/*") ? String(spec.dropLast(2)) : spec
        return git_index_get_bypath(index, literal, 0) != nil || git_index_find_prefix(nil, index, literal + "/") == 0
    }
}

#endif
