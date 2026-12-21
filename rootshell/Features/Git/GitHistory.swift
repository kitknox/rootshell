#if !targetEnvironment(macCatalyst)

import Foundation

/// Commit selection shared by `log`, `rev-list` and `shortlog`: which tips to
/// start from, how to order, and which commits to keep.
struct GitHistoryQuery {
    /// Options understood by `consume`, for merging into a command's table.
    static let optionSpec = [
        "n|max-count=", "skip=", "all", "branches=?", "tags=?", "remotes=?", "author=", "committer=",
        "grep=", "i|regexp-ignore-case", "invert-grep", "all-match", "E|extended-regexp",
        "F|fixed-strings", "P|perl-regexp", "since|after=", "until|before=", "merges", "no-merges",
        "min-parents=", "max-parents=", "first-parent", "reverse", "follow", "topo-order", "date-order",
        "author-date-order", "S=", "G=", "full-history", "sparse", "simplify-merges", "ancestry-path",
        "boundary", "left-right", "cherry-pick", "cherry-mark", "no-walk=?", "do-walk",
    ]

    var maxCount: Int?
    var skip = 0
    var all = false
    var branches = false
    var tags = false
    var remotes = false
    var authors: [String] = []
    var committers: [String] = []
    var greps: [String] = []
    var ignoreCase = false
    var invertGrep = false
    var allMatch = false
    var fixedStrings = false
    var since: git_time_t?
    var until: git_time_t?
    var minParents = 0
    var maxParents = Int.max
    var firstParent = false
    var reverse = false
    var follow = false
    var pickaxe: String?
    var pickaxeRegex: String?
    var noWalk = false

    /// Applies one parsed option. Returns false for an option it doesn't own.
    mutating func consume(_ option: (name: String, value: String?)) throws -> Bool {
        func date(_ text: String?) throws -> git_time_t {
            guard let text, let when = GitDate.parse(text) else {
                throw GitError.invalidArguments("invalid date: \(text ?? "")")
            }
            return when.time
        }
        func count(_ text: String?) throws -> Int {
            guard let text, let value = Int(text) else {
                throw GitError.usage("option `\(option.name)' expects a numerical value")
            }
            return value
        }
        switch option.name {
        case "max-count":
            // A negative count means no limit, as in git.
            let limit = try count(option.value)
            maxCount = limit < 0 ? nil : limit
        case "skip": skip = try count(option.value)
        case "all": all = true
        case "branches": branches = true
        case "tags": tags = true
        case "remotes": remotes = true
        case "author": authors.append(option.value ?? "")
        case "committer": committers.append(option.value ?? "")
        case "grep": greps.append(option.value ?? "")
        case "regexp-ignore-case": ignoreCase = true
        case "invert-grep": invertGrep = true
        case "all-match": allMatch = true
        case "fixed-strings": fixedStrings = true
        case "before": until = try date(option.value)
        case "after": since = try date(option.value)
        case "merges": minParents = 2
        case "no-merges": maxParents = 1
        case "min-parents": minParents = try count(option.value)
        case "max-parents": maxParents = try count(option.value)
        case "first-parent": firstParent = true
        case "reverse": reverse = true
        case "follow": follow = true
        case "S": pickaxe = option.value
        case "G": pickaxeRegex = option.value
        case "no-walk": noWalk = true
        case "do-walk": noWalk = false
        case "topo-order", "date-order", "author-date-order", "extended-regexp", "perl-regexp", "full-history", "sparse",
             "simplify-merges", "ancestry-path", "boundary", "left-right", "cherry-pick", "cherry-mark":
            break
        default:
            return false
        }
        return true
    }

    // MARK: - Walking

