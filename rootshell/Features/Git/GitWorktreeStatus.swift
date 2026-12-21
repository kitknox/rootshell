#if !targetEnvironment(macCatalyst)

import Foundation

/// A snapshot of HEAD, index and working tree, with the writers for
/// `git status` output. Also used by `git commit` when there is nothing to
/// record.
struct GitWorktreeStatus {
    enum UntrackedMode { case none, normal, all }

    struct Query {
        var untracked = UntrackedMode.normal
        var ignored = false
        var renames = true
        var aheadBehind = true
        /// Paths as typed, relative to the shell directory.
        var paths: [String] = []
    }

    /// A tracked path. `index` and `worktree` are the X and Y columns of the
    /// short format.
    struct Change {
        var path: String
        var origPath: String?
        var index: Character
        var worktree: Character
        var similarity = 0
        var headMode: UInt16 = 0
        var indexMode: UInt16 = 0
        var workMode: UInt16 = 0
        var headOid = ""
        var indexOid = ""
        /// Stage modes and ids (ancestor, ours, theirs) for an unmerged path.
        var stages: [(mode: UInt16, oid: String)]?

        var isUnmerged: Bool { stages != nil }
    }

    struct Branch {
        /// Short branch name; nil when HEAD is detached.
        var name: String?
        var unborn = false
        var headOid: String?
        /// "at v1.0" or "from 1a2b3c4" for a detached HEAD.
        var detached: (target: String, at: Bool)?
        var upstream: String?
        var upstreamGone = false
        var ahead = 0
        var behind = 0
    }

    var branch = Branch()
    var changes: [Change] = []
    var untracked: [String] = []
    var ignored: [String] = []
    var state = GIT_REPOSITORY_STATE_NONE
    /// Abbreviated commit being picked or reverted, or the rebase target.
    var stateCommit: String?
    var rebaseBranch: String?
    var prefix: [String] = []
    var query = Query()
    var quoteNonASCII = false
    private var zeroOid = String(repeating: "0", count: 40)

    var hasUnmerged: Bool { changes.contains(where: \.isUnmerged) }
    var hasStaged: Bool { changes.contains { !$0.isUnmerged && $0.index != " " } }
    var hasUnstaged: Bool { changes.contains { $0.isUnmerged || $0.worktree != " " } }

    // MARK: - Collect

    static func collect(repo: OpaquePointer, workingDirectory: String?, query: Query) throws -> GitWorktreeStatus {
        var status = GitWorktreeStatus()
        status.query = query
        status.prefix = GitPathspec.prefix(repo: repo, workingDirectory: workingDirectory)
        status.state = git_repository_state_t(UInt32(git_repository_state(repo)))
        status.zeroOid = String(repeating: "0", count: git_repository_oid_type(repo) == GIT_OID_SHA256 ? 64 : 40)
        status.quoteNonASCII = configBool(repo: repo, "core.quotepath") ?? false
        status.branch = branchInfo(repo: repo, aheadBehind: query.aheadBehind)
        status.readOperation(repo: repo)

        var index: OpaquePointer?
        try lg2Check(git_repository_index(&index, repo), "failed to open index")
        defer { git_index_free(index) }

        var opts = git_status_options()
        git_status_options_init(&opts, UInt32(GIT_STATUS_OPTIONS_VERSION))
        opts.show = GIT_STATUS_SHOW_INDEX_AND_WORKDIR
        opts.renames = query.renames ? GIT_STATUS_RENAMES_HEAD_TO_INDEX : GIT_STATUS_RENAMES_NONE
        opts.flags = GIT_STATUS_SORT_CASE_SENSITIVELY.rawValue
        switch query.untracked {
        case .none: opts.flags |= GIT_STATUS_EXCLUDE_UNTRACKED.rawValue
        case .normal: opts.flags |= GIT_STATUS_INCLUDE_UNTRACKED.rawValue
        case .all: opts.flags |= GIT_STATUS_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_RECURSE_UNTRACKED_DIRS.rawValue
        }
        if query.ignored { opts.flags |= GIT_STATUS_INCLUDE_IGNORED.rawValue }

        let specs = try GitPathspec.resolve(repo: repo, workingDirectory: workingDirectory,
                                            paths: query.paths, index: index)
        try GitPathspec.withStrArray(specs) { array in
            opts.pathspec = array.pointee
            var list: OpaquePointer?
            try lg2Check(git_status_workdir(&list, repo, &opts), "failed to get status")
            defer { git_status_free(list) }
            for i in 0..<git_status_entrycount(list) {
                guard let entry = git_status_byindex(list, i) else { continue }
                status.add(entry.pointee, index: index)
            }
        }
        return status
    }

