#if !targetEnvironment(macCatalyst)

import Foundation

/// Progress and ref bookkeeping for one fetch or push.
final class GitRemoteSession: @unchecked Sendable {
    struct RefUpdate {
        var name: String
        var old: git_oid
        var new: git_oid
    }

    let reporter: GitProgressReporter
    private let status: @Sendable (String) -> Void
    /// Local refs the fetch created, moved or removed.
    private(set) var updates: [RefUpdate] = []
    /// What a push is about to change on the remote: its current value and ours.
    private(set) var negotiated: [(source: String, destination: String, old: git_oid, new: git_oid)] = []
    /// Refs the remote refused, with its reason.
    private(set) var rejected: [(name: String, reason: String)] = []
    /// Called once the remote's current values are known; returning false
    /// stops the push before anything is sent.
    var shouldPush: (() -> Bool)?
    private var finishedReceiving = false
    private var finishedDeltas = false
    private var finishedIndexing = false
    private var sideband = ""

    private let quiet: Bool

    init(reporter: GitProgressReporter, quiet: Bool = false, status: @escaping @Sendable (String) -> Void) {
        self.reporter = reporter
        self.quiet = quiet
        self.status = status
    }

    func resetNegotiation() {
        negotiated = []
        rejected = []
    }

    /// Points `callbacks` at this session, which must outlive the operation.
    func install(into callbacks: inout git_remote_callbacks) {
        callbacks.payload = Unmanaged.passUnretained(self).toOpaque()

        callbacks.transfer_progress = { stats, payload in
            guard let stats = stats?.pointee, let payload else { return 0 }
            Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue().transfer(stats)
            return 0
        }
        callbacks.update_refs = { name, old, new, _, payload in
            guard let name, let old, let new, let payload else { return 0 }
            let session = Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue()
            session.updates.append(RefUpdate(name: String(cString: name), old: old.pointee, new: new.pointee))
            return 0
        }
        callbacks.push_transfer_progress = { current, total, bytes, payload in
            guard let payload, total > 0 else { return 0 }
            let session = Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue()
            session.reporter.report(phase: "Writing", current: Int(current), total: Int(total),
                                    suffix: "  \(formatBytes(Int(bytes)))")
            return 0
        }
        callbacks.push_negotiation = { updates, count, payload in
            guard let updates, let payload else { return 0 }
            let session = Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue()
            for index in 0..<count {
                guard let update = updates[index]?.pointee else { continue }
                session.negotiated.append((update.src_refname.map { String(cString: $0) } ?? "",
                                           update.dst_refname.map { String(cString: $0) } ?? "",
                                           update.src, update.dst))
            }
            return session.shouldPush?() == false ? GIT_EUSER.rawValue : 0
        }
        callbacks.push_update_reference = { name, reason, payload in
            guard let name, let reason, let payload else { return 0 }
            let session = Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue()
            session.rejected.append((String(cString: name), String(cString: reason)))
            return 0
        }
        callbacks.sideband_progress = { text, length, payload in
            guard let text, let payload else { return 0 }
            let session = Unmanaged<GitRemoteSession>.fromOpaque(payload).takeUnretainedValue()
            session.remoteMessage(String(decoding: UnsafeRawBufferPointer(start: text, count: Int(length)), as: UTF8.self))
            return 0
        }
    }

    private func transfer(_ stats: git_indexer_progress) {
        let total = Int(stats.total_objects)
        let received = Int(stats.received_objects)
        let indexed = Int(stats.indexed_objects)
        let deltas = Int(stats.total_deltas)
        let bytes = "  \(formatBytes(Int(stats.received_bytes)))"
        if received < total {
            reporter.report(phase: "Receiving", current: received, total: total, suffix: bytes)
        } else if !finishedReceiving {
            finishedReceiving = true
            reporter.report(phase: "Receiving", current: total, total: total, suffix: bytes)
        } else if deltas > 0, Int(stats.indexed_deltas) < deltas {
            reporter.report(phase: "Resolving deltas", current: Int(stats.indexed_deltas), total: deltas)
        } else if deltas > 0, !finishedDeltas {
            finishedDeltas = true
            reporter.report(phase: "Resolving deltas", current: deltas, total: deltas)
        } else if indexed < total {
            reporter.report(phase: "Indexing", current: indexed, total: total)
        } else if !finishedIndexing {
            finishedIndexing = true
            reporter.report(phase: "Indexing", current: total, total: total)
        }
    }

