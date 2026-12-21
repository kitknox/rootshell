#if !targetEnvironment(macCatalyst)

import Foundation

/// `git config`: get and set repository or global options.
enum GitConfig: GitWorkingDirectorySubcommand {
    static var helpText: String {
        """
        usage: git config [<file-option>] [--type=<type>] <name> [<value>]\r
               git config [<file-option>] --get | --get-all | --get-regexp <name>\r
               git config [<file-option>] --add | --replace-all <name> <value>\r
               git config [<file-option>] --unset | --unset-all <name>\r
               git config [<file-option>] -l | --list\r
               git config [<file-option>] list | get | set | unset ...\r
        \r
            Get and set repository or global options\r
        \r
        File options:\r
            --global             Use the per-user config file\r
            --local              Use the repository config file\r
            --system             Use the system-wide config file\r
            -f, --file <file>    Use the given config file\r
        \r
        Other options:\r
            --type=<type>, --bool, --int, --path\r
                                 Canonicalize the value\r
            --default <value>    With --get, use this when the name is missing\r
            --show-origin, --show-scope, --name-only, -z\r

        """
    }

    private static let options = GitOptions([
        "global", "local", "system", "worktree", "f|file=", "l|list", "get", "get-all", "get-regexp",
        "add", "replace-all", "unset", "unset-all", "remove-section", "rename-section", "e|edit",
        "bool", "int", "bool-or-int", "path", "type=", "no-type", "default=", "z|null", "name-only",
        "show-origin", "show-scope", "includes", "no-includes", "fixed-value", "all", "regexp",
        "append", "comment=", "value=",
    ])

    private enum Scope { case merged, local, global, system, file(String) }

    static func run(repo: OpaquePointer?, workingDirectory: String?, args: [String], cols: UInt16,
                    output: @escaping @Sendable (String) -> Void) throws -> Int32 {
        let parsed = try options.parse(args)
        if parsed.has("edit") {
            throw GitError.invalidArguments("git config --edit is not supported in this build")
        }
        var names = parsed.positional + parsed.paths

        var scope = Scope.merged
        if parsed.has("global") { scope = .global }
        if parsed.has("local") { scope = .local }
        if parsed.has("system") { scope = .system }
        if let file = parsed.value("file") {
            let base = workingDirectory ?? FileManager.default.currentDirectoryPath
            scope = .file(file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file))
        }

        // The subcommand spelling (`git config get user.name`) maps onto the flags.
        var action = parsed.options.last {
            ["list", "get", "get-all", "get-regexp", "add", "replace-all", "unset", "unset-all",
             "remove-section", "rename-section"].contains($0.name)
        }?.name
        if action == nil, let first = names.first, !first.contains("."),
           ["list", "get", "set", "unset", "rename-section", "remove-section"].contains(first) {
            names.removeFirst()
            action = first
            if first == "get", parsed.has("all") { action = "get-all" }
            if first == "get", parsed.has("regexp") { action = "get-regexp" }
            if first == "unset", parsed.has("all") { action = "unset-all" }
            if first == "set", parsed.has("append") { action = "add" }
            if first == "set", parsed.has("all") { action = "replace-all" }
        }
        if action == nil {
            switch names.count {
            case 1: action = "get"
            case 2: action = "set"
            default: throw GitError.usage("")
            }
        }

        var type = parsed.value("type")
        for flag in ["bool", "int", "bool-or-int", "path"] where parsed.has(flag) { type = flag }
        let end = parsed.has("null") ? "\0" : "\r\n"

        func key(_ name: String) throws -> String {
            guard name.contains(".") else {
                throw GitError.failed("key does not contain a section: \(name)")
            }
            return name
        }
        func typed(_ value: String) throws -> String {
            guard let type else { return value }
            switch type {
            case "bool":
                var flag: Int32 = 0
                guard git_config_parse_bool(&flag, value) == 0 else {
                    throw GitError.invalidArguments("bad boolean config value '\(value)'")
                }
                return flag != 0 ? "true" : "false"
            case "int":
                var number: Int64 = 0
                guard git_config_parse_int64(&number, value) == 0 else {
                    throw GitError.invalidArguments("bad numeric config value '\(value)'")
                }
                return String(number)
            case "bool-or-int":
                var number: Int64 = 0
                if git_config_parse_int64(&number, value) == 0 { return String(number) }
                var flag: Int32 = 0
                guard git_config_parse_bool(&flag, value) == 0 else {
                    throw GitError.invalidArguments("bad bool-or-int config value '\(value)'")
                }
                return flag != 0 ? "true" : "false"
            case "path":
                var buffer = git_buf()
                defer { git_buf_dispose(&buffer) }
                guard git_config_parse_path(&buffer, value) == 0, let pointer = buffer.ptr else { return value }
                return String(cString: pointer)
            default:
                throw GitError.invalidArguments("unrecognized --type argument, \(type)")
            }
        }

