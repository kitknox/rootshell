#if !targetEnvironment(macCatalyst)

import Foundation

/// Pathspecs the way git resolves them: relative to the shell directory
/// rather than the repository root.
enum GitPathspec {
    /// The canonical form of a path, as realpath(3) and git print it. Foundation
    /// would drop the leading /private that iOS and macOS paths carry.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Reads a file the way a C tool would, so device files such as
    /// /dev/null work too.
    static func readFile(_ path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.readToEnd() ?? Data()
    }

    // MARK: - Removing tracked files

    /// Runs `body` with the open directory that holds a tracked path and the
    /// path's last component. Returns nil when that directory is missing or
    /// behind a symlink: a file there is not the tracked one and may be
    /// outside the working tree. Removals go through the open directory, so a
    /// symlink swapped in later cannot redirect them.
    private static func withParentDirectory<T>(of path: String, workdir: String,
                                               _ body: (Int32, String) throws -> T) throws -> T? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.last, !parts.contains(where: { ["", ".", ".."].contains($0) }) else { return nil }
        // The working tree itself may be reached through symlinks, nothing below it.
        let root = open(workdir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw removalError(path) }
        defer { close(root) }
        let parent = parts.count == 1 ? "." : parts.dropLast().joined(separator: "/")
        let directory = openat(root, parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else {
            let code = errno
            if [ENOENT, ENOTDIR, ELOOP].contains(code) { return nil }
            throw removalError(path, code)
        }
        defer { close(directory) }
        return try body(directory, name)
    }

    private static func removalError(_ path: String, _ code: Int32 = errno) -> GitError {
        .invalidArguments("unable to remove '\(path)': \(String(cString: strerror(code)))")
    }

    /// Unlinks `name`. Returns false when it is a directory, which stays.
    private static func unlinkFile(_ directory: Int32, _ name: String, path: String) throws -> Bool {
        guard unlinkat(directory, name, 0) != 0 else { return true }
        let code = errno
        if code == ENOENT { return true }
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR { return false }
        throw removalError(path, code)
    }

    /// Deletes a tracked file, if it is there. Returns false when a directory
    /// has taken its place, which is left alone.
    static func removeTrackedFile(_ path: String, workdir: String) throws -> Bool {
        try withParentDirectory(of: path, workdir: workdir) { try unlinkFile($0, $1, path: path) } ?? true
    }