    /// Server messages arrive in pieces; print them a line at a time.
    private func remoteMessage(_ text: String) {
        sideband += text
        // Scalars, not characters: "\r\n" is a single Swift character.
        while let end = sideband.unicodeScalars.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            let line = String(sideband.unicodeScalars[..<end])
            // A lone carriage return ends a progress update; our own bar covers those.
            let after = sideband.unicodeScalars.index(after: end)
            let isCRLF = sideband.unicodeScalars[end] == "\r" && after < sideband.unicodeScalars.endIndex
                && sideband.unicodeScalars[after] == "\n"
            let isProgress = (sideband.unicodeScalars[end] == "\r" && !isCRLF) || line.hasSuffix("%") || line.contains("objects")
            sideband = String(sideband.unicodeScalars[(isCRLF ? sideband.unicodeScalars.index(after: after) : after)...])
            if !isProgress, !quiet, !line.trimmingCharacters(in: .whitespaces).isEmpty { status("remote: \(line)\r\n") }
        }
    }
}

/// Remote lookups and the reports git prints after a transfer.
enum GitRemoteSupport {
    /// The remote a bare `git fetch` or `git push` talks to: the current
    /// branch's, else `origin`, else the only one configured.
    static func defaultRemote(repo: OpaquePointer) -> String? {
        let branch = GitWorktreeStatus.branchInfo(repo: repo, aheadBehind: false)
        let all = remoteNames(repo: repo)
        if let name = branch.name, let remote = configString(repo: repo, "branch.\(name).remote"), remote != "." {
            return remote
        }
        if all.contains("origin") { return "origin" }
        return all.count == 1 ? all[0] : nil
    }

    static func remoteNames(repo: OpaquePointer) -> [String] {
        var list = git_strarray()
        guard git_remote_list(&list, repo) == 0 else { return [] }
        defer { git_strarray_dispose(&list) }
        return (0..<list.count).compactMap { list.strings[$0].map { String(cString: $0) } }
    }

    static func configString(repo: OpaquePointer, _ key: String) -> String? {
        var config: OpaquePointer?
        guard git_repository_config(&config, repo) == 0 else { return nil }
        defer { git_config_free(config) }
        var buffer = git_buf()
        defer { git_buf_dispose(&buffer) }
        guard git_config_get_string_buf(&buffer, config, key) == 0, let pointer = buffer.ptr else { return nil }
        return String(cString: pointer)
    }

    /// Opens a configured remote, or an unnamed one for a URL or path. The
    /// caller frees it.
    static func open(repo: OpaquePointer, _ name: String) throws -> (remote: OpaquePointer, configured: Bool) {
        var remote: OpaquePointer?
        if git_remote_lookup(&remote, repo, name) == 0, let remote { return (remote, true) }
        let looksLikeLocation = name.contains("/") || name.contains(":") || name == "." || name == ".."
        guard looksLikeLocation, git_remote_create_anonymous(&remote, repo, name) == 0, let remote else {
            throw GitError.invalidArguments(
                "'\(name)' does not appear to be a git repository\n"
                + "fatal: Could not read from remote repository.\n\n"
                + "Please make sure you have the correct access rights\nand the repository exists.")
        }
        return (remote, false)
    }

    /// The URL as git shows it after "From": no trailing slash or `.git`.
    static func displayURL(_ url: String) -> String {
        var text = url
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        return text
    }

    /// Turns a libgit2 transport error into the lines git prints.
    static func transportFailure(_ url: String) -> GitError {
        let detail = git_error_last()?.pointee.message.map { String(cString: $0) } ?? "unknown error"
        return .invalidArguments(
            "\(detail)\nfatal: Could not read from remote repository.\n\n"
            + "Please make sure you have the correct access rights\nand the repository exists.")
    }

    // MARK: - Fetch report

    /// The table git prints after a fetch, one row per ref that changed.
    static func fetchReport(repo: OpaquePointer, url: String, updates: [GitRemoteSession.RefUpdate],
                            requested: [String]) -> [String] {
        var rows: [(flag: String, summary: String, from: String, to: String, note: String)] = []
        for name in requested {
            let short = GitWorktreeStatus.shortRefName(name.hasPrefix("refs/") ? name : "refs/heads/\(name)")
            rows.append(("*", name.contains("refs/tags/") ? "tag" : "branch", short, "FETCH_HEAD", ""))
        }
        for update in updates {
            var old = update.old
            var new = update.new
            let isTag = update.name.hasPrefix("refs/tags/")
            let local = GitWorktreeStatus.shortRefName(update.name)
            // "origin/main" came from "main" on the remote.
            let source = update.name.hasPrefix("refs/remotes/")
                ? local.split(separator: "/").dropFirst().joined(separator: "/") : local
            if git_oid_is_zero(&new) != 0 {
                rows.append(("-", "[deleted]", "(none)", local, ""))
            } else if git_oid_is_zero(&old) != 0 {
                let kind = isTag ? "[new tag]" : (update.name.hasPrefix("refs/remotes/") ? "[new branch]" : "[new ref]")
                rows.append(("*", kind, source, local, ""))
            } else if git_oid_equal(&old, &new) != 0 {
                continue
            } else if git_graph_descendant_of(repo, &new, &old) == 1 || !hasObject(repo, &new) {
                // An object we have not downloaded (--dry-run) is assumed to be ahead.
                rows.append((" ", "\(oidShortString(&old))..\(oidShortString(&new))", source, local, ""))
            } else if isTag {
                rows.append(("t", "[tag update]", source, local, ""))
            } else {
                rows.append(("+", "\(oidShortString(&old))...\(oidShortString(&new))", source, local, "  (forced update)"))
            }
        }
        guard !rows.isEmpty else { return [] }
        let width = max(rows.map { $0.from.count }.max() ?? 0, 10)
        return ["From \(displayURL(url))"] + rows.map { row in
            let summary = row.summary.padding(toLength: max(17, row.summary.count), withPad: " ", startingAt: 0)
            let from = row.from.padding(toLength: width, withPad: " ", startingAt: 0)
            return " \(row.flag) \(summary) \(from) -> \(row.to)\(row.note)"
        }
    }