    private mutating func add(_ entry: git_status_entry, index: OpaquePointer?) {
        let flags = entry.status.rawValue
        func has(_ flag: git_status_t) -> Bool { flags & flag.rawValue != 0 }
        let staged = entry.head_to_index?.pointee
        let unstaged = entry.index_to_workdir?.pointee
        let path = staged?.new_file.path.map { String(cString: $0) }
            ?? unstaged?.old_file.path.map { String(cString: $0) } ?? ""

        if has(GIT_STATUS_CONFLICTED) {
            var ancestor: UnsafePointer<git_index_entry>?
            var ours: UnsafePointer<git_index_entry>?
            var theirs: UnsafePointer<git_index_entry>?
            git_index_conflict_get(&ancestor, &ours, &theirs, index, path)
            let stages = [ancestor, ours, theirs].map { stage -> (mode: UInt16, oid: String) in
                guard let stage else { return (0, zeroOid) }
                var oid = stage.pointee.id
                return (UInt16(truncatingIfNeeded: stage.pointee.mode), oidFullString(&oid))
            }
            let codes: (Character, Character)
            switch (ancestor != nil, ours != nil, theirs != nil) {
            case (true, false, false): codes = ("D", "D")
            case (false, true, false): codes = ("A", "U")
            case (true, true, false): codes = ("U", "D")
            case (false, false, true): codes = ("U", "A")
            case (true, false, true): codes = ("D", "U")
            case (false, true, true): codes = ("A", "A")
            default: codes = ("U", "U")
            }
            var change = Change(path: path, index: codes.0, worktree: codes.1)
            change.stages = stages
            change.workMode = unstaged?.new_file.mode ?? 0
            changes.append(change)
            return
        }
        if has(GIT_STATUS_IGNORED) {
            ignored.append(path)
            return
        }

        let indexFlags = GIT_STATUS_INDEX_NEW.rawValue | GIT_STATUS_INDEX_MODIFIED.rawValue |
            GIT_STATUS_INDEX_DELETED.rawValue | GIT_STATUS_INDEX_RENAMED.rawValue |
            GIT_STATUS_INDEX_TYPECHANGE.rawValue | GIT_STATUS_INDEX_COPIED.rawValue
        let isUntracked = has(GIT_STATUS_WORKDIR_NEW)
        // `git rm --cached` leaves one entry that is both staged and untracked.
        if isUntracked { untracked.append(path) }
        if isUntracked && flags & indexFlags == 0 { return }

        var x: Character = " "
        if has(GIT_STATUS_INDEX_RENAMED) { x = "R" }
        else if has(GIT_STATUS_INDEX_COPIED) { x = "C" }
        else if has(GIT_STATUS_INDEX_NEW) { x = "A" }
        else if has(GIT_STATUS_INDEX_DELETED) { x = "D" }
        else if has(GIT_STATUS_INDEX_TYPECHANGE) { x = "T" }
        else if has(GIT_STATUS_INDEX_MODIFIED) { x = "M" }

        var y: Character = " "
        if has(GIT_STATUS_WORKDIR_DELETED) { y = "D" }
        else if has(GIT_STATUS_WORKDIR_TYPECHANGE) { y = "T" }
        else if has(GIT_STATUS_WORKDIR_MODIFIED) { y = "M" }
        guard x != " " || y != " " else { return }

        var change = Change(path: path, index: x, worktree: y)
        if x == "R" || x == "C", let staged {
            change.origPath = staged.old_file.path.map { String(cString: $0) }
            change.similarity = Int(staged.similarity)
        }
        func oid(_ file: git_diff_file) -> String {
            var id = file.id
            return file.mode == 0 ? zeroOid : oidFullString(&id)
        }
        if let staged {
            change.headMode = staged.old_file.mode
            change.headOid = oid(staged.old_file)
            change.indexMode = staged.new_file.mode
            change.indexOid = oid(staged.new_file)
        } else if let unstaged {
            change.headMode = unstaged.old_file.mode
            change.headOid = oid(unstaged.old_file)
            change.indexMode = change.headMode
            change.indexOid = change.headOid
        }
        if let unstaged, !isUntracked {
            change.workMode = unstaged.new_file.mode
        } else if !isUntracked {
            change.workMode = change.indexMode
        }
        changes.append(change)
    }

