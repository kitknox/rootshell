#if !targetEnvironment(macCatalyst)

import Foundation

// MARK: - Dates

/// Date parsing and the `--date=` formats.
enum GitDate {
    enum Mode: Equatable {
        case normal, iso, isoStrict, rfc, short, raw, unix, relative, human
        case custom(String)
    }

    struct Style: Equatable {
        var mode = Mode.normal
        /// Show times in the device time zone instead of the commit's own.
        var local = false

        init(mode: Mode = .normal, local: Bool = false) {
            self.mode = mode
            self.local = local
        }

        /// Parses a `--date=` value.
        init(_ text: String) throws {
            var name = text
            if name.hasPrefix("format-local:") {
                self.init(mode: .custom(String(name.dropFirst("format-local:".count))), local: true)
                return
            }
            if name.hasPrefix("format:") {
                self.init(mode: .custom(String(name.dropFirst("format:".count))))
                return
            }
            var local = false
            if name.hasSuffix("-local") {
                local = true
                name.removeLast("-local".count)
            }
            switch name {
            case "default": self.init(mode: .normal, local: local)
            case "local": self.init(mode: .normal, local: true)
            case "iso", "iso8601": self.init(mode: .iso, local: local)
            case "iso-strict", "iso8601-strict": self.init(mode: .isoStrict, local: local)
            case "rfc", "rfc2822": self.init(mode: .rfc, local: local)
            case "short": self.init(mode: .short, local: local)
            case "raw": self.init(mode: .raw, local: local)
            case "unix": self.init(mode: .unix, local: local)
            case "relative": self.init(mode: .relative, local: local)
            case "human", "auto": self.init(mode: .human, local: local)
            default: throw GitError.invalidArguments("unknown date format \(text)")
            }
        }
    }