    /// Deletes a submodule's directory and everything in it.
    static func removeSubmodule(_ path: String, workdir: String) throws {
        func remove(_ directory: Int32, _ name: String) throws {
            guard try !unlinkFile(directory, name, path: path) else { return }
            let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { throw removalError(path) }
            guard let stream = fdopendir(child) else {
                let code = errno
                close(child)
                throw removalError(path, code)
            }
            defer { closedir(stream) }
            // Listed first: removing entries while reading can skip some.
            var names: [String] = []
            while let entry = readdir(stream) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name != ".", name != ".." { names.append(name) }
            }
            for name in names { try remove(child, name) }
            guard unlinkat(directory, name, AT_REMOVEDIR) == 0 else { throw removalError(path) }
        }
        _ = try withParentDirectory(of: path, workdir: workdir) { try remove($0, $1) }
    }

    /// Deletes the directories above a removed path that are now empty, as git
    /// does, but never `kept` or a directory above it. Failing to is harmless.
    static func removeEmptyParents(of path: String, workdir: String, keeping kept: String = "") {
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, parent != kept, !kept.hasPrefix(parent + "/"),
              // Fails on a symlink and on a directory that still holds something.
              (try? withParentDirectory(of: parent, workdir: workdir) { unlinkat($0, $1, AT_REMOVEDIR) == 0 }) == true {
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    private static func roots(repo: OpaquePointer, workingDirectory: String?) throws -> (base: [String], cwd: [String]) {
        guard let workdir = git_repository_workdir(repo) else {
            throw GitError.invalidArguments("this operation must be run in a work tree")
        }
        let root = URL(fileURLWithPath: realPath(String(cString: workdir)), isDirectory: true)
        let cwd = workingDirectory.map { URL(fileURLWithPath: realPath($0), isDirectory: true) } ?? root
        return (root.pathComponents, cwd.pathComponents)
    }

    /// The shell directory relative to the working tree root. Empty at the
    /// root, in a bare repository, and when the shell is outside the tree
    /// (`--git-dir`).
    static func prefix(repo: OpaquePointer, workingDirectory: String?) -> [String] {
        guard let (base, cwd) = try? roots(repo: repo, workingDirectory: workingDirectory),
              cwd.starts(with: base) else { return [] }
        return Array(cwd.dropFirst(base.count))
    }

    /// A repository path as seen from the shell directory (`../a.txt`).
    static func display(_ path: String, prefix: [String]) -> String {
        guard !prefix.isEmpty else { return path }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var shared = 0
        while shared < prefix.count, shared < parts.count - 1, prefix[shared] == parts[shared] {
            shared += 1
        }
        let up = Array(repeating: "..", count: prefix.count - shared)
        let relative = (up + parts.dropFirst(shared)).joined(separator: "/")
        return relative.isEmpty ? "./" : relative
    }

    /// Converts user paths into repository pathspecs. Resolves only the
    /// directory part: a tracked file may be missing or a symlink.
    /// `index` or `tree` lets a literal directory name match its contents.
    static func resolve(repo: OpaquePointer, workingDirectory: String?, paths: [String],
                        index: OpaquePointer? = nil, tree: OpaquePointer? = nil) throws -> [String] {
        guard !paths.isEmpty else { return [] }
        guard !paths.contains("") else {
            throw GitError.invalidArguments("empty string is not a valid pathspec. please use . instead if you meant to match all paths")
        }
        let (base, cwd) = try roots(repo: repo, workingDirectory: workingDirectory)
        let rootPath = NSString.path(withComponents: base)
        guard cwd.starts(with: base) else {
            throw GitError.invalidArguments("this operation must be run in a work tree")
        }

        func outside(_ path: String) -> GitError {
            .invalidArguments("\(path): '\(path)' is outside repository at '\(rootPath)'")
        }

        func pathspec(directory: String, glob: String) throws -> String {
            let raw = directory.isEmpty ? glob : directory + "/" + glob
            // libgit2 ends or discards patterns at these control characters.
            guard !raw.utf8.contains(where: { (0x0A...0x0D).contains($0) }) else {
                throw GitError.invalidArguments("cannot match a path containing a line break")
            }
            // Escape only the shell directory and a leading comment/negation
            // marker. Keep wildcards in the user's pattern active.
            var escaped = ""
            for scalar in directory.unicodeScalars {
                if #"\*?[!#"#.unicodeScalars.contains(scalar) { escaped.append("\\") }
                escaped.unicodeScalars.append(scalar)
            }
            if !directory.isEmpty { escaped.append("/") }
            if directory.isEmpty, let first = glob.unicodeScalars.first, first == "#" || first == "!" {
                escaped.append("\\")
            }
            // libgit2 trims unescaped trailing whitespace and drops empty
            // patterns. Protect the last space or tab, including in " ".
            if let last = glob.last, last == " " || last == "\t" {
                escaped += glob.dropLast() + "\\" + String(last)
            } else {
                escaped += glob
            }
            guard escaped != raw else { return raw }

            // libgit2 compares directory prefixes without unescaping them.
            // Match descendants explicitly, even for a deleted directory.
            if let tree {
                var subtree: OpaquePointer?
                if git_object_lookup_bypath(&subtree, tree, raw, GIT_OBJECT_TREE) == 0 {
                    git_object_free(subtree)
                    return escaped + "/*"
                }
            } else if let index, git_index_find_prefix(nil, index, raw + "/") == 0 {
                return escaped + "/*"
            } else {
                var isDirectory: ObjCBool = false
                let full = (rootPath as NSString).appendingPathComponent(raw)
                if FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory), isDirectory.boolValue {
                    return escaped + "/*"
                }
            }
            return escaped
        }

        return try paths.map { path in
            // Keep the literal directory separate from user-supplied glob patterns,
            // including when ".." removes part of the directory prefix.
            var prefix = Array(cwd.dropFirst(base.count))
            var pattern: [String] = []
            if path.hasPrefix("/") {
                var absolute = URL(fileURLWithPath: path, isDirectory: false).standardized.pathComponents
                if !absolute.starts(with: base) {
                    // The shell may name the tree through a symlink (/var on iOS).
                    let parent = URL(fileURLWithPath: realPath((path as NSString).deletingLastPathComponent))
                    absolute = parent.appendingPathComponent((path as NSString).lastPathComponent).pathComponents
                }
                guard absolute.starts(with: base) else { throw outside(path) }
                let relative = absolute.dropFirst(base.count)
                return try pathspec(directory: "", glob: relative.isEmpty ? "*" : relative.joined(separator: "/"))
            }
            for part in path.split(separator: "/") {
                switch part {
                case ".": continue
                case "..":
                    guard pattern.popLast() != nil || prefix.popLast() != nil else { throw outside(path) }
                default: pattern.append(String(part))
                }
            }
            let glob = pattern.isEmpty ? "*" : pattern.joined(separator: "/")
            return try pathspec(directory: prefix.joined(separator: "/"), glob: glob)
        }
    }

    /// A single user path as a plain repository-relative path, for commands
    /// that name one file rather than a pattern. "" is the tree root.
    static func literal(repo: OpaquePointer, workingDirectory: String?, path: String) throws -> String {
        let (base, cwd) = try roots(repo: repo, workingDirectory: workingDirectory)
        let rootPath = NSString.path(withComponents: base)
        func outside() -> GitError {
            .invalidArguments("\(path): '\(path)' is outside repository at '\(rootPath)'")
        }
        var parts: [String]
        if path.hasPrefix("/") {
            var absolute = URL(fileURLWithPath: path, isDirectory: false).standardized.pathComponents
            if !absolute.starts(with: base) {
                let parent = URL(fileURLWithPath: realPath((path as NSString).deletingLastPathComponent))
                absolute = parent.appendingPathComponent((path as NSString).lastPathComponent).pathComponents
            }
            guard absolute.starts(with: base) else { throw outside() }
            return absolute.dropFirst(base.count).joined(separator: "/")
        }
        guard cwd.starts(with: base) else { throw outside() }
        parts = Array(cwd.dropFirst(base.count))
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard parts.popLast() != nil else { throw outside() }
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// Runs `body` with a `git_strarray` that borrows `strings`.
    static func withStrArray<T>(_ strings: [String],
                                _ body: (UnsafeMutablePointer<git_strarray>) throws -> T) rethrows -> T {
        let cStrings = strings.map { strdup($0) }
        defer { cStrings.forEach { free($0) } }
        var pointers = cStrings
        return try pointers.withUnsafeMutableBufferPointer { buffer in
            var array = git_strarray(strings: buffer.baseAddress, count: buffer.count)
            return try body(&array)
        }
    }

    /// The first operand that matches nothing in the index (and, when
    /// `includeWorkdir` is set, nothing on disk either).
    static func firstUnmatched(repo: OpaquePointer, specs: [String], operands: [String],
                               index: OpaquePointer, includeWorkdir: Bool) throws -> String? {
        guard !specs.isEmpty else { return nil }
        return try withStrArray(specs) { array in
            var spec: OpaquePointer?
            try lg2Check(git_pathspec_new(&spec, array), "invalid pathspec")
            defer { git_pathspec_free(spec) }

            let flags = GIT_PATHSPEC_FIND_FAILURES.rawValue | GIT_PATHSPEC_FAILURES_ONLY.rawValue
            var matches: OpaquePointer?
            try lg2Check(git_pathspec_match_index(&matches, index, flags, spec), "failed to match paths")
            defer { git_pathspec_match_list_free(matches) }

            var failed: [String] = []
            for i in 0..<git_pathspec_match_list_failed_entrycount(matches) {
                if let entry = git_pathspec_match_list_failed_entry(matches, i) {
                    failed.append(String(cString: entry))
                }
            }
            if includeWorkdir, !failed.isEmpty {
                var workdirMatches: OpaquePointer?
                try lg2Check(git_pathspec_match_workdir(&workdirMatches, repo, flags, spec), "failed to match paths")
                defer { git_pathspec_match_list_free(workdirMatches) }
                var stillFailed: Set<String> = []
                for i in 0..<git_pathspec_match_list_failed_entrycount(workdirMatches) {
                    if let entry = git_pathspec_match_list_failed_entry(workdirMatches, i) {
                        stillFailed.insert(String(cString: entry))
                    }
                }
                failed = failed.filter(stillFailed.contains)
                // The workdir matcher skips ignored files; a literal name may still exist.
                let root = git_repository_workdir(repo).map { String(cString: $0) } ?? ""
                failed.removeAll { (try? FileManager.default.attributesOfItem(atPath: root + $0)) != nil }
            }
            guard let first = failed.first else { return nil }
            return specs.firstIndex(of: first).map { operands[$0] } ?? first
        }
    }
}

#endif
