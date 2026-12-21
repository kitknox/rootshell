#if !targetEnvironment(macCatalyst)

import Foundation

/// Diff options and output formats shared by `diff`, `show`, `log`, `stash`
/// and the summary printed by `commit`.
struct GitDiffOptions {
    enum Part { case patch, stat, shortstat, numstat, summary, nameOnly, nameStatus, raw }

    /// Options understood by `consume`, for merging into a command's table.
    static let optionSpec = [
        "p|u|patch", "s|no-patch", "stat=?", "shortstat", "numstat", "summary", "name-only", "name-status",
        "raw", "patch-with-stat", "U|unified=", "w|ignore-all-space", "b|ignore-space-change",
        "ignore-space-at-eol", "ignore-cr-at-eol", "ignore-blank-lines", "diff-filter=",
        "M|find-renames=?", "C|find-copies=?", "no-renames", "R", "a|text", "binary", "full-index",
        "minimal", "patience", "histogram", "diff-algorithm=", "inter-hunk-context=",
        "src-prefix=", "dst-prefix=", "no-prefix", "W|function-context", "indent-heuristic",
        "no-indent-heuristic", "ignore-submodules=?", "ext-diff", "no-ext-diff", "textconv",
        "no-textconv", "color-words=?", "word-diff=?", "color-moved=?", "no-color-moved",
        // Accepted for compatibility; they do not change the output here.
        "submodule=?", "z", "abbrev=?", "no-abbrev", "stat-width=", "stat-name-width=", "stat-count=",
        "stat-graph-width=", "compact-summary", "dirstat=?", "cumulative", "relative=?", "no-relative",
        "line-prefix=", "D|irreversible-delete", "B|break-rewrites=?", "l=", "find-copies-harder", "O=",
        "pickaxe-all", "pickaxe-regex", "ws-error-highlight=", "anchored=", "ita-invisible-in-index",
        "default-prefix", "color-moved-ws=", "word-diff-regex=", "patch-with-raw", "no-rename-empty",
        "rename-empty", "output-indicator-new=", "output-indicator-old=", "output-indicator-context=",
    ]

    var parts: [Part] = []
    var suppressed = false
    var filter: String?
    var renames = true
    var copies = false
    var renameThreshold: UInt16?
    var context: UInt32?
    var interHunk: UInt32?
    var flags: UInt32 = 0
    var sourcePrefix: String?
    var destinationPrefix: String?
    var fullIndex = false
    var statWidth: Int?
    /// `-z`: NUL-terminated names in the name and numstat formats.
    var nulTerminated = false

    var isDefault: Bool { parts.isEmpty && !suppressed }