    private static let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func format(_ when: git_time, style: Style = Style()) -> String {
        var offset = Int(when.offset)
        if style.local {
            offset = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(when.time))) / 60
        }
        // Times come from commits, which can hold anything: never trap on them.
        var shifted = time_t(when.time).addingReportingOverflow(time_t(offset * 60)).partialValue
        var parts = tm()
        gmtime_r(&shifted, &parts)
        let zone = String(format: "%@%02d%02d", offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60)
        let clock = String(format: "%02d:%02d:%02d", parts.tm_hour, parts.tm_min, parts.tm_sec)
        let year = Int(parts.tm_year) + 1900

        switch style.mode {
        case .normal, .human:
            let text = "\(weekdays[Int(parts.tm_wday)]) \(months[Int(parts.tm_mon)]) \(parts.tm_mday) \(clock) \(year)"
            return style.local ? text : "\(text) \(zone)"
        case .iso:
            return String(format: "%04d-%02d-%02d %@ %@", year, parts.tm_mon + 1, parts.tm_mday, clock, zone)
        case .isoStrict:
            let strictZone = offset == 0 ? "Z" : String(zone.prefix(3)) + ":" + String(zone.suffix(2))
            return String(format: "%04d-%02d-%02dT%@%@", year, parts.tm_mon + 1, parts.tm_mday, clock, strictZone)
        case .rfc:
            return "\(weekdays[Int(parts.tm_wday)]), \(parts.tm_mday) \(months[Int(parts.tm_mon)]) \(year) \(clock) \(zone)"
        case .short:
            return String(format: "%04d-%02d-%02d", year, parts.tm_mon + 1, parts.tm_mday)
        case .raw:
            return "\(when.time) \(zone)"
        case .unix:
            return "\(when.time)"
        case .relative:
            return relative(when.time)
        case .custom(let pattern):
            // %z and %Z need the commit's zone, which strftime cannot see.
            let expanded = pattern.replacingOccurrences(of: "%z", with: zone).replacingOccurrences(of: "%Z", with: "")
            var buffer = [CChar](repeating: 0, count: 256)
            let length = strftime(&buffer, buffer.count, expanded, &parts)
            return length > 0 ? String(cString: buffer) : ""
        }
    }

    /// "3 days ago", rounded the way git rounds.
    static func relative(_ epoch: git_time_t, now: time_t = time(nil)) -> String {
        guard Int64(now) >= Int64(epoch) else { return "in the future" }
        func plural(_ count: Int64, _ unit: String) -> String {
            "\(count) \(unit)\(count == 1 ? "" : "s") ago"
        }
        let (span, overflow) = Int64(now).subtractingReportingOverflow(Int64(epoch))
        // Capped so the rounding below cannot overflow.
        var diff = overflow ? Int64.max / 4 : min(span, Int64.max / 4)
        if diff < 90 { return plural(diff, "second") }
        diff = (diff + 30) / 60
        if diff < 90 { return plural(diff, "minute") }
        diff = (diff + 30) / 60
        if diff < 36 { return plural(diff, "hour") }
        diff = (diff + 12) / 24
        if diff < 14 { return plural(diff, "day") }
        if diff < 70 { return plural((diff + 3) / 7, "week") }
        if diff < 365 { return plural((diff + 15) / 30, "month") }
        if diff < 1825 {
            let totalMonths = (diff * 12 * 2 + 365) / (365 * 2)
            let years = totalMonths / 12
            let months = totalMonths % 12
            guard months > 0 else { return plural(years, "year") }
            return "\(years) year\(years == 1 ? "" : "s"), \(months) month\(months == 1 ? "" : "s") ago"
        }
        return plural((diff + 183) / 365, "year")
    }

    /// Parses the date forms people type: `@<unix>`, ISO 8601, RFC 2822,
    /// `yesterday`, `2 weeks ago`. Returns nil for anything else.
    static func parse(_ text: String, now: Date = Date()) -> git_time? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        let localOffset = { (date: Date) in Int32(TimeZone.current.secondsFromGMT(for: date) / 60) }
        func result(_ date: Date, offset: Int32? = nil) -> git_time? {
            // Far outside any real calendar; the integer conversion would trap.
            guard let seconds = git_time_t(exactly: date.timeIntervalSince1970.rounded(.towardZero)),
                  seconds.magnitude < 1 << 53 else { return nil }
            let minutes = offset ?? localOffset(date)
            return git_time(time: seconds, offset: minutes,
                            sign: minutes < 0 ? Int8(UInt8(ascii: "-")) : Int8(UInt8(ascii: "+")))
        }
        func zoneOffset(_ zone: Substring) -> Int32? {
            let digits = zone.dropFirst().filter { $0 != ":" }
            guard let sign = zone.first, sign == "+" || sign == "-", digits.count == 4, let value = Int32(digits) else {
                return nil
            }
            let minutes = (value / 100) * 60 + value % 100
            return sign == "-" ? -minutes : minutes
        }

        // "@1700000000" or "1700000000 +0100"
        let fields = trimmed.split(separator: " ")
        if let first = fields.first {
            let digits = first.hasPrefix("@") ? first.dropFirst() : first
            let isRaw = first.hasPrefix("@") || (digits.count >= 9 && fields.count <= 2)
            if isRaw, digits.allSatisfy(\.isNumber), let seconds = TimeInterval(digits) {
                return result(Date(timeIntervalSince1970: seconds), offset: fields.count > 1 ? zoneOffset(fields[1]) : nil)
            }
        }

        switch lower {
        case "now": return result(now)
        case "today": return result(now)
        case "yesterday": return result(now.addingTimeInterval(-86400))
        default: break
        }

        // "3 days ago", "2.weeks.ago", "last week"
        let words = lower.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(separator: " ").map(String.init)
        if words.last == "ago" || words.first == "last" {
            var date = now
            var index = 0
            var matched = false
            let body = words.first == "last" ? ["1"] + words.dropFirst() : Array(words.dropLast())
            let named = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                         "seven": 7, "eight": 8, "nine": 9, "ten": 10]
            while index + 1 < body.count {
                guard let count = Int(body[index]) ?? named[body[index]], count.magnitude < 1_000_000 else { break }
                let unit = body[index + 1]
                var component: Calendar.Component?
                if unit.hasPrefix("sec") { component = .second }
                else if unit.hasPrefix("min") { component = .minute }
                else if unit.hasPrefix("hour") { component = .hour }
                else if unit.hasPrefix("day") { component = .day }
                else if unit.hasPrefix("week") { component = .weekOfYear }
                else if unit.hasPrefix("month") { component = .month }
                else if unit.hasPrefix("year") { component = .year }
                guard let component, let moved = Calendar.current.date(byAdding: component, value: -count, to: date) else { break }
                date = moved
                matched = true
                index += 2
            }
            if matched { return result(date) }
        }

        // Absolute forms. A zone in the text wins; otherwise the device zone applies.
        let patterns: [(String, Bool)] = [
            ("yyyy-MM-dd'T'HH:mm:ssXXXXX", true), ("yyyy-MM-dd'T'HH:mm:ssZ", true),
            ("yyyy-MM-dd HH:mm:ss Z", true), ("EEE, d MMM yyyy HH:mm:ss Z", true),
            ("EEE MMM d HH:mm:ss yyyy Z", true), ("yyyy-MM-dd'T'HH:mm:ss", false),
            ("yyyy-MM-dd HH:mm:ss", false), ("yyyy-MM-dd HH:mm", false), ("EEE MMM d HH:mm:ss yyyy", false),
            ("yyyy-MM-dd", false), ("yyyy/MM/dd", false), ("MM/dd/yyyy", false), ("MMM d yyyy", false),
            ("d MMM yyyy", false),
        ]
        for (pattern, hasZone) in patterns {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = pattern
            guard let date = formatter.date(from: trimmed) else { continue }
            guard hasZone else { return result(date) }
            // Keep the zone that was written, as git records it.
            let zoneText = trimmed.hasSuffix("Z") ? "+0000" : String(trimmed.suffix(6).drop { $0 != "+" && $0 != "-" })
            return result(date, offset: zoneOffset(Substring(zoneText)) ?? 0)
        }
        return nil
    }
}