    /// Visits the selected commits in order. `body` returns false to stop.
    /// The commit is only valid during the call.
    func walk(repo: OpaquePointer, revisions: [String], pathspecs: [String],
              _ body: (OpaquePointer) throws -> Bool) throws {
        if noWalk {
            for spec in revisions.isEmpty ? ["HEAD"] : revisions {
                let commit = try GitRevisions.commit(repo: repo, spec)
                defer { git_commit_free(commit) }
                if try !body(commit) { return }
            }
            return
        }

        var walk: OpaquePointer?
        try lg2Check(git_revwalk_new(&walk, repo), "failed to create revwalk")
        defer { git_revwalk_free(walk) }
        // Time order alone can list a parent before its child when dates tie.
        git_revwalk_sorting(walk, GIT_SORT_TOPOLOGICAL.rawValue | GIT_SORT_TIME.rawValue)
        if firstParent { git_revwalk_simplify_first_parent(walk) }

        var pushed = false
        if all {
            try lg2Check(git_revwalk_push_glob(walk, "refs/heads/*"), "failed to list branches")
            git_revwalk_push_glob(walk, "refs/remotes/*")
            git_revwalk_push_glob(walk, "refs/tags/*")
            git_revwalk_push_ref(walk, "refs/stash")
            git_revwalk_push_head(walk)
            pushed = true
        }
        if branches { git_revwalk_push_glob(walk, "refs/heads/*"); pushed = true }
        if tags { git_revwalk_push_glob(walk, "refs/tags/*"); pushed = true }
        if remotes { git_revwalk_push_glob(walk, "refs/remotes/*"); pushed = true }

        for spec in revisions {
            if let range = GitRevisions.range(spec) {
                var from = try GitRevisions.oid(repo: repo, range.from)
                var to = try GitRevisions.oid(repo: repo, range.to)
                if range.symmetric {
                    try lg2Check(git_revwalk_push(walk, &from), "failed to walk '\(spec)'")
                    try lg2Check(git_revwalk_push(walk, &to), "failed to walk '\(spec)'")
                    var base = git_oid()
                    if git_merge_base(&base, repo, &from, &to) == 0 { git_revwalk_hide(walk, &base) }
                } else {
                    try lg2Check(git_revwalk_push(walk, &to), "failed to walk '\(spec)'")
                    try lg2Check(git_revwalk_hide(walk, &from), "failed to walk '\(spec)'")
                }
                pushed = true
            } else if spec.hasPrefix("^") {
                var oid = try GitRevisions.oid(repo: repo, String(spec.dropFirst()))
                try lg2Check(git_revwalk_hide(walk, &oid), "failed to walk '\(spec)'")
            } else {
                var oid = try GitRevisions.oid(repo: repo, spec)
                try lg2Check(git_revwalk_push(walk, &oid), "failed to walk '\(spec)'")
                pushed = true
            }
        }
        if !pushed {
            let result = git_revwalk_push_head(walk)
            if result != 0 {
                let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
                if branch.unborn {
                    throw GitError.invalidArguments(
                        "your current branch '\(branch.name ?? "HEAD")' does not have any commits yet")
                }
                try lg2Check(result, "failed to resolve HEAD")
            }
        }

        let authorMatch = try matchers(authors)
        let committerMatch = try matchers(committers)
        let grepMatch = try matchers(greps)
        let pickaxePattern = try pickaxeRegex.map {
            try NSRegularExpression(pattern: $0, options: ignoreCase ? [.caseInsensitive] : [])
        }
        var followed = follow ? pathspecs.first : nil
        var skipped = 0
        var emitted = 0
        var tooOld = 0
        var held: [git_oid] = []
        var oid = git_oid()

        while git_revwalk_next(&oid, walk) == 0 {
            if GitDiagnostics.isOutputClosed { return }
            if let maxCount, emitted >= maxCount { break }
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo, &oid) == 0, let commit else { continue }
            defer { git_commit_free(commit) }

            let when = git_commit_time(commit)
            if let until, when > until { continue }
            if let since, when < since {
                // Dates are nearly monotonic; give up after a run of old commits.
                tooOld += 1
                if tooOld > 100 { break }
                continue
            }
            tooOld = 0

            let parentCount = Int(git_commit_parentcount(commit))
            if parentCount < minParents || parentCount > maxParents { continue }
            if !authorMatch.isEmpty, !authorMatch.contains(where: { $0(Self.identity(git_commit_author(commit))) }) { continue }
            if !committerMatch.isEmpty, !committerMatch.contains(where: { $0(Self.identity(git_commit_committer(commit))) }) { continue }
            if !grepMatch.isEmpty {
                let message = git_commit_message(commit).map { String(cString: $0) } ?? ""
                let hit = allMatch ? grepMatch.allSatisfy { $0(message) } : grepMatch.contains { $0(message) }
                if hit == invertGrep { continue }
            }
            if let path = followed {
                guard try Self.touches(repo: repo, commit: commit, pathspecs: [path]) else { continue }
                if let previous = try Self.renamedFrom(repo: repo, commit: commit, path: path) { followed = previous }
            } else if !pathspecs.isEmpty {
                guard try Self.touches(repo: repo, commit: commit, pathspecs: pathspecs) else { continue }
            }
            if pickaxe != nil || pickaxePattern != nil {
                guard try Self.pickaxeHit(repo: repo, commit: commit, text: pickaxe, regex: pickaxePattern) else { continue }
            }

            if skipped < skip {
                skipped += 1
                continue
            }
            emitted += 1
            if reverse {
                held.append(oid)
            } else if try !body(commit) {
                return
            }
        }