    /// Applies one parsed option. Returns false for an option it doesn't own.
    mutating func consume(_ option: (name: String, value: String?)) throws -> Bool {
        func add(_ part: Part) {
            suppressed = false
            if !parts.contains(part) { parts.append(part) }
        }
        func number(_ text: String?) throws -> UInt32 {
            guard let text, let value = UInt32(text) else {
                throw GitError.usage("option `\(option.name)' expects a numerical value")
            }
            return value
        }
        func threshold(_ text: String?) -> UInt16? {
            guard var text, !text.isEmpty else { return nil }
            if text.hasSuffix("%") { text.removeLast() }
            return UInt16(text).map { min($0, 100) }
        }

        switch option.name {
        case "patch": add(.patch)
        case "no-patch":
            suppressed = true
            parts = []
        case "stat":
            add(.stat)
            if let width = option.value?.split(separator: ",").first.flatMap({ Int($0) }) { statWidth = width }
        case "patch-with-stat":
            add(.stat)
            add(.patch)
        case "shortstat": add(.shortstat)
        case "numstat": add(.numstat)
        case "summary": add(.summary)
        case "name-only": add(.nameOnly)
        case "name-status": add(.nameStatus)
        case "raw": add(.raw)
        case "unified":
            context = try number(option.value)
            if parts.isEmpty { add(.patch) }
        case "inter-hunk-context": interHunk = try number(option.value)
        case "ignore-all-space": flags |= GIT_DIFF_IGNORE_WHITESPACE.rawValue
        case "ignore-space-change": flags |= GIT_DIFF_IGNORE_WHITESPACE_CHANGE.rawValue
        case "ignore-space-at-eol", "ignore-cr-at-eol": flags |= GIT_DIFF_IGNORE_WHITESPACE_EOL.rawValue
        case "ignore-blank-lines": flags |= GIT_DIFF_IGNORE_BLANK_LINES.rawValue
        case "diff-filter": filter = option.value
        case "find-renames":
            renames = true
            renameThreshold = threshold(option.value) ?? renameThreshold
        case "find-copies":
            copies = true
            renameThreshold = threshold(option.value) ?? renameThreshold
        case "no-renames":
            renames = false
            copies = false
        case "R": flags |= GIT_DIFF_REVERSE.rawValue
        case "text": flags |= GIT_DIFF_FORCE_TEXT.rawValue
        case "binary": flags |= GIT_DIFF_SHOW_BINARY.rawValue
        case "full-index": fullIndex = true
        case "minimal": flags |= GIT_DIFF_MINIMAL.rawValue
        case "patience", "histogram": flags |= GIT_DIFF_PATIENCE.rawValue
        case "diff-algorithm":
            switch option.value {
            case "patience", "histogram": flags |= GIT_DIFF_PATIENCE.rawValue
            case "minimal": flags |= GIT_DIFF_MINIMAL.rawValue
            default: break
            }
        case "src-prefix": sourcePrefix = option.value
        case "dst-prefix": destinationPrefix = option.value
        case "no-prefix":
            sourcePrefix = ""
            destinationPrefix = ""
        case "indent-heuristic": flags |= GIT_DIFF_INDENT_HEURISTIC.rawValue
        case "color-words", "word-diff":
            throw GitError.invalidArguments("word diff is not supported in this build")
        case "z": nulTerminated = true
        case "stat-width":
            if let width = option.value.flatMap({ Int($0) }) { statWidth = width }
        case "patch-with-raw":
            add(.raw)
            add(.patch)
        case "function-context", "no-indent-heuristic", "ignore-submodules", "ext-diff", "no-ext-diff",
             "textconv", "no-textconv", "color-moved", "no-color-moved", "submodule", "abbrev", "no-abbrev",
             "stat-name-width", "stat-count", "stat-graph-width", "compact-summary", "dirstat", "cumulative",
             "relative", "no-relative", "line-prefix", "irreversible-delete", "break-rewrites", "l",
             "find-copies-harder", "O", "pickaxe-all", "pickaxe-regex", "ws-error-highlight", "anchored",
             "ita-invisible-in-index", "default-prefix", "color-moved-ws", "word-diff-regex",
             "no-rename-empty", "rename-empty", "output-indicator-new", "output-indicator-old",
             "output-indicator-context":
            break
        default:
            return false
        }
        return true
    }

    /// Runs `body` with libgit2 diff options for this format.
    func withOptions<T>(pathspecs: [String] = [],
                        _ body: (UnsafeMutablePointer<git_diff_options>) throws -> T) rethrows -> T {
        var options = git_diff_options()
        git_diff_options_init(&options, UInt32(GIT_DIFF_OPTIONS_VERSION))
        options.flags |= flags | GIT_DIFF_INCLUDE_TYPECHANGE.rawValue
        if let context { options.context_lines = context }
        if let interHunk { options.interhunk_lines = interHunk }
        if fullIndex { options.id_abbrev = UInt16(GIT_OID_MAX_HEXSIZE) }

        // libgit2 appends nothing to a prefix, so "a/" must be spelled out.
        let oldPrefix = strdup(sourcePrefix ?? "a/")
        let newPrefix = strdup(destinationPrefix ?? "b/")
        defer {
            free(oldPrefix)
            free(newPrefix)
        }
        options.old_prefix = UnsafePointer(oldPrefix)
        options.new_prefix = UnsafePointer(newPrefix)

        return try GitPathspec.withStrArray(pathspecs) { array in
            options.pathspec = array.pointee
            return try body(&options)
        }
    }