// MARK: - Decorations

/// Ref names pointing at each commit, for `--decorate` and `%d`.
struct GitDecorations {
    enum Kind { case head, branch, remote, tag, other }
    struct Entry {
        var kind: Kind
        var short: String
        var full: String
    }

    private var entries: [String: [Entry]] = [:]
    private var headBranch: String?

    init(repo: OpaquePointer) {
        var iterator: OpaquePointer?
        guard git_reference_iterator_new(&iterator, repo) == 0 else { return }
        defer { git_reference_iterator_free(iterator) }

        var heads: [(String, Entry)] = []
        var remotes: [(String, Entry)] = []
        var tags: [(String, Entry)] = []
        var others: [(String, Entry)] = []
        var reference: OpaquePointer?
        while git_reference_next(&reference, iterator) == 0, let found = reference {
            defer { git_reference_free(found) }
            let full = String(cString: git_reference_name(found))
            var peeled: OpaquePointer?
            guard git_reference_peel(&peeled, found, GIT_OBJECT_COMMIT) == 0, let peeled else { continue }
            defer { git_object_free(peeled) }
            var oid = git_object_id(peeled).pointee
            let key = oidFullString(&oid)
            let short = GitWorktreeStatus.shortRefName(full)
            if full.hasPrefix("refs/heads/") {
                heads.append((key, Entry(kind: .branch, short: short, full: full)))
            } else if full.hasPrefix("refs/remotes/") {
                remotes.append((key, Entry(kind: .remote, short: short, full: full)))
            } else if full.hasPrefix("refs/tags/") {
                tags.append((key, Entry(kind: .tag, short: short, full: full)))
            } else if full == "refs/stash" {
                others.append((key, Entry(kind: .other, short: full, full: full)))
            }
        }

        var head: OpaquePointer?
        if git_reference_lookup(&head, repo, "HEAD") == 0, let head {
            defer { git_reference_free(head) }
            headBranch = git_reference_symbolic_target(head).map { String(cString: $0) }
            var headOid = git_oid()
            if git_reference_name_to_id(&headOid, repo, "HEAD") == 0 {
                entries[oidFullString(&headOid), default: []].append(Entry(kind: .head, short: "HEAD", full: "HEAD"))
            }
        }
        // git lists HEAD, then tags, remotes and branches, each newest name first.
        for group in [tags, remotes, heads, others] {
            for (key, entry) in group.sorted(by: { $0.1.full > $1.1.full }) {
                entries[key, default: []].append(entry)
            }
        }
    }