    // MARK: - Branch and operation state

    private static func configBool(repo: OpaquePointer, _ key: String) -> Bool? {
        var config: OpaquePointer?
        guard git_repository_config(&config, repo) == 0 else { return nil }
        defer { git_config_free(config) }
        var value: Int32 = 0
        return git_config_get_bool(&value, config, key) == 0 ? value != 0 : nil
    }

    static func branchInfo(repo: OpaquePointer, aheadBehind: Bool = true) -> Branch {
        var branch = Branch()
        var head: OpaquePointer?
        let result = git_repository_head(&head, repo)
        defer { git_reference_free(head) }

        var refName: String?
        if result == GIT_EUNBORNBRANCH.rawValue {
            branch.unborn = true
            var symbolic: OpaquePointer?
            if git_reference_lookup(&symbolic, repo, "HEAD") == 0 {
                defer { git_reference_free(symbolic) }
                refName = git_reference_symbolic_target(symbolic).map { String(cString: $0) }
            }
        } else if result == 0, let head {
            if var oid = git_reference_target(head)?.pointee {
                branch.headOid = oidFullString(&oid)
            }
            if git_reference_is_branch(head) != 0 {
                refName = String(cString: git_reference_name(head))
            } else {
                branch.detached = detachedTarget(repo: repo, headOid: branch.headOid)
            }
        }
        guard let refName else { return branch }
        branch.name = refName.hasPrefix("refs/heads/") ? String(refName.dropFirst("refs/heads/".count)) : refName

        var buf = git_buf()
        defer { git_buf_dispose(&buf) }
        guard git_branch_upstream_name(&buf, repo, refName) == 0, let ptr = buf.ptr else { return branch }
        let upstreamRef = String(cString: ptr)
        branch.upstream = shortRefName(upstreamRef)

        var upstreamOid = git_oid()
        guard git_reference_name_to_id(&upstreamOid, repo, upstreamRef) == 0 else {
            branch.upstreamGone = true
            return branch
        }
        var localOid = git_oid()
        guard git_reference_name_to_id(&localOid, repo, refName) == 0 else { return branch }
        if aheadBehind {
            var ahead = 0
            var behind = 0
            if git_graph_ahead_behind(&ahead, &behind, repo, &localOid, &upstreamOid) == 0 {
                branch.ahead = ahead
                branch.behind = behind
            }
        } else if git_oid_equal(&localOid, &upstreamOid) == 0 {
            // Differs, but uncounted.
            branch.ahead = -1
        }
        return branch
    }