    /// Rename and copy detection, on by default as in git.
    func findSimilar(_ diff: OpaquePointer) throws {
        guard renames || copies else { return }
        var options = git_diff_find_options()
        git_diff_find_options_init(&options, UInt32(GIT_DIFF_FIND_OPTIONS_VERSION))
        options.flags = GIT_DIFF_FIND_RENAMES.rawValue
        if copies { options.flags |= GIT_DIFF_FIND_COPIES.rawValue }
        if let renameThreshold {
            options.rename_threshold = renameThreshold
            options.copy_threshold = renameThreshold
        }
        try lg2Check(git_diff_find_similar(diff, &options), "failed to detect renames")
    }

    // MARK: - Writing

    /// Indexes of the deltas that pass `--diff-filter`.
    func selectedDeltas(_ diff: OpaquePointer) -> [Int] {
        (0..<git_diff_num_deltas(diff)).filter { index in
            guard let delta = git_diff_get_delta(diff, index) else { return false }
            return Self.matches(delta.pointee.status, filter: filter)
        }
    }

    private static func matches(_ status: git_delta_t, filter: String?) -> Bool {
        guard let filter, !filter.isEmpty else { return true }
        let letter = statusLetter(status)
        // Lowercase letters exclude; uppercase letters select.
        if filter.contains(where: \.isUppercase) {
            return filter.contains(letter) || filter.contains("*")
        }
        return !filter.contains(Character(letter.lowercased()))
    }

    static func statusLetter(_ status: git_delta_t) -> Character {
        switch status {
        case GIT_DELTA_ADDED: return "A"
        case GIT_DELTA_DELETED: return "D"
        case GIT_DELTA_MODIFIED: return "M"
        case GIT_DELTA_RENAMED: return "R"
        case GIT_DELTA_COPIED: return "C"
        case GIT_DELTA_TYPECHANGE: return "T"
        case GIT_DELTA_CONFLICTED: return "U"
        default: return "X"
        }
    }

    /// Writes `diff` in the selected formats, or in `defaults` when the
    /// command line chose none. Returns whether any delta was selected.
    @discardableResult
    func write(diff: OpaquePointer, defaults: [Part], cols: UInt16, to out: inout GitOutput) -> Bool {
        let deltas = selectedDeltas(diff)
        guard !suppressed, !deltas.isEmpty else { return !deltas.isEmpty }
        let chosen = parts.isEmpty ? defaults : parts

        var wroteSummary = false
        if chosen.contains(.raw) {
            writeRaw(diff: diff, deltas: deltas, to: &out)
            wroteSummary = true
        }
        if chosen.contains(.numstat) {
            writeStat(diff: diff, deltas: deltas, style: .numstat, cols: cols, to: &out)
            wroteSummary = true
        }
        if chosen.contains(.stat) {
            writeStat(diff: diff, deltas: deltas, style: .stat, cols: cols, to: &out)
            wroteSummary = true
        } else if chosen.contains(.shortstat) {
            writeStat(diff: diff, deltas: deltas, style: .shortstat, cols: cols, to: &out)
            wroteSummary = true
        }
        if chosen.contains(.summary) {
            for line in Self.summaryLines(diff: diff, deltas: deltas) { out.line(line) }
            wroteSummary = true
        }
        if chosen.contains(.nameOnly) {
            for index in deltas {
                guard let delta = git_diff_get_delta(diff, index) else { continue }
                let name = Self.path(delta.pointee.new_file) ?? Self.path(delta.pointee.old_file) ?? ""
                if nulTerminated { out.raw(name + "\0") } else { out.line(shown(name)) }
            }
        } else if chosen.contains(.nameStatus) {
            for index in deltas {
                guard let delta = git_diff_get_delta(diff, index)?.pointee else { continue }
                let letter = Self.statusLetter(delta.status)
                let color = Self.statusColor(delta.status)
                if nulTerminated {
                    // Status, then each path, every field NUL-terminated.
                    let renamed = delta.status == GIT_DELTA_RENAMED || delta.status == GIT_DELTA_COPIED
                    let tag = renamed ? "\(letter)" + String(format: "%03d", Int(delta.similarity)) : String(letter)
                    var record = tag + "\0"
                    if renamed { record += (Self.path(delta.old_file) ?? "") + "\0" }
                    out.raw(record + (Self.path(delta.new_file) ?? Self.path(delta.old_file) ?? "") + "\0")
                } else if delta.status == GIT_DELTA_RENAMED || delta.status == GIT_DELTA_COPIED {
                    let score = String(format: "%03d", Int(delta.similarity))
                    out.line("\(GitStyle.fg(color, "\(letter)\(score)"))\t\(shown(Self.path(delta.old_file) ?? ""))\t\(shown(Self.path(delta.new_file) ?? ""))")
                } else {
                    out.line("\(GitStyle.fg(color, String(letter)))\t\(shown(Self.path(delta.new_file) ?? Self.path(delta.old_file) ?? ""))")
                }
            }
        }
        if chosen.contains(.patch) {
            if wroteSummary { out.line() }
            for index in deltas {
                var patch: OpaquePointer?
                guard git_patch_from_diff(&patch, diff, index) == 0, let patch else { continue }
                defer { git_patch_free(patch) }
                Self.print(patch: patch, to: &out)
                out.flush()
            }
        }
        return true
    }