    /// `HEAD -> main, tag: v1.0, origin/main`, or "" for an undecorated commit.
    func text(for oid: String, full: Bool = false, colored: Bool = true) -> String {
        guard var list = entries[oid], !list.isEmpty else { return "" }
        var parts: [String] = []
        func paint(_ color: GitStyle.Color, _ text: String) -> String {
            colored ? GitStyle.boldFg(color, text) : text
        }
        let separator = colored ? GitStyle.fg(GitStyle.hash, ", ") : ", "
        if list.first?.kind == .head {
            list.removeFirst()
            if let headBranch, let position = list.firstIndex(where: { $0.full == headBranch }) {
                let branch = list.remove(at: position)
                parts.append(paint(GitStyle.cyan, "HEAD -> ") + paint(GitStyle.branch, full ? branch.full : branch.short))
            } else {
                parts.append(paint(GitStyle.cyan, "HEAD"))
            }
        }
        for entry in list {
            let name = full ? entry.full : entry.short
            switch entry.kind {
            case .tag: parts.append(paint(GitStyle.tag, "tag: \(name)"))
            case .remote: parts.append(paint(GitStyle.remote, name))
            case .branch: parts.append(paint(GitStyle.branch, name))
            case .head, .other: parts.append(paint(GitStyle.info, name))
            }
        }
        return parts.joined(separator: separator)
    }
}

// MARK: - Commit formatting

/// Renders commits in the `--pretty` / `--format` styles.
struct GitCommitFormatter {
    enum Layout: Equatable {
        case oneline, short, medium, full, fuller, raw
        /// A `format:` string; `terminator` is true for `tformat:` / `--format=`.
        case custom(String, terminator: Bool)
    }

    var layout = Layout.medium
    var dateStyle = GitDate.Style()
    var abbrev = 7
    /// Abbreviate the commit hash in the built-in layouts.
    var abbrevCommit = false
    var decorations: GitDecorations?
    var fullDecoration = false
    /// Parses a `--pretty=` / `--format=` value.
    mutating func setLayout(_ value: String?, defaultTerminator: Bool) throws {
        guard let value, !value.isEmpty else {
            layout = .medium
            return
        }
        switch value {
        case "oneline": layout = .oneline
        case "short": layout = .short
        case "medium": layout = .medium
        case "full": layout = .full
        case "fuller": layout = .fuller
        case "raw": layout = .raw
        default:
            if value.hasPrefix("format:") {
                layout = .custom(String(value.dropFirst(7)), terminator: false)
            } else if value.hasPrefix("tformat:") {
                layout = .custom(String(value.dropFirst(8)), terminator: true)
            } else if value.contains("%") {
                layout = .custom(value, terminator: defaultTerminator)
            } else {
                throw GitError.invalidArguments("invalid --pretty format: \(value)")
            }
        }
    }

    var isOneLine: Bool {
        if case .oneline = layout { return true }
        return false
    }

    var isCustom: Bool {
        if case .custom = layout { return true }
        return false
    }

    private func hash(_ oid: UnsafePointer<git_oid>, short: Bool) -> String {
        short ? oidShortString(oid, length: abbrev) : oidFullString(oid)
    }

    private func signature(_ signature: UnsafePointer<git_signature>?) -> (name: String, email: String, when: git_time) {
        guard let signature = signature?.pointee else { return ("", "", git_time()) }
        return (signature.name.map { String(cString: $0) } ?? "", signature.email.map { String(cString: $0) } ?? "",
                signature.when)
    }