    static func shortRefName(_ name: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    /// Where HEAD was detached, from the last checkout in HEAD's reflog.
    private static func detachedTarget(repo: OpaquePointer, headOid: String?) -> (target: String, at: Bool)? {
        var reflog: OpaquePointer?
        guard git_reflog_read(&reflog, repo, "HEAD") == 0 else { return nil }
        defer { git_reflog_free(reflog) }
        for i in 0..<git_reflog_entrycount(reflog) {
            guard let entry = git_reflog_entry_byindex(reflog, i),
                  let raw = git_reflog_entry_message(entry) else { continue }
            let message = String(cString: raw)
            guard message.hasPrefix("checkout: moving from "),
                  let range = message.range(of: " to ", options: .backwards) else { continue }
            var target = String(message[range.upperBound...])
            var newOid = git_reflog_entry_id_new(entry).pointee
            // Only a branch, tag or remote name is shown as typed.
            var named: OpaquePointer?
            let isRef = git_reference_dwim(&named, repo, target) == 0
                && String(cString: git_reference_name(named)).hasPrefix("refs/")
            git_reference_free(named)
            if !isRef { target = oidShortString(&newOid) }
            return (target, oidFullString(&newOid) == headOid)
        }
        return nil
    }

    private mutating func readOperation(repo: OpaquePointer) {
        guard let gitDirC = git_repository_path(repo) else { return }
        let gitDir = String(cString: gitDirC)
        func read(_ name: String) -> String? {
            (try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent(name), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A sequence stopped between commits has a todo list but no head file.
        if state == GIT_REPOSITORY_STATE_NONE, let todo = read("sequencer/todo"), !todo.isEmpty {
            state = todo.hasPrefix("revert") ? GIT_REPOSITORY_STATE_REVERT_SEQUENCE : GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE
        }
        switch state {
        case GIT_REPOSITORY_STATE_CHERRYPICK, GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE:
            stateCommit = read("CHERRY_PICK_HEAD").map { String($0.prefix(7)) }
        case GIT_REPOSITORY_STATE_REVERT, GIT_REPOSITORY_STATE_REVERT_SEQUENCE:
            stateCommit = read("REVERT_HEAD").map { String($0.prefix(7)) }
        case GIT_REPOSITORY_STATE_REBASE, GIT_REPOSITORY_STATE_REBASE_INTERACTIVE, GIT_REPOSITORY_STATE_REBASE_MERGE:
            let directory = state == GIT_REPOSITORY_STATE_REBASE ? "rebase-apply" : "rebase-merge"
            stateCommit = read("\(directory)/onto").map { String($0.prefix(7)) }
            rebaseBranch = read("\(directory)/head-name").map { Self.shortRefName($0) }
        default:
            break
        }
    }

    private var isRebasing: Bool {
        state == GIT_REPOSITORY_STATE_REBASE || state == GIT_REPOSITORY_STATE_REBASE_INTERACTIVE ||
            state == GIT_REPOSITORY_STATE_REBASE_MERGE
    }

    // MARK: - Path display

    /// C-style quoting as git applies to unusual path names.
    static func quote(_ path: String, quoteNonASCII: Bool, quoteSpaces: Bool = false) -> String {
        var needsQuotes = false
        var result = ""
        for byte in path.utf8 {
            switch byte {
            case 0x22: result += "\\\""; needsQuotes = true
            case 0x5C: result += "\\\\"; needsQuotes = true
            case 0x07: result += "\\a"; needsQuotes = true
            case 0x08: result += "\\b"; needsQuotes = true
            case 0x09: result += "\\t"; needsQuotes = true
            case 0x0A: result += "\\n"; needsQuotes = true
            case 0x0B: result += "\\v"; needsQuotes = true
            case 0x0C: result += "\\f"; needsQuotes = true
            case 0x0D: result += "\\r"; needsQuotes = true
            case 0x00..<0x20, 0x7F:
                result += "\\" + String(byte, radix: 8).leftPadded(to: 3, with: "0")
                needsQuotes = true
            case 0x80... where quoteNonASCII:
                result += "\\" + String(byte, radix: 8)
                needsQuotes = true
            default:
                result.unicodeScalars.append(Unicode.Scalar(byte < 0x80 ? byte : 0x3F))
            }
        }
        // Rebuild from the original when no byte-level escaping happened so
        // multi-byte characters survive.
        if !needsQuotes {
            return quoteSpaces && path.contains(" ") ? "\"\(path)\"" : path
        }
        if !quoteNonASCII, path.utf8.contains(where: { $0 >= 0x80 }) {
            result = ""
            for scalar in path.unicodeScalars {
                switch scalar {
                case "\"": result += "\\\""
                case "\\": result += "\\\\"
                case "\u{07}": result += "\\a"
                case "\u{08}": result += "\\b"
                case "\t": result += "\\t"
                case "\n": result += "\\n"
                case "\u{0B}": result += "\\v"
                case "\u{0C}": result += "\\f"
                case "\r": result += "\\r"
                case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                    result += "\\" + String(scalar.value, radix: 8).leftPadded(to: 3, with: "0")
                default: result.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(result)\""
    }

    private func shown(_ path: String, relative: Bool, quoteSpaces: Bool = false) -> String {
        Self.quote(relative ? GitPathspec.display(path, prefix: prefix) : path,
                   quoteNonASCII: quoteNonASCII, quoteSpaces: quoteSpaces)
    }

    // MARK: - Long format

    func writeLong(to out: inout GitOutput) {
        writeLongHeader(to: &out)

        let staged = changes.filter { !$0.isUnmerged && $0.index != " " }
        let unmerged = changes.filter(\.isUnmerged)
        let unstaged = changes.filter { !$0.isUnmerged && $0.worktree != " " }
        // git only offers to unstage when the next commit comes from the index alone.
        let operationInProgress = [GIT_REPOSITORY_STATE_MERGE, GIT_REPOSITORY_STATE_CHERRYPICK,
                                   GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE].contains(state)

        func label(_ code: Character) -> String {
            let text: String
            switch code {
            case "A": text = "new file:"
            case "C": text = "copied:"
            case "D": text = "deleted:"
            case "M": text = "modified:"
            case "R": text = "renamed:"
            case "T": text = "typechange:"
            default: text = "unknown:"
            }
            return text.padding(toLength: 12, withPad: " ", startingAt: 0)
        }

        if !staged.isEmpty {
            out.line("Changes to be committed:")
            if !operationInProgress {
                out.line(branch.unborn
                    ? "  (use \"git rm --cached <file>...\" to unstage)"
                    : "  (use \"git restore --staged <file>...\" to unstage)")
            }
            for change in staged {
                var text = label(change.index)
                if let orig = change.origPath {
                    text += "\(shown(orig, relative: true)) -> \(shown(change.path, relative: true))"
                } else {
                    text += shown(change.path, relative: true)
                }
                out.line("\t" + GitStyle.fg(GitStyle.added, text))
            }
            out.line()
        }

        if !unmerged.isEmpty {
            out.line("Unmerged paths:")
            if !operationInProgress {
                out.line(branch.unborn
                    ? "  (use \"git rm --cached <file>...\" to unstage)"
                    : "  (use \"git restore --staged <file>...\" to unstage)")
            }
            let bothDeleted = unmerged.contains { $0.index == "D" && $0.worktree == "D" }
            let deleteModify = unmerged.contains { ($0.index == "D") != ($0.worktree == "D") }
            let notDeleted = unmerged.contains { $0.index != "D" && $0.worktree != "D" }
            if !bothDeleted {
                out.line(deleteModify
                    ? "  (use \"git add/rm <file>...\" as appropriate to mark resolution)"
                    : "  (use \"git add <file>...\" to mark resolution)")
            } else if !deleteModify && !notDeleted {
                out.line("  (use \"git rm <file>...\" to mark resolution)")
            } else {
                out.line("  (use \"git add/rm <file>...\" as appropriate to mark resolution)")
            }
            for change in unmerged {
                let how: String
                switch (change.index, change.worktree) {
                case ("D", "D"): how = "both deleted:"
                case ("A", "U"): how = "added by us:"
                case ("U", "D"): how = "deleted by them:"
                case ("U", "A"): how = "added by them:"
                case ("D", "U"): how = "deleted by us:"
                case ("A", "A"): how = "both added:"
                default: how = "both modified:"
                }
                let text = how.padding(toLength: 17, withPad: " ", startingAt: 0) + shown(change.path, relative: true)
                out.line("\t" + GitStyle.fg(GitStyle.deleted, text))
            }
            out.line()
        }

        if !unstaged.isEmpty {
            out.line("Changes not staged for commit:")
            out.line(unstaged.contains { $0.worktree == "D" }
                ? "  (use \"git add/rm <file>...\" to update what will be committed)"
                : "  (use \"git add <file>...\" to update what will be committed)")
            out.line("  (use \"git restore <file>...\" to discard changes in working directory)")
            for change in unstaged {
                out.line("\t" + GitStyle.fg(GitStyle.deleted, label(change.worktree) + shown(change.path, relative: true)))
            }
            out.line()
        }

        if !untracked.isEmpty {
            out.line("Untracked files:")
            out.line("  (use \"git add <file>...\" to include in what will be committed)")
            for path in untracked {
                out.line("\t" + GitStyle.fg(GitStyle.deleted, shown(path, relative: true)))
            }
            out.line()
        } else if query.untracked == .none, hasStaged {
            out.line("Untracked files not listed (use -u option to show untracked files)")
        }

        if !ignored.isEmpty {
            out.line("Ignored files:")
            out.line("  (use \"git add -f <file>...\" to include in what will be committed)")
            for path in ignored {
                out.line("\t" + GitStyle.fg(GitStyle.deleted, shown(path, relative: true)))
            }
            out.line()
        }

        guard !hasStaged else { return }
        // A resolved merge can be committed as it stands, so git says no more.
        if state == GIT_REPOSITORY_STATE_MERGE, unmerged.isEmpty { return }
        if hasUnstaged {
            out.line("no changes added to commit (use \"git add\" and/or \"git commit -a\")")
        } else if !untracked.isEmpty {
            out.line("nothing added to commit but untracked files present (use \"git add\" to track)")
        } else if branch.unborn {
            out.line("nothing to commit (create/copy files and use \"git add\" to track)")
        } else if query.untracked == .none {
            out.line("nothing to commit (use -u to show untracked files)")
        } else {
            out.line("nothing to commit, working tree clean")
        }
    }

    private func writeLongHeader(to out: inout GitOutput) {
        if isRebasing {
            out.line(GitStyle.fg(GitStyle.deleted, "rebase in progress; onto \(stateCommit ?? "unknown")"))
        } else if let name = branch.name {
            out.line("On branch \(name)")
        } else if let detached = branch.detached {
            out.line(GitStyle.fg(GitStyle.deleted, "HEAD detached \(detached.at ? "at" : "from") \(detached.target)"))
        } else {
            out.line(GitStyle.fg(GitStyle.deleted, "Not currently on any branch."))
        }

        if !isRebasing {
            let lines = Self.trackingLines(branch)
            for line in lines { out.line(line) }
            if !lines.isEmpty { out.line() }
        }

        writeOperation(to: &out)

        if branch.unborn {
            out.line()
            out.line("No commits yet")
            out.line()
        }
    }

    /// "Your branch is ahead of 'origin/main' by 2 commits." and its hint.
    static func trackingLines(_ branch: Branch) -> [String] {
        guard branch.name != nil, let upstream = branch.upstream else { return [] }
        func commits(_ count: Int) -> String { count == 1 ? "1 commit" : "\(count) commits" }
        if branch.upstreamGone {
            return ["Your branch is based on '\(upstream)', but the upstream is gone.",
                    "  (use \"git branch --unset-upstream\" to fixup)"]
        }
        if branch.ahead < 0 {
            return ["Your branch and '\(upstream)' refer to different commits.",
                    "  (use \"git status --ahead-behind\" for details)"]
        }
        if branch.ahead == 0 && branch.behind == 0 {
            return ["Your branch is up to date with '\(upstream)'."]
        }
        if branch.behind == 0 {
            return ["Your branch is ahead of '\(upstream)' by \(commits(branch.ahead)).",
                    "  (use \"git push\" to publish your local commits)"]
        }
        if branch.ahead == 0 {
            return ["Your branch is behind '\(upstream)' by \(commits(branch.behind)), and can be fast-forwarded.",
                    "  (use \"git pull\" to update your local branch)"]
        }
        return ["Your branch and '\(upstream)' have diverged,",
                "and have \(branch.ahead) and \(branch.behind) different commits each, respectively.",
                "  (use \"git pull\" if you want to integrate the remote branch with yours)"]
    }

    private func writeOperation(to out: inout GitOutput) {
        let unmerged = hasUnmerged
        switch state {
        case GIT_REPOSITORY_STATE_MERGE:
            if unmerged {
                out.line("You have unmerged paths.")
                out.line("  (fix conflicts and run \"git commit\")")
                out.line("  (use \"git merge --abort\" to abort the merge)")
            } else {
                out.line("All conflicts fixed but you are still merging.")
                out.line("  (use \"git commit\" to conclude merge)")
            }
        case GIT_REPOSITORY_STATE_REBASE, GIT_REPOSITORY_STATE_REBASE_INTERACTIVE, GIT_REPOSITORY_STATE_REBASE_MERGE:
            if let rebaseBranch, let stateCommit {
                out.line("You are currently rebasing branch '\(rebaseBranch)' on '\(stateCommit)'.")
            } else {
                out.line("You are currently rebasing.")
            }
            if unmerged {
                out.line("  (fix conflicts and then run \"git rebase --continue\")")
                out.line("  (use \"git rebase --skip\" to skip this patch)")
                out.line("  (use \"git rebase --abort\" to check out the original branch)")
            } else {
                out.line("  (all conflicts fixed: run \"git rebase --continue\")")
            }
        case GIT_REPOSITORY_STATE_CHERRYPICK, GIT_REPOSITORY_STATE_CHERRYPICK_SEQUENCE:
            if let stateCommit {
                out.line("You are currently cherry-picking commit \(stateCommit).")
            } else {
                out.line("Cherry-pick currently in progress.")
            }
            if unmerged {
                out.line("  (fix conflicts and run \"git cherry-pick --continue\")")
            } else if stateCommit == nil {
                out.line("  (run \"git cherry-pick --continue\" to continue)")
            } else {
                out.line("  (all conflicts fixed: run \"git cherry-pick --continue\")")
            }
            out.line("  (use \"git cherry-pick --skip\" to skip this patch)")
            out.line("  (use \"git cherry-pick --abort\" to cancel the cherry-pick operation)")
        case GIT_REPOSITORY_STATE_REVERT, GIT_REPOSITORY_STATE_REVERT_SEQUENCE:
            if let stateCommit {
                out.line("You are currently reverting commit \(stateCommit).")
            } else {
                out.line("Revert currently in progress.")
            }
            if unmerged {
                out.line("  (fix conflicts and run \"git revert --continue\")")
            } else if stateCommit == nil {
                out.line("  (run \"git revert --continue\" to continue)")
            } else {
                out.line("  (all conflicts fixed: run \"git revert --continue\")")
            }
            out.line("  (use \"git revert --skip\" to skip this patch)")
            out.line("  (use \"git revert --abort\" to cancel the revert operation)")
        default:
            return
        }
        out.line()
    }

    // MARK: - Short and porcelain v1

    func writeShort(to out: inout GitOutput, branch showBranch: Bool, porcelain: Bool, nulTerminated: Bool) {
        let end = nulTerminated ? "\0" : "\r\n"
        func color(_ color: GitStyle.Color, _ text: String) -> String {
            porcelain ? text : GitStyle.fg(color, text)
        }
        func path(_ path: String) -> String {
            nulTerminated ? (porcelain ? path : GitPathspec.display(path, prefix: prefix))
                : shown(path, relative: !porcelain, quoteSpaces: true)
        }

        if showBranch {
            var line = "## "
            if branch.unborn {
                line += "No commits yet on " + color(GitStyle.branch, branch.name ?? "HEAD")
            } else if let name = branch.name {
                line += color(GitStyle.branch, name)
            } else {
                line += color(GitStyle.deleted, "HEAD (no branch)")
            }
            if branch.name != nil, let upstream = branch.upstream {
                line += "..." + color(GitStyle.deleted, upstream)
                if branch.upstreamGone {
                    line += " [" + color(GitStyle.deleted, "gone") + "]"
                } else if branch.ahead < 0 {
                    line += " [different]"
                } else if branch.ahead > 0 || branch.behind > 0 {
                    var parts: [String] = []
                    if branch.ahead > 0 { parts.append("ahead " + color(GitStyle.added, "\(branch.ahead)")) }
                    if branch.behind > 0 { parts.append("behind " + color(GitStyle.deleted, "\(branch.behind)")) }
                    line += " [" + parts.joined(separator: ", ") + "]"
                }
            }
            out.raw(line + end)
        }

        for change in changes {
            var line: String
            if change.isUnmerged {
                line = color(GitStyle.deleted, "\(change.index)\(change.worktree)")
            } else {
                line = (change.index == " " ? " " : color(GitStyle.added, String(change.index)))
                    + (change.worktree == " " ? " " : color(GitStyle.deleted, String(change.worktree)))
            }
            line += " "
            if let orig = change.origPath {
                line += nulTerminated ? "\(path(change.path))\0\(path(orig))" : "\(path(orig)) -> \(path(change.path))"
            } else {
                line += path(change.path)
            }
            out.raw(line + end)
        }
        for item in untracked {
            out.raw(color(GitStyle.deleted, "??") + " " + path(item) + end)
        }
        for item in ignored {
            out.raw(color(GitStyle.deleted, "!!") + " " + path(item) + end)
        }
    }

    // MARK: - Porcelain v2

    func writePorcelainV2(to out: inout GitOutput, branch showBranch: Bool, nulTerminated: Bool) {
        let end = nulTerminated ? "\0" : "\r\n"
        func mode(_ value: UInt16) -> String {
            String(value, radix: 8).leftPadded(to: 6, with: "0")
        }
        func path(_ path: String) -> String {
            nulTerminated ? path : Self.quote(path, quoteNonASCII: quoteNonASCII)
        }

        if showBranch {
            out.raw("# branch.oid \(branch.headOid ?? "(initial)")" + end)
            out.raw("# branch.head \(branch.name ?? "(detached)")" + end)
            if branch.name != nil, let upstream = branch.upstream {
                out.raw("# branch.upstream \(upstream)" + end)
                if !branch.upstreamGone, branch.ahead >= 0 {
                    out.raw("# branch.ab +\(branch.ahead) -\(branch.behind)" + end)
                }
            }
        }

        for change in changes {
            let xy = "\(change.index == " " ? "." : change.index)\(change.worktree == " " ? "." : change.worktree)"
            if let stages = change.stages {
                let modes = stages.map { mode($0.mode) }.joined(separator: " ")
                let oids = stages.map(\.oid).joined(separator: " ")
                out.raw("u \(xy) N... \(modes) \(mode(change.workMode)) \(oids) \(path(change.path))" + end)
                continue
            }
            let common = "\(xy) N... \(mode(change.headMode)) \(mode(change.indexMode)) \(mode(change.workMode)) "
                + "\(change.headOid) \(change.indexOid)"
            if let orig = change.origPath {
                let separator = nulTerminated ? "\0" : "\t"
                out.raw("2 \(common) \(change.index)\(change.similarity) \(path(change.path))\(separator)\(path(orig))" + end)
            } else {
                out.raw("1 \(common) \(path(change.path))" + end)
            }
        }
        for item in untracked { out.raw("? \(path(item))" + end) }
        for item in ignored { out.raw("! \(path(item))" + end) }
    }
}

private extension String {
    func leftPadded(to length: Int, with pad: Character) -> String {
        count >= length ? self : String(repeating: pad, count: length - count) + self
    }
}

#endif