        for var oid in held.reversed() {
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo, &oid) == 0, let commit else { continue }
            defer { git_commit_free(commit) }
            if try !body(commit) { return }
        }
    }

    private static func identity(_ signature: UnsafePointer<git_signature>?) -> String {
        guard let signature = signature?.pointee else { return "" }
        return "\(signature.name.map { String(cString: $0) } ?? "") <\(signature.email.map { String(cString: $0) } ?? "")>"
    }

    private func matchers(_ patterns: [String]) throws -> [(String) -> Bool] {
        patterns.map { pattern in
            let options: NSRegularExpression.Options = ignoreCase ? [.caseInsensitive, .anchorsMatchLines] : [.anchorsMatchLines]
            if !fixedStrings, let regex = try? NSRegularExpression(pattern: pattern, options: options) {
                return { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            }
            let ignoreCase = ignoreCase
            return { ignoreCase ? $0.localizedCaseInsensitiveContains(pattern) : $0.contains(pattern) }
        }
    }

    // MARK: - Path and content filters

    /// Whether `commit` changes anything under `pathspecs` relative to its
    /// parents. A merge counts only when it differs from every parent.
    static func touches(repo: OpaquePointer, commit: OpaquePointer, pathspecs: [String]) throws -> Bool {
        var tree: OpaquePointer?
        try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
        defer { git_tree_free(tree) }
        let parentCount = git_commit_parentcount(commit)

        func differs(from parentTree: OpaquePointer?) throws -> Bool {
            let literal = pathspecs.allSatisfy { $0.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[\\")) == nil }
            if literal {
                // Comparing entry ids avoids a full tree diff.
                for path in pathspecs {
                    var mine: OpaquePointer?
                    var theirs: OpaquePointer?
                    let hasMine = git_tree_entry_bypath(&mine, tree, path) == 0
                    let hasTheirs = parentTree != nil && git_tree_entry_bypath(&theirs, parentTree, path) == 0
                    defer {
                        git_tree_entry_free(mine)
                        git_tree_entry_free(theirs)
                    }
                    if hasMine != hasTheirs { return true }
                    if hasMine, git_oid_equal(git_tree_entry_id(mine), git_tree_entry_id(theirs)) == 0 { return true }
                }
                return false
            }
            return try GitDiffOptions().withOptions(pathspecs: pathspecs) { options in
                var diff: OpaquePointer?
                try lg2Check(git_diff_tree_to_tree(&diff, repo, parentTree, tree, options), "failed to diff commit")
                defer { git_diff_free(diff) }
                return git_diff_num_deltas(diff) > 0
            }
        }

        guard parentCount > 0 else { return try differs(from: nil) }
        for index in 0..<parentCount {
            var parent: OpaquePointer?
            try lg2Check(git_commit_parent(&parent, commit, index), "failed to read parent")
            defer { git_commit_free(parent) }
            var parentTree: OpaquePointer?
            try lg2Check(git_commit_tree(&parentTree, parent), "failed to read parent")
            defer { git_tree_free(parentTree) }
            if try !differs(from: parentTree) { return false }
        }
        return true
    }

    /// The name `path` had before `commit`, when the commit renamed it.
    private static func renamedFrom(repo: OpaquePointer, commit: OpaquePointer, path: String) throws -> String? {
        guard git_commit_parentcount(commit) > 0 else { return nil }
        var parent: OpaquePointer?
        try lg2Check(git_commit_parent(&parent, commit, 0), "failed to read parent")
        defer { git_commit_free(parent) }
        var parentTree: OpaquePointer?
        var tree: OpaquePointer?
        try lg2Check(git_commit_tree(&parentTree, parent), "failed to read parent")
        try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
        defer {
            git_tree_free(parentTree)
            git_tree_free(tree)
        }
        // Only a path that first appears here can have been renamed here.
        var entry: OpaquePointer?
        if git_tree_entry_bypath(&entry, parentTree, path) == 0 {
            git_tree_entry_free(entry)
            return nil
        }
        var diff: OpaquePointer?
        try lg2Check(git_diff_tree_to_tree(&diff, repo, parentTree, tree, nil), "failed to diff commit")
        defer { git_diff_free(diff) }
        try GitDiffOptions().findSimilar(diff!)
        for index in 0..<git_diff_num_deltas(diff) {
            guard let delta = git_diff_get_delta(diff, index)?.pointee, delta.status == GIT_DELTA_RENAMED,
                  let new = delta.new_file.path, String(cString: new) == path, let old = delta.old_file.path else { continue }
            return String(cString: old)
        }
        return nil
    }

    /// `-S`: the number of occurrences of `text` changes in some file.
    /// `-G`: some added or removed line matches `regex`.
    private static func pickaxeHit(repo: OpaquePointer, commit: OpaquePointer, text: String?,
                                   regex: NSRegularExpression?) throws -> Bool {
        var tree: OpaquePointer?
        try lg2Check(git_commit_tree(&tree, commit), "failed to read commit")
        defer { git_tree_free(tree) }
        var parentTree: OpaquePointer?
        defer { git_tree_free(parentTree) }
        if git_commit_parentcount(commit) > 0 {
            var parent: OpaquePointer?
            try lg2Check(git_commit_parent(&parent, commit, 0), "failed to read parent")
            defer { git_commit_free(parent) }
            try lg2Check(git_commit_tree(&parentTree, parent), "failed to read parent")
        }
        var diff: OpaquePointer?
        try lg2Check(git_diff_tree_to_tree(&diff, repo, parentTree, tree, nil), "failed to diff commit")
        defer { git_diff_free(diff) }

        for index in 0..<git_diff_num_deltas(diff) {
            var patch: OpaquePointer?
            guard git_patch_from_diff(&patch, diff, index) == 0, let patch else { continue }
            defer { git_patch_free(patch) }
            var added = 0
            var removed = 0
            for hunk in 0..<git_patch_num_hunks(patch) {
                for lineIndex in 0..<Int(git_patch_num_lines_in_hunk(patch, hunk)) {
                    var pointer: UnsafePointer<git_diff_line>?
                    guard git_patch_get_line_in_hunk(&pointer, patch, hunk, lineIndex) == 0,
                          let line = pointer?.pointee, let content = line.content else { continue }
                    let origin = UInt8(bitPattern: line.origin)
                    guard origin == UInt8(ascii: "+") || origin == UInt8(ascii: "-") else { continue }
                    let string = String(decoding: UnsafeRawBufferPointer(start: content, count: line.content_len), as: UTF8.self)
                    if let regex {
                        if regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil { return true }
                    } else if let text {
                        let hits = string.components(separatedBy: text).count - 1
                        if origin == UInt8(ascii: "+") { added += hits } else { removed += hits }
                    }
                }
            }
            if text != nil, added != removed { return true }
        }
        return false
    }
}

#endif