    /// Message split into subject (first paragraph on one line) and body.
    static func split(message: String) -> (subject: String, body: String) {
        let lines = message.components(separatedBy: "\n")
        var index = 0
        while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
        var subjectLines: [String] = []
        while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            subjectLines.append(lines[index])
            index += 1
        }
        while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
        var body = lines[index...].joined(separator: "\n")
        while body.hasSuffix("\n") { body.removeLast() }
        return (subjectLines.joined(separator: " "), body.isEmpty ? "" : body + "\n")
    }

    /// The text for one commit, without a trailing line break. Lines are
    /// separated by "\n".
    func render(_ commit: OpaquePointer) -> String {
        let oid = git_commit_id(commit)!
        let fullHash = oidFullString(oid)
        let message = git_commit_message(commit).map { String(cString: $0) } ?? ""
        let decoration = decorations?.text(for: fullHash, full: fullDecoration) ?? ""
        let author = signature(git_commit_author(commit))
        let committer = signature(git_commit_committer(commit))
        let parentCount = git_commit_parentcount(commit)

        if case .custom(let format, _) = layout {
            return expand(format, commit: commit, message: message)
        }

        let shownHash = hash(oid, short: abbrevCommit)
        let (subject, _) = Self.split(message: message)
        if layout == .oneline {
            var line = GitStyle.fg(GitStyle.hash, shownHash)
            if !decoration.isEmpty {
                line += " " + GitStyle.fg(GitStyle.hash, "(") + decoration + GitStyle.fg(GitStyle.hash, ")")
            }
            return line + " " + subject
        }

        var lines: [String] = []
        var header = GitStyle.fg(GitStyle.hash, "commit \(shownHash)")
        if !decoration.isEmpty {
            header += " " + GitStyle.fg(GitStyle.hash, "(") + decoration + GitStyle.fg(GitStyle.hash, ")")
        }
        lines.append(header)

        if layout == .raw {
            if let tree = git_commit_tree_id(commit) { lines.append("tree \(oidFullString(tree))") }
            for index in 0..<parentCount {
                if let parent = git_commit_parent_id(commit, index) { lines.append("parent \(oidFullString(parent))") }
            }
            lines.append("author \(author.name) <\(author.email)> \(GitDate.format(author.when, style: .init(mode: .raw)))")
            lines.append("committer \(committer.name) <\(committer.email)> \(GitDate.format(committer.when, style: .init(mode: .raw)))")
        } else {
            if parentCount > 1 {
                let parents = (0..<parentCount).compactMap { git_commit_parent_id(commit, $0) }
                    .map { oidShortString($0, length: abbrev) }
                lines.append("Merge: \(parents.joined(separator: " "))")
            }
            switch layout {
            case .full:
                lines.append("Author: \(author.name) <\(author.email)>")
                lines.append("Commit: \(committer.name) <\(committer.email)>")
            case .fuller:
                lines.append("Author:     \(author.name) <\(author.email)>")
                lines.append("AuthorDate: \(GitDate.format(author.when, style: dateStyle))")
                lines.append("Commit:     \(committer.name) <\(committer.email)>")
                lines.append("CommitDate: \(GitDate.format(committer.when, style: dateStyle))")
            case .short:
                lines.append("Author: \(author.name) <\(author.email)>")
            default:
                lines.append("Author: \(author.name) <\(author.email)>")
                lines.append("Date:   \(GitDate.format(author.when, style: dateStyle))")
            }
        }
        lines.append("")

        var body = message
        while body.hasSuffix("\n") { body.removeLast() }
        if layout == .short {
            lines.append("    \(subject)")
        } else {
            for line in body.components(separatedBy: "\n") {
                lines.append(line.isEmpty ? "" : "    \(line)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Placeholders

    private func expand(_ format: String, commit: OpaquePointer, message: String) -> String {
        let oid = git_commit_id(commit)!
        let author = signature(git_commit_author(commit))
        let committer = signature(git_commit_committer(commit))
        let (subject, body) = Self.split(message: message)
        let fullHash = oidFullString(oid)
        var autoColor = false

        func person(_ who: (name: String, email: String, when: git_time), _ code: Character) -> String? {
            switch code {
            case "n", "N": return who.name
            case "e", "E": return who.email
            case "l", "L": return String(who.email.prefix { $0 != "@" })
            case "d": return GitDate.format(who.when, style: dateStyle)
            case "D": return GitDate.format(who.when, style: .init(mode: .rfc))
            case "r": return GitDate.relative(who.when.time)
            case "t": return "\(who.when.time)"
            case "i": return GitDate.format(who.when, style: .init(mode: .iso))
            case "I": return GitDate.format(who.when, style: .init(mode: .isoStrict))
            case "s": return GitDate.format(who.when, style: .init(mode: .short))
            case "h": return GitDate.format(who.when, style: .init(mode: .human))
            default: return nil
            }
        }

        var result = ""
        var pad: (width: Int, right: Bool, truncate: String?)?
        let chars = Array(format)
        var index = 0

        func emit(_ text: String, modifier: Character?) {
            var value = text
            if let padding = pad {
                pad = nil
                let length = value.count
                if length > padding.width, let mode = padding.truncate {
                    switch mode {
                    case "ltrunc": value = ".." + value.suffix(max(padding.width - 2, 0))
                    case "mtrunc":
                        let keep = max(padding.width - 2, 0)
                        value = value.prefix(keep / 2) + ".." + value.suffix(keep - keep / 2)
                    default: value = value.prefix(max(padding.width - 2, 0)) + ".."
                    }
                } else if length < padding.width {
                    let fill = String(repeating: " ", count: padding.width - length)
                    value = padding.right ? fill + value : value + fill
                }
            }
            switch modifier {
            case "+": if !value.isEmpty { result += "\n" + value }
            case "-":
                if value.isEmpty {
                    while result.hasSuffix("\n") { result.removeLast() }
                } else {
                    result += value
                }
            case " ": if !value.isEmpty { result += " " + value }
            default: result += value
            }
        }

        while index < chars.count {
            let char = chars[index]
            guard char == "%", index + 1 < chars.count else {
                result.append(char)
                index += 1
                continue
            }
            index += 1
            var modifier: Character?
            if "+- ".contains(chars[index]), index + 1 < chars.count {
                modifier = chars[index]
                index += 1
            }
            let code = chars[index]
            index += 1
            func next() -> Character? {
                guard index < chars.count else { return nil }
                defer { index += 1 }
                return chars[index]
            }
            /// Reads a parenthesised argument such as `(auto)` or `(20,trunc)`.
            func argument() -> String? {
                guard index < chars.count, chars[index] == "(",
                      let close = chars[index...].firstIndex(of: ")") else { return nil }
                defer { index = close + 1 }
                return String(chars[(index + 1)..<close])
            }

            switch code {
            case "H": emit(autoColor ? GitStyle.fg(GitStyle.hash, fullHash) : fullHash, modifier: modifier)
            case "h":
                let short = oidShortString(oid, length: abbrev)
                emit(autoColor ? GitStyle.fg(GitStyle.hash, short) : short, modifier: modifier)
            case "T": emit(git_commit_tree_id(commit).map { oidFullString($0) } ?? "", modifier: modifier)
            case "t": emit(git_commit_tree_id(commit).map { oidShortString($0, length: abbrev) } ?? "", modifier: modifier)
            case "P", "p":
                let parents = (0..<git_commit_parentcount(commit)).compactMap { git_commit_parent_id(commit, $0) }
                    .map { code == "P" ? oidFullString($0) : oidShortString($0, length: abbrev) }
                emit(parents.joined(separator: " "), modifier: modifier)
            case "a": emit(next().flatMap { person(author, $0) } ?? "", modifier: modifier)
            case "c": emit(next().flatMap { person(committer, $0) } ?? "", modifier: modifier)
            case "d":
                let text = decorations?.text(for: fullHash, full: fullDecoration, colored: autoColor) ?? ""
                let open = autoColor ? GitStyle.fg(GitStyle.hash, " (") : " ("
                let close = autoColor ? GitStyle.fg(GitStyle.hash, ")") : ")"
                emit(text.isEmpty ? "" : open + text + close, modifier: modifier)
            case "D":
                emit(decorations?.text(for: fullHash, full: fullDecoration, colored: autoColor) ?? "", modifier: modifier)
            case "s": emit(subject, modifier: modifier)
            case "f":
                let slug = subject.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" ? String($0) : "-" }.joined()
                emit(slug.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-"), modifier: modifier)
            case "b": emit(body, modifier: modifier)
            case "B": emit(message, modifier: modifier)
            case "n": result += "\n"
            case "%": result += "%"
            case "m": emit(">", modifier: modifier)
            case "x":
                if index + 1 < chars.count, let byte = UInt8(String(chars[index...(index + 1)]), radix: 16) {
                    result.unicodeScalars.append(Unicode.Scalar(byte))
                    index += 2
                }
            case "C":
                if let name = argument() {
                    if name == "auto" { autoColor = true } else { result += Self.color(name) }
                } else {
                    let rest = String(chars[index...])
                    for (name, code) in [("reset", "\u{1b}[m"), ("red", "\u{1b}[31m"), ("green", "\u{1b}[32m"), ("blue", "\u{1b}[34m")]
                    where rest.hasPrefix(name) {
                        result += code
                        index += name.count
                        break
                    }
                }
            case "<", ">":
                // %>>( and %><( pad on the left too; close enough to right-align.
                let start = index
                var right = code == ">"
                if index < chars.count, chars[index] == "<" || chars[index] == ">" {
                    right = true
                    index += 1
                }
                // Like git, a bad width or mode leaves the text as typed, less a "%+" style prefix.
                let fields = (argument() ?? "").split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
                let mode = fields.count > 1 ? String(fields[1]) : nil
                if let width = Int(fields[0].trimmingCharacters(in: .whitespaces)), width > 0,
                   mode == nil || ["trunc", "ltrunc", "mtrunc"].contains(mode) {
                    pad = (min(width, 4096), right, mode)
                } else {
                    result += (modifier == nil ? "%" : "") + String(code)
                    index = start
                }
            case "w": _ = argument()
            case "(":
                // %(trailers), %(describe) and friends are not available.
                index -= 1
                _ = argument()
            case "g", "G", "N", "e":
                if code == "g" || code == "G" { _ = next() }
            default:
                result += "%" + String(code)
            }
        }
        return result
    }

    /// SGR sequence for a `%C(...)` colour description.
    private static func color(_ description: String) -> String {
        let names = ["black": 0, "red": 1, "green": 2, "yellow": 3, "blue": 4, "magenta": 5, "cyan": 6, "white": 7]
        var codes: [String] = []
        var sawForeground = false
        for word in description.split(whereSeparator: { $0 == " " || $0 == "," }).map({ $0.lowercased() }) {
            switch word {
            case "reset": return "\u{1b}[m"
            case "normal", "default": sawForeground = true
            case "bold": codes.append("1")
            case "dim": codes.append("2")
            case "italic": codes.append("3")
            case "ul", "underline": codes.append("4")
            case "blink": codes.append("5")
            case "reverse": codes.append("7")
            case "strike": codes.append("9")
            case "nobold", "nodim": codes.append("22")
            default:
                let bright = word.hasPrefix("bright")
                let base = bright ? String(word.dropFirst(6)) : word
                if let value = names[base] {
                    codes.append("\((sawForeground ? 40 : 30) + value + (bright ? 60 : 0))")
                    sawForeground = true
                } else if word.hasPrefix("#"), word.count == 7, let rgb = Int(word.dropFirst(), radix: 16) {
                    codes.append("\(sawForeground ? 48 : 38);2;\(rgb >> 16 & 255);\(rgb >> 8 & 255);\(rgb & 255)")
                    sawForeground = true
                } else if let number = Int(word), (0...255).contains(number) {
                    codes.append("\(sawForeground ? 48 : 38);5;\(number)")
                    sawForeground = true
                }
            }
        }
        return codes.isEmpty ? "" : "\u{1b}[\(codes.joined(separator: ";"))m"
    }
}

#endif
