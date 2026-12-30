#if !targetEnvironment(macCatalyst)

import Foundation

/// A reference with what listing commands need to filter, sort and format it.
struct GitRefInfo {
    var name: String
    /// What the ref points at (the tag object for an annotated tag).
    var oid: git_oid
    var type: git_object_t
    /// The commit reached by peeling, when there is one.
    var commit: git_oid?
    var symbolicTarget: String?

    var short: String { GitWorktreeStatus.shortRefName(name) }
}

/// Ref listing shared by `for-each-ref`, `branch` and `tag`.
enum GitRefs {
    /// All refs whose full name starts with one of `prefixes`.
    static func list(repo: OpaquePointer, prefixes: [String] = ["refs/"]) -> [GitRefInfo] {
        var iterator: OpaquePointer?
        guard git_reference_iterator_new(&iterator, repo) == 0 else { return [] }
        defer { git_reference_iterator_free(iterator) }

        var refs: [GitRefInfo] = []
        var reference: OpaquePointer?
        while git_reference_next(&reference, iterator) == 0, let found = reference {
            defer { git_reference_free(found) }
            let name = String(cString: git_reference_name(found))
            guard prefixes.contains(where: { name.hasPrefix($0) }) else { continue }

            // The direct target, so an annotated tag stays a tag object.
            var target = git_oid()
            var object: OpaquePointer?
            guard git_reference_name_to_id(&target, repo, name) == 0,
                  git_object_lookup(&object, repo, &target, GIT_OBJECT_ANY) == 0, let object else { continue }
            defer { git_object_free(object) }
            var info = GitRefInfo(name: name, oid: git_object_id(object).pointee, type: git_object_type(object))
            info.symbolicTarget = git_reference_symbolic_target(found).map { String(cString: $0) }
            var commit: OpaquePointer?
            if git_object_peel(&commit, object, GIT_OBJECT_COMMIT) == 0, let commit {
                info.commit = git_object_id(commit).pointee
                git_object_free(commit)
            }
            refs.append(info)
        }
        return refs.sorted { $0.name < $1.name }
    }

    /// Shell-style pattern match against the full or short name. A pattern
    /// without wildcards also matches everything below it.
    static func matches(_ ref: GitRefInfo, patterns: [String], short: Bool) -> Bool {
        guard !patterns.isEmpty else { return true }
        let subject = short ? ref.short : ref.name
        return patterns.contains { pattern in
            if fnmatch(pattern, subject, 0) == 0 { return true }
            guard !short else { return false }
            let base = pattern.hasSuffix("/") ? String(pattern.dropLast()) : pattern
            return subject == base || subject.hasPrefix(base + "/")
        }
    }

    // MARK: - Sorting

    /// Sorts by `--sort` keys; later keys take precedence, as in git.
    static func sort(_ refs: inout [GitRefInfo], keys: [String], repo: OpaquePointer) throws {
        for raw in keys {
            let descending = raw.hasPrefix("-")
            var key = descending ? String(raw.dropFirst()) : raw
            if key.hasPrefix("*") { key.removeFirst() }
            // Compares positions: two ref names can differ in bytes yet be equal as Strings.
            let current = refs
            let ordered: (Int, Int) -> Bool
            switch key {
            case "refname": ordered = { current[$0].name < current[$1].name }
            case "version:refname", "v:refname":
                ordered = { current[$0].name.compare(current[$1].name, options: .numeric) == .orderedAscending }
            case "objectname":
                ordered = { lhs, rhs in
                    var a = current[lhs].oid, b = current[rhs].oid
                    return git_oid_cmp(&a, &b) < 0
                }
            case "committerdate", "authordate", "creatordate", "taggerdate":
                let times = current.map { date(of: $0, key: key, repo: repo)?.time ?? 0 }
                ordered = { times[$0] < times[$1] }
            default:
                throw GitError.invalidArguments("unknown field name: \(key)")
            }
            // A stable sort keeps the order earlier keys produced.
            refs = current.indices.sorted { lhs, rhs in
                if ordered(lhs, rhs) { return !descending }
                if ordered(rhs, lhs) { return descending }
                return lhs < rhs
            }.map { current[$0] }
        }
    }