        switch action {
        case "list":
            let config = try open(repo: repo, scope: scope, writing: false)
            defer { git_config_free(config) }
            try forEach(config) { entry in
                let name = String(cString: entry.name)
                let value = entry.value.map { String(cString: $0) } ?? ""
                var line = ""
                if parsed.has("show-scope") { line += scopeName(entry.level) + "\t" }
                if parsed.has("show-origin") {
                    // Paths below the shell directory are shown relative to it.
                    var origin = entry.origin_path.map { String(cString: $0) } ?? ""
                    let base = GitPathspec.realPath(workingDirectory ?? FileManager.default.currentDirectoryPath) + "/"
                    let resolved = GitPathspec.realPath(origin)
                    if resolved.hasPrefix(base) { origin = String(resolved.dropFirst(base.count)) }
                    line += "\(entry.backend_type.map { String(cString: $0) } ?? "file"):\(origin)\t"
                }
                if parsed.has("name-only") {
                    line += name
                } else {
                    line += parsed.has("null") ? "\(name)\n\(value)" : "\(name)=\(value)"
                }
                output(line + end)
            }
            return 0

        case "get":
            guard names.count == 1 else { throw GitError.usage("") }
            let name = try key(names[0])
            let config = try open(repo: repo, scope: scope, writing: false)
            defer { git_config_free(config) }
            var entry: UnsafeMutablePointer<git_config_entry>?
            let result = git_config_get_entry(&entry, config, name)
            defer { git_config_entry_free(entry) }
            if result == GIT_ENOTFOUND.rawValue {
                guard let fallback = parsed.value("default") else { return 1 }
                output(try typed(fallback) + end)
                return 0
            }
            try lg2Check(result, "failed to read config")
            output(try typed(entry?.pointee.value.map { String(cString: $0) } ?? "") + end)
            return 0

        case "get-all":
            guard names.count == 1 else { throw GitError.usage("") }
            let name = try key(names[0])
            let config = try open(repo: repo, scope: scope, writing: false)
            defer { git_config_free(config) }
            var iterator: UnsafeMutablePointer<git_config_iterator>?
            try lg2Check(git_config_multivar_iterator_new(&iterator, config, name, nil), "failed to read config")
            defer { git_config_iterator_free(iterator) }
            var found = false
            var entry: UnsafeMutablePointer<git_config_entry>?
            while git_config_next(&entry, iterator) == 0, let current = entry?.pointee {
                found = true
                output(try typed(current.value.map { String(cString: $0) } ?? "") + end)
            }
            return found ? 0 : 1

        case "get-regexp":
            guard let pattern = names.first else { throw GitError.usage("") }
            let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            let config = try open(repo: repo, scope: scope, writing: false)
            defer { git_config_free(config) }
            var found = false
            try forEach(config) { entry in
                let name = String(cString: entry.name)
                guard regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { return }
                found = true
                let value = entry.value.map { String(cString: $0) } ?? ""
                output(parsed.has("name-only") ? name + end : (parsed.has("null") ? "\(name)\n\(value)" : "\(name) \(value)") + end)
            }
            return found ? 0 : 1

        case "set", "add", "replace-all":
            guard names.count == 2 else { throw GitError.usage("") }
            let name = try key(names[0])
            let value = try typed(names[1])
            let config = try open(repo: repo, scope: scope, writing: true)
            defer { git_config_free(config) }
            switch action {
            // "$^" matches no existing value, so the new one is appended.
            case "add": try lg2Check(git_config_set_multivar(config, name, "$^", value), "failed to set config value")
            case "replace-all":
                git_config_delete_multivar(config, name, ".*")
                try lg2Check(git_config_set_string(config, name, value), "failed to set config value")
            default:
                let result = git_config_set_string(config, name, value)
                if result != 0, let message = git_error_last()?.pointee.message,
                   String(cString: message).contains("multivar") {
                    GitDiagnostics.write("warning: \(name) has multiple values\r\n", fallback: output)
                    throw GitError.status(5, "cannot overwrite multiple values with a single value\n       Use a regexp, --add or --replace-all to change \(name).")
                }
                try lg2Check(result, "failed to set config value")
            }
            return 0

        case "unset", "unset-all":
            guard names.count == 1 else { throw GitError.usage("") }
            let name = try key(names[0])
            let config = try open(repo: repo, scope: scope, writing: true)
            defer { git_config_free(config) }
            let result = action == "unset" ? git_config_delete_entry(config, name)
                : git_config_delete_multivar(config, name, ".*")
            // git reports a missing key with status 5.
            if result == GIT_ENOTFOUND.rawValue { return 5 }
            try lg2Check(result, "failed to unset config value")
            return 0

        case "remove-section", "rename-section":
            guard names.count == (action == "remove-section" ? 1 : 2) else { throw GitError.usage("") }
            let config = try open(repo: repo, scope: scope, writing: true)
            defer { git_config_free(config) }
            let prefix = names[0].lowercased() + "."
            var entries: [(String, String)] = []
            try forEach(config) { entry in
                let name = String(cString: entry.name)
                if name.lowercased().hasPrefix(prefix) {
                    entries.append((name, entry.value.map { String(cString: $0) } ?? ""))
                }
            }
            guard !entries.isEmpty else {
                throw GitError.invalidArguments("no such section: \(names[0])")
            }
            for (name, value) in entries {
                if action == "rename-section" {
                    let renamed = names[1] + "." + name.dropFirst(prefix.count)
                    try lg2Check(git_config_set_multivar(config, renamed, "$^", value), "failed to rename section")
                }
                git_config_delete_multivar(config, name, ".*")
            }
            return 0

        default:
            throw GitError.usage("")
        }
    }

    // MARK: - Helpers

    private static func scopeName(_ level: git_config_level_t) -> String {
        switch level {
        case GIT_CONFIG_LEVEL_SYSTEM: return "system"
        case GIT_CONFIG_LEVEL_XDG, GIT_CONFIG_LEVEL_GLOBAL: return "global"
        case GIT_CONFIG_LEVEL_LOCAL: return "local"
        case GIT_CONFIG_LEVEL_WORKTREE: return "worktree"
        case GIT_CONFIG_LEVEL_APP: return "command"
        default: return "unknown"
        }
    }

    private static func forEach(_ config: OpaquePointer, _ body: (git_config_entry) throws -> Void) throws {
        var iterator: UnsafeMutablePointer<git_config_iterator>?
        try lg2Check(git_config_iterator_new(&iterator, config), "failed to read config")
        defer { git_config_iterator_free(iterator) }
        var entry: UnsafeMutablePointer<git_config_entry>?
        while git_config_next(&entry, iterator) == 0, let current = entry?.pointee {
            try body(current)
        }
    }

    /// Opens the config for `scope`. The caller frees it. A write without an
    /// explicit scope goes to the repository file, as in git.
    private static func open(repo: OpaquePointer?, scope: Scope, writing: Bool) throws -> OpaquePointer {
        var config: OpaquePointer?
        switch scope {
        case .file(let path):
            try lg2Check(git_config_open_ondisk(&config, path), "unable to read config file '\(path)'")

        case .merged where !writing:
            if let repo {
                try lg2Check(git_repository_config(&config, repo), "failed to open config")
            } else {
                try lg2Check(git_config_open_default(&config), "failed to open config")
            }

        case .merged, .local:
            guard let repo else { throw GitError.invalidArguments("not in a git directory") }
            var merged: OpaquePointer?
            try lg2Check(git_repository_config(&merged, repo), "failed to open config")
            defer { git_config_free(merged) }
            try lg2Check(git_config_open_level(&config, merged, GIT_CONFIG_LEVEL_LOCAL), "failed to open repository config")

        case .global, .system:
            var merged: OpaquePointer?
            try lg2Check(git_config_open_default(&merged), "failed to open config")
            defer { git_config_free(merged) }
            var level = GIT_CONFIG_LEVEL_SYSTEM
            if case .global = scope { level = GIT_CONFIG_LEVEL_GLOBAL }
            if git_config_open_level(&config, merged, level) != 0 {
                // The file does not exist yet; libgit2 creates it on first write.
                var buffer = git_buf()
                defer { git_buf_dispose(&buffer) }
                var path: String?
                if case .global = scope {
                    if git_config_find_global(&buffer) == 0, let pointer = buffer.ptr {
                        path = String(cString: pointer)
                    } else if let home = ProcessInfo.processInfo.environment["HOME"] {
                        path = (home as NSString).appendingPathComponent(".gitconfig")
                    }
                } else if git_config_find_system(&buffer) == 0, let pointer = buffer.ptr {
                    path = String(cString: pointer)
                }
                guard let path else {
                    throw GitError.invalidArguments("unable to locate the config file for this scope")
                }
                try lg2Check(git_config_open_ondisk(&config, path), "unable to open '\(path)'")
            }
        }
        guard let config else { throw GitError.invalidArguments("failed to open config") }
        return config
    }
}

#endif