    private static func path(_ file: git_diff_file) -> String? {
        file.path.map { String(cString: $0) }
    }

    private static func statusColor(_ status: git_delta_t) -> GitStyle.Color {
        switch status {
        case GIT_DELTA_ADDED: return GitStyle.added
        case GIT_DELTA_DELETED: return GitStyle.deleted
        case GIT_DELTA_RENAMED, GIT_DELTA_COPIED: return GitStyle.renamed
        default: return GitStyle.modified
        }
    }

    // MARK: Patch

    /// Prints one patch with git's line colours.
    static func print(patch: OpaquePointer, to out: inout GitOutput) {
        withUnsafeMutablePointer(to: &out) { pointer in
            _ = git_patch_print(patch, { _, _, line, payload in
                guard let line = line?.pointee, let payload else { return 0 }
                let out = payload.assumingMemoryBound(to: GitOutput.self)
                // Trim the line feed as a byte: Swift sees "\r\n" as one
                // character, which would keep it and drop a CRLF file's CR.
                var length = line.content_len
                let origin = UInt8(bitPattern: line.origin)
                let isContent = [UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: " "), UInt8(ascii: "H")].contains(origin)
                if isContent, length > 0, let content = line.content, UInt8(bitPattern: content[length - 1]) == 0x0A {
                    length -= 1
                }
                let text = line.content.map {
                    String(decoding: UnsafeRawBufferPointer(start: $0, count: length), as: UTF8.self)
                } ?? ""

                switch origin {
                case UInt8(ascii: "+"):
                    out.pointee.line(GitStyle.fg(GitStyle.added, "+" + text))
                case UInt8(ascii: "-"):
                    out.pointee.line(GitStyle.fg(GitStyle.deleted, "-" + text))
                case UInt8(ascii: " "):
                    out.pointee.line(" " + text)
                case UInt8(ascii: "F"):
                    for header in text.split(separator: "\n", omittingEmptySubsequences: true) {
                        out.pointee.line(GitStyle.boldFg(GitStyle.headerColor, GitDiffOptions.unquoted(String(header))))
                    }
                case UInt8(ascii: "H"):
                    // Only the range is coloured; the function context is plain.
                    if let end = text.range(of: " @@", range: text.index(text.startIndex, offsetBy: min(2, text.count))..<text.endIndex) {
                        out.pointee.line(GitStyle.fg(GitStyle.info, String(text[..<end.upperBound])) + text[end.upperBound...])
                    } else {
                        out.pointee.line(GitStyle.fg(GitStyle.info, text))
                    }
                default:
                    // "\ No newline at end of file" and binary notices carry
                    // their own line breaks.
                    for extra in text.split(separator: "\n", omittingEmptySubsequences: true) {
                        out.pointee.line(String(extra))
                    }
                }
                return 0
            }, pointer)
        }
    }

    /// libgit2 octal-escapes non-ASCII names in patch headers. Show them as
    /// typed, matching how the rest of the output names files.
    private static func unquoted(_ header: String) -> String {
        guard header.contains("\"") else { return header }
        var result: [UInt8] = []
        var quoted: [UInt8] = []
        var inQuotes = false
        var plain = true
        let bytes = Array(header.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if !inQuotes {
                if byte == UInt8(ascii: "\"") {
                    inQuotes = true
                    quoted = []
                    plain = true
                } else {
                    result.append(byte)
                }
                index += 1
                continue
            }
            if byte == UInt8(ascii: "\"") {
                // Keep the quotes when anything but high bytes was escaped.
                result += plain ? quoted : [byte] + quoted + [byte]
                inQuotes = false
                index += 1
            } else if byte == UInt8(ascii: "\\"), index + 3 < bytes.count,
                      let value = UInt8(String(decoding: bytes[(index + 1)...(index + 3)], as: UTF8.self), radix: 8), value >= 0x80 {
                quoted.append(value)
                index += 4
            } else {
                if byte == UInt8(ascii: "\\") { plain = false }
                quoted.append(byte)
                index += 1
            }
        }
        return inQuotes ? header : String(decoding: result, as: UTF8.self)
    }

    /// A file name as git prints it in name and stat listings.
    private func shown(_ name: String) -> String {
        nulTerminated ? name : GitWorktreeStatus.quote(name, quoteNonASCII: false)
    }

    // MARK: Stat

    private enum StatStyle { case stat, shortstat, numstat }

    private struct FileStat {
        var name: String
        var added = 0
        var deleted = 0
        var binary = false
        var oldSize: UInt64 = 0
        var newSize: UInt64 = 0
    }

    private static func fileStats(diff: OpaquePointer, deltas: [Int]) -> [FileStat] {
        deltas.compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { return nil }
            let old = path(delta.old_file) ?? ""
            let new = path(delta.new_file) ?? old
            let renamed = delta.status == GIT_DELTA_RENAMED || delta.status == GIT_DELTA_COPIED
            var stat = FileStat(name: renamed && old != new ? renameDisplay(old, new)
                : GitWorktreeStatus.quote(new, quoteNonASCII: false))

            var patch: OpaquePointer?
            guard git_patch_from_diff(&patch, diff, index) == 0 else { return stat }
            defer { git_patch_free(patch) }
            // The binary flag is only settled once the patch has been loaded.
            let loaded = patch.flatMap { git_patch_get_delta($0)?.pointee } ?? delta
            if loaded.flags & GIT_DIFF_FLAG_BINARY.rawValue != 0 {
                stat.binary = true
                stat.oldSize = UInt64(loaded.old_file.size)
                stat.newSize = UInt64(loaded.new_file.size)
            } else if let patch {
                git_patch_line_stats(nil, &stat.added, &stat.deleted, patch)
            }
            return stat
        }
    }

    /// The trailing ` N files changed, ...` line, or nil without changes.
    static func shortstatLine(files: Int, added: Int, deleted: Int) -> String? {
        guard files > 0 else { return nil }
        var line = " \(files) file\(files == 1 ? "" : "s") changed"
        if added > 0 || deleted == 0 {
            line += ", \(added) insertion\(added == 1 ? "" : "s")(+)"
        }
        if deleted > 0 || added == 0 {
            line += ", \(deleted) deletion\(deleted == 1 ? "" : "s")(-)"
        }
        return line
    }

    /// Shortstat for a whole diff, as printed after `git commit`.
    static func shortstat(diff: OpaquePointer) -> String? {
        let stats = fileStats(diff: diff, deltas: Array(0..<git_diff_num_deltas(diff)))
        return shortstatLine(files: stats.count, added: stats.reduce(0) { $0 + $1.added },
                             deleted: stats.reduce(0) { $0 + $1.deleted })
    }

    private func writeStat(diff: OpaquePointer, deltas: [Int], style: StatStyle, cols: UInt16,
                           to out: inout GitOutput) {
        let stats = Self.fileStats(diff: diff, deltas: deltas)
        let added = stats.reduce(0) { $0 + $1.added }
        let deleted = stats.reduce(0) { $0 + $1.deleted }

        switch style {
        case .numstat:
            for (stat, index) in zip(stats, deltas) {
                let counts = stat.binary ? "-\t-\t" : "\(stat.added)\t\(stat.deleted)\t"
                guard nulTerminated else {
                    out.line(counts + stat.name)
                    continue
                }
                // With -z a rename lists both names instead of "old => new".
                let delta = git_diff_get_delta(diff, index)?.pointee
                let old = delta.flatMap { Self.path($0.old_file) } ?? ""
                let new = delta.flatMap { Self.path($0.new_file) } ?? old
                let renamed = delta?.status == GIT_DELTA_RENAMED || delta?.status == GIT_DELTA_COPIED
                out.raw(counts + (renamed ? "\0\(old)\0\(new)\0" : "\(new)\0"))
            }
            return
        case .shortstat:
            break
        case .stat:
            // Widths follow git's show_stats().
            let maxChange = stats.filter { !$0.binary }.map { $0.added + $0.deleted }.max() ?? 0
            let numberWidth = max(String(maxChange).count, stats.contains(where: \.binary) ? 3 : 1)
            let binWidth = stats.filter(\.binary).map { "Bin \($0.oldSize) -> \($0.newSize) bytes".count }.max() ?? 0
            var width = statWidth ?? (cols > 0 ? Int(cols) : 80)
            width = max(width, 16 + 6 + numberWidth)
            /// Terminal columns: East Asian wide characters take two.
            func columns(_ text: String) -> Int {
                text.unicodeScalars.reduce(0) { total, scalar in
                    let value = scalar.value
                    let wide = (0x1100...0x115F).contains(value) || (0x2E80...0xA4CF).contains(value)
                        || (0xAC00...0xD7A3).contains(value) || (0xF900...0xFAFF).contains(value)
                        || (0xFE30...0xFE4F).contains(value) || (0xFF00...0xFF60).contains(value)
                        || (0xFFE0...0xFFE6).contains(value) || (0x1F300...0x1FAFF).contains(value)
                        || (0x20000...0x3FFFD).contains(value)
                    return total + (wide ? 2 : 1)
                }
            }
            var nameWidth = stats.map { columns($0.name) }.max() ?? 0
            var graphWidth = maxChange + 4 > binWidth ? maxChange : binWidth - 4
            if nameWidth + numberWidth + 6 + graphWidth > width {
                if graphWidth > width * 3 / 8 - numberWidth - 6 {
                    graphWidth = max(width * 3 / 8 - numberWidth - 6, 6)
                }
                if nameWidth > width - numberWidth - 6 - graphWidth {
                    nameWidth = width - numberWidth - 6 - graphWidth
                } else {
                    graphWidth = width - numberWidth - 6 - nameWidth
                }
            }
            func scale(_ value: Int) -> Int {
                value == 0 ? 0 : 1 + value * (graphWidth - 1) / maxChange
            }

            for stat in stats {
                var name = stat.name
                if columns(name) > nameWidth {
                    var tail = String(name.suffix(max(nameWidth - 3, 0)))
                    if let slash = tail.firstIndex(of: "/") { tail = String(tail[slash...]) }
                    name = "..." + tail
                }
                let padded = name + String(repeating: " ", count: max(nameWidth - columns(name), 0))
                if stat.binary {
                    let label = String(repeating: " ", count: max(numberWidth - 3, 0)) + "Bin"
                    if stat.oldSize == stat.newSize && stat.oldSize == 0 {
                        out.line(" \(padded) | \(label)")
                    } else {
                        out.line(" \(padded) | \(label) \(GitStyle.fg(GitStyle.deleted, "\(stat.oldSize)")) -> \(GitStyle.fg(GitStyle.added, "\(stat.newSize)")) bytes")
                    }
                    continue
                }
                var plus = stat.added
                var minus = stat.deleted
                if graphWidth <= maxChange, maxChange > 0 {
                    var total = scale(plus + minus)
                    if total < 2 && plus > 0 && minus > 0 { total = 2 }
                    if plus < minus {
                        plus = scale(plus)
                        minus = total - plus
                    } else {
                        minus = scale(minus)
                        plus = total - minus
                    }
                }
                let count = String(stat.added + stat.deleted)
                let number = String(repeating: " ", count: max(numberWidth - count.count, 0)) + count
                var line = " \(padded) | \(number)"
                if plus + minus > 0 {
                    line += " " + GitStyle.fg(GitStyle.added, String(repeating: "+", count: plus))
                        + GitStyle.fg(GitStyle.deleted, String(repeating: "-", count: minus))
                }
                out.line(line)
            }
        }
        if let line = Self.shortstatLine(files: stats.count, added: added, deleted: deleted) {
            out.line(line)
        }
    }

    // MARK: Summary and raw

    /// `old => new` with the shared directory factored out, as git prints it.
    static func renameDisplay(_ old: String, _ new: String) -> String {
        let a = Array(old.utf8)
        let b = Array(new.utf8)
        var prefix = 0
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] {
            if a[i] == UInt8(ascii: "/") { prefix = i + 1 }
            i += 1
        }
        var suffix = 0
        var ia = a.count - 1
        var ib = b.count - 1
        let floor = prefix - (prefix > 0 ? 1 : 0)
        while ia >= floor, ib >= floor, a[ia] == b[ib] {
            if a[ia] == UInt8(ascii: "/") { suffix = a.count - ia }
            ia -= 1
            ib -= 1
        }
        let aMid = max(a.count - prefix - suffix, 0)
        let bMid = max(b.count - prefix - suffix, 0)
        func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }
        let middle = "\(text(a[prefix..<(prefix + aMid)])) => \(text(b[prefix..<(prefix + bMid)]))"
        guard prefix + suffix > 0 else { return middle }
        return "\(text(a[0..<prefix])){\(middle)}\(text(a[(a.count - suffix)...]))"
    }

    /// ` create mode ...` style lines for `--summary` and commit output.
    static func summaryLines(diff: OpaquePointer, deltas: [Int]? = nil) -> [String] {
        let indexes = deltas ?? Array(0..<git_diff_num_deltas(diff))
        var lines: [String] = []
        for index in indexes {
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { continue }
            let old = path(delta.old_file) ?? ""
            let new = path(delta.new_file) ?? old
            func octal(_ mode: UInt16) -> String {
                let text = String(mode, radix: 8)
                return String(repeating: "0", count: max(6 - text.count, 0)) + text
            }
            switch delta.status {
            case GIT_DELTA_ADDED:
                lines.append(" create mode \(octal(delta.new_file.mode)) \(GitWorktreeStatus.quote(new, quoteNonASCII: false))")
            case GIT_DELTA_DELETED:
                lines.append(" delete mode \(octal(delta.old_file.mode)) \(GitWorktreeStatus.quote(old, quoteNonASCII: false))")
            case GIT_DELTA_RENAMED:
                lines.append(" rename \(renameDisplay(old, new)) (\(delta.similarity)%)")
            case GIT_DELTA_COPIED:
                lines.append(" copy \(renameDisplay(old, new)) (\(delta.similarity)%)")
            default:
                if delta.old_file.mode != delta.new_file.mode, delta.old_file.mode != 0, delta.new_file.mode != 0 {
                    lines.append(" mode change \(octal(delta.old_file.mode)) => \(octal(delta.new_file.mode)) \(new)")
                }
            }
        }
        return lines
    }

    private func writeRaw(diff: OpaquePointer, deltas: [Int], to out: inout GitOutput) {
        for index in deltas {
            guard let delta = git_diff_get_delta(diff, index)?.pointee else { continue }
            func mode(_ value: UInt16) -> String {
                let text = String(value, radix: 8)
                return String(repeating: "0", count: max(6 - text.count, 0)) + text
            }
            func id(_ file: git_diff_file) -> String {
                var oid = file.id
                return fullIndex ? oidFullString(&oid) : oidShortString(&oid)
            }
            var line = ":\(mode(delta.old_file.mode)) \(mode(delta.new_file.mode)) \(id(delta.old_file)) \(id(delta.new_file)) "
            line.append(Self.statusLetter(delta.status))
            let old = Self.path(delta.old_file) ?? ""
            let new = Self.path(delta.new_file) ?? old
            if delta.status == GIT_DELTA_RENAMED || delta.status == GIT_DELTA_COPIED {
                line += String(format: "%03d", Int(delta.similarity)) + "\t\(old)\t\(new)"
            } else {
                line += "\t\(new)"
            }
            out.line(line)
        }
    }
}

#endif