    private static func date(of ref: GitRefInfo, key: String, repo: OpaquePointer) -> git_time? {
        if key == "creatordate" || key == "taggerdate", ref.type == GIT_OBJECT_TAG {
            var oid = ref.oid
            var tag: OpaquePointer?
            guard git_tag_lookup(&tag, repo, &oid) == 0 else { return nil }
            defer { git_tag_free(tag) }
            return git_tag_tagger(tag)?.pointee.when
        }
        guard key != "taggerdate", var oid = ref.commit else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo, &oid) == 0 else { return nil }
        defer { git_commit_free(commit) }
        return key == "authordate" ? git_commit_author(commit)?.pointee.when : git_commit_committer(commit)?.pointee.when
    }

    // MARK: - Filters

    /// Whether `ancestor` can be reached from `descendant` (or is the same commit).
    static func isAncestor(repo: OpaquePointer, _ ancestor: git_oid, of descendant: git_oid) -> Bool {
        var a = ancestor, d = descendant
        return git_oid_equal(&a, &d) != 0 || git_graph_descendant_of(repo, &d, &a) == 1
    }

    // MARK: - Formatting

    /// Expands a `%(atom)` format for one ref. `quoting` applies to the atoms, not the text around them.
    static func format(_ format: String, ref: GitRefInfo, repo: OpaquePointer, head: String?,
                       quoting: GitQuoting? = nil) -> String {
        var result = ""
        var rest = Substring(format)
        while let percent = rest.firstIndex(of: "%") {
            result += rest[..<percent]
            let after = rest.index(after: percent)
            guard after < rest.endIndex else {
                result += "%"
                rest = rest[after...]
                break
            }
            if rest[after] == "%" {
                result += "%"
                rest = rest[rest.index(after: after)...]
            } else if rest[after] == "(", let close = rest[after...].firstIndex(of: ")") {
                let value = atom(String(rest[rest.index(after: after)..<close]), ref: ref, repo: repo, head: head)
                result += quoting?.quote(value) ?? value
                rest = rest[rest.index(after: close)...]
            } else if let end = rest.index(after, offsetBy: 2, limitedBy: rest.endIndex),
                      let byte = UInt8(rest[after..<end], radix: 16) {
                result.unicodeScalars.append(Unicode.Scalar(byte))
                rest = rest[end...]
            } else {
                result += "%"
                rest = rest[after...]
            }
        }
        return result + rest
    }

    private static func atom(_ text: String, ref: GitRefInfo, repo: OpaquePointer, head: String?) -> String {
        var name = text
        var modifier = ""
        if let colon = text.firstIndex(of: ":") {
            name = String(text[..<colon])
            modifier = String(text[text.index(after: colon)...])
        }
        let peeled = name.hasPrefix("*")
        if peeled { name.removeFirst() }

        func shortName(_ full: String) -> String {
            if modifier == "short" { return GitWorktreeStatus.shortRefName(full) }
            for prefix in ["lstrip=", "strip="] where modifier.hasPrefix(prefix) {
                let parts = full.split(separator: "/")
                let count = Int(modifier.dropFirst(prefix.count)) ?? 0
                return parts.dropFirst(count >= 0 ? count : max(parts.count + count, 0)).joined(separator: "/")
            }
            return full
        }
        func hash(_ oid: git_oid) -> String {
            var oid = oid
            if modifier == "short" { return oidShortString(&oid) }
            if modifier.hasPrefix("short="), let length = Int(modifier.dropFirst(6)) {
                return oidShortString(&oid, length: max(length, 4))
            }
            return oidFullString(&oid)
        }
        func when(_ time: git_time?) -> String {
            guard let time else { return "" }
            let style = modifier.isEmpty ? GitDate.Style() : ((try? GitDate.Style(modifier)) ?? GitDate.Style())
            return GitDate.format(time, style: style)
        }
        func person(_ signature: UnsafePointer<git_signature>?, _ field: String) -> String {
            guard let signature = signature?.pointee else { return "" }
            let personName = signature.name.map { String(cString: $0) } ?? ""
            let email = signature.email.map { String(cString: $0) } ?? ""
            switch field {
            case "name": return personName
            case "email": return modifier == "trim" ? email : "<\(email)>"
            case "date": return when(signature.when)
            default: return "\(personName) <\(email)> \(GitDate.format(signature.when, style: .init(mode: .raw)))"
            }
        }
        func withCommit<T>(_ body: (OpaquePointer) -> T) -> T? {
            guard var oid = ref.commit else { return nil }
            var commit: OpaquePointer?
            guard git_commit_lookup(&commit, repo, &oid) == 0, let commit else { return nil }
            defer { git_commit_free(commit) }
            return body(commit)
        }
        func withTag<T>(_ body: (OpaquePointer) -> T) -> T? {
            guard ref.type == GIT_OBJECT_TAG, !peeled else { return nil }
            var oid = ref.oid
            var tag: OpaquePointer?
            guard git_tag_lookup(&tag, repo, &oid) == 0, let tag else { return nil }
            defer { git_tag_free(tag) }
            return body(tag)
        }
        func message() -> String {
            withTag { git_tag_message($0).map { String(cString: $0) } ?? "" }
                ?? withCommit { git_commit_message($0).map { String(cString: $0) } ?? "" } ?? ""
        }
        func upstream() -> (ref: String, track: String, trackShort: String)? {
            guard ref.name.hasPrefix("refs/heads/") else { return nil }
            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            guard git_branch_upstream_name(&buffer, repo, ref.name) == 0, let pointer = buffer.ptr else { return nil }
            let upstreamRef = String(cString: pointer)
            var theirs = git_oid()
            guard git_reference_name_to_id(&theirs, repo, upstreamRef) == 0 else { return (upstreamRef, "[gone]", "") }
            var mine = ref.commit ?? ref.oid
            var ahead = 0
            var behind = 0
            git_graph_ahead_behind(&ahead, &behind, repo, &mine, &theirs)
            var parts: [String] = []
            if ahead > 0 { parts.append("ahead \(ahead)") }
            if behind > 0 { parts.append("behind \(behind)") }
            let symbol = ahead > 0 && behind > 0 ? "<>" : (ahead > 0 ? ">" : (behind > 0 ? "<" : "="))
            return (upstreamRef, parts.isEmpty ? "" : "[\(parts.joined(separator: ", "))]", symbol)
        }

        switch name {
        case "refname": return shortName(ref.name)
        case "objectname":
            // The `*` form only has a value for tags, which point at something else.
            if peeled { return ref.type == GIT_OBJECT_TAG ? (ref.commit.map(hash) ?? "") : "" }
            return hash(ref.oid)
        case "objecttype":
            if peeled { return ref.type == GIT_OBJECT_TAG ? "commit" : "" }
            return git_object_type2string(ref.type).map { String(cString: $0) } ?? ""
        case "HEAD": return ref.name == head ? "*" : " "
        case "symref": return ref.symbolicTarget.map(shortName) ?? ""
        case "upstream", "push":
            guard let info = upstream() else { return "" }
            switch modifier {
            case "track": return info.track
            case "trackshort": return info.trackShort
            case "remotename": return info.ref.split(separator: "/").dropFirst(2).first.map(String.init) ?? ""
            default: return shortName(info.ref)
            }
        case "subject": return GitCommitFormatter.split(message: message()).subject
        case "body": return GitCommitFormatter.split(message: message()).body
        case "contents":
            switch modifier {
            case "subject": return GitCommitFormatter.split(message: message()).subject
            case "body": return GitCommitFormatter.split(message: message()).body
            default: return message()
            }
        case "authorname": return withCommit { person(git_commit_author($0), "name") } ?? ""
        case "authoremail": return withCommit { person(git_commit_author($0), "email") } ?? ""
        case "authordate": return withCommit { person(git_commit_author($0), "date") } ?? ""
        case "author": return withCommit { person(git_commit_author($0), "") } ?? ""
        case "committername": return withCommit { person(git_commit_committer($0), "name") } ?? ""
        case "committeremail": return withCommit { person(git_commit_committer($0), "email") } ?? ""
        case "committerdate": return withCommit { person(git_commit_committer($0), "date") } ?? ""
        case "committer": return withCommit { person(git_commit_committer($0), "") } ?? ""
        case "taggername": return withTag { person(git_tag_tagger($0), "name") } ?? ""
        case "taggeremail": return withTag { person(git_tag_tagger($0), "email") } ?? ""
        case "taggerdate": return withTag { person(git_tag_tagger($0), "date") } ?? ""
        case "tagger": return withTag { person(git_tag_tagger($0), "") } ?? ""
        case "creatordate":
            return withTag { person(git_tag_tagger($0), "date") } ?? withCommit { person(git_commit_committer($0), "date") } ?? ""
        case "creator":
            return withTag { person(git_tag_tagger($0), "") } ?? withCommit { person(git_commit_committer($0), "") } ?? ""
        case "tag": return withTag { git_tag_name($0).map { String(cString: $0) } ?? "" } ?? ""
        case "tree": return withCommit { git_commit_tree_id($0).map { oidFullString($0) } ?? "" } ?? ""
        case "parent":
            return withCommit { commit in
                (0..<git_commit_parentcount(commit)).compactMap { git_commit_parent_id(commit, $0) }
                    .map { oidFullString($0) }.joined(separator: " ")
            } ?? ""
        case "color":
            let codes = ["reset": "0", "red": "31", "green": "32", "yellow": "33", "blue": "34",
                         "magenta": "35", "cyan": "36", "white": "37", "bold": "1"]
            return codes[modifier].map { "\u{1b}[\($0)m" } ?? ""
        default: return ""
        }
    }
}

#endif