    private static func hasObject(_ repo: OpaquePointer, _ oid: inout git_oid) -> Bool {
        var object: OpaquePointer?
        defer { git_object_free(object) }
        return git_object_lookup(&object, repo, &oid, GIT_OBJECT_ANY) == 0
    }

    // MARK: - Push refspecs

    struct PushSpec {
        /// Local ref, or "" to delete the destination.
        var source: String
        var destination: String
        var force: Bool
        /// The source as typed (`HEAD`), for the status table.
        var typed: String?

        var refspec: String { (force ? "+" : "") + source + ":" + destination }
        var shortSource: String { typed ?? (source.isEmpty ? "" : GitWorktreeStatus.shortRefName(source)) }
        var shortDestination: String { GitWorktreeStatus.shortRefName(destination) }
    }

    /// Expands what the user typed (`main`, `HEAD`, `src:dst`, `:gone`,
    /// `tag v1`) into a full refspec.
    static func pushSpec(repo: OpaquePointer, _ text: String, force: Bool, delete: Bool) throws -> PushSpec {
        var body = text
        var forced = force
        if body.hasPrefix("+") {
            forced = true
            body.removeFirst()
        }
        var sourceText = body
        var destinationText: String?
        if let colon = body.firstIndex(of: ":") {
            sourceText = String(body[..<colon])
            destinationText = String(body[body.index(after: colon)...])
        }
        if delete {
            destinationText = destinationText ?? sourceText
            sourceText = ""
        }

        var source = ""
        if !sourceText.isEmpty {
            var reference: OpaquePointer?
            if sourceText == "HEAD" || sourceText == "@" {
                guard git_repository_head(&reference, repo) == 0, let reference else {
                    throw GitError.invalidArguments("HEAD does not point to a commit")
                }
                source = String(cString: git_reference_name(reference))
                git_reference_free(reference)
            } else if git_reference_dwim(&reference, repo, sourceText) == 0, let reference {
                source = String(cString: git_reference_name(reference))
                git_reference_free(reference)
            } else if GitRevisions.isRevision(repo: repo, sourceText) {
                // A bare commit can be pushed, but only to a named destination.
                var oid = try GitRevisions.oid(repo: repo, sourceText)
                source = oidFullString(&oid)
            } else {
                throw GitError.failed("src refspec \(sourceText) does not match any")
            }
        }

        var destination = destinationText ?? ""
        if destination.isEmpty {
            guard source.hasPrefix("refs/") else {
                throw GitError.failed("The destination you provided is not a full refname (i.e.,\nstarting with \"refs/\").")
            }
            destination = source == "HEAD" ? "refs/heads/HEAD" : source
        } else if !destination.hasPrefix("refs/") {
            // Follow the kind of ref being pushed; a deletion looks at our
            // tracking refs to tell a tag from a branch.
            if source.hasPrefix("refs/tags/") {
                destination = "refs/tags/\(destination)"
            } else if source.isEmpty, git_reference_name_to_id_exists(repo, "refs/tags/\(destination)"),
                      !git_reference_name_to_id_exists(repo, "refs/heads/\(destination)") {
                destination = "refs/tags/\(destination)"
            } else {
                destination = "refs/heads/\(destination)"
            }
        }
        let typed = sourceText == "HEAD" || sourceText == "@" ? "HEAD" : nil
        return PushSpec(source: source, destination: destination, force: forced, typed: typed)
    }

    private static func git_reference_name_to_id_exists(_ repo: OpaquePointer, _ name: String) -> Bool {
        var oid = git_oid()
        return git_reference_name_to_id(&oid, repo, name) == 0
    }
}

/// Runs `body` with a `git_strarray` for `strings`, or nil when there are none.
func withGitStrarray<Result>(_ strings: [String], _ body: (UnsafePointer<git_strarray>?) -> Result) -> Result {
    guard !strings.isEmpty else { return body(nil) }
    return GitPathspec.withStrArray(strings) { body(UnsafePointer($0)) }
}

#endif
