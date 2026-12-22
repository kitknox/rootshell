#if DEBUG && os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import os

/// Load only the embedded, signed framework in builds that include the port.
/// Keep it mapped for the app lifetime because libuv owns worker threads.
nonisolated enum NeovimCommand {
    private typealias Run = @convention(c) (UnsafePointer<RSHost>, Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
    private typealias Theme = @convention(c) (UInt64) -> Void
    private typealias Resize = @convention(c) (UInt64, Int32, Int32) -> Void
    private static let runtime = Bundle.main.url(forResource: "NvimRuntime", withExtension: nil)
    private static let api: (run: Run, resize: Resize, theme: Theme)? = {
        guard runtime != nil, let frameworks = Bundle.main.privateFrameworksURL,
              let handle = dlopen(frameworks.appendingPathComponent("nvim.framework/nvim").path, RTLD_LOCAL | RTLD_NOW),
              let run = dlsym(handle, "rs_nvim_run"),
              let theme = dlsym(handle, "rs_nvim_theme_changed"),
              let resize = dlsym(handle, "rs_nvim_resize") else { return nil }
        return (unsafeBitCast(run, to: Run.self), unsafeBitCast(resize, to: Resize.self), unsafeBitCast(theme, to: Theme.self))
    }()

    private static let extraRoots = [runtime, FileManager.default.temporaryDirectory]
        .compactMap { $0?.resolvingSymlinksInPath().path }

    private static func isRuntimePath(_ path: String) -> Bool {
        let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        return extraRoots.contains { resolved == $0 || resolved.hasPrefix($0 + "/") }
    }

    static var available: Bool { api != nil }

    static func backgroundChanged(_ key: UnsafeRawPointer) {
        api?.theme(UInt64(UInt(bitPattern: key)))
    }

    static func resize(_ key: UnsafeRawPointer, columns: UInt16, rows: UInt16) {
        api?.resize(UInt64(UInt(bitPattern: key)), Int32(columns), Int32(rows))
    }

    static func run(_ args: [String], key: UnsafeRawPointer, input: UnsafeMutablePointer<FILE>,
                    output: UnsafeMutablePointer<FILE>, error: UnsafeMutablePointer<FILE>) -> Int32 {
        guard let api, let runtime, let cwd = ios_getLogicalPWD(key) as String? else { return 1 }
        var values: [String: String] = [:]
        if let entries = environmentVariables(0) {
            var i = 0
            while let entry = entries[i] {
                let pair = String(cString: entry).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
                i += 1
            }
        }
        values["VIMRUNTIME"] = runtime.path
        values["HOME"] = URL.documentsDirectory.path
        // The app uses Library for Ghostty's XDG paths. Keep editor files
        // visible to local shell commands and inside the shell's home.
        for (key, relative) in ["XDG_CONFIG_HOME": ".config", "XDG_DATA_HOME": ".local/share",
                                "XDG_STATE_HOME": ".local/state", "XDG_CACHE_HOME": ".cache"] {
            let dir = URL.documentsDirectory.appendingPathComponent(relative)
            if let existing = values[key], existing.hasPrefix("/"), ios_command_path_allowed(existing) {
                continue
            }
            values[key] = dir.path
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        values["XDG_RUNTIME_DIR"] = FileManager.default.temporaryDirectory.path
        values["PWD"] = cwd
        values["SHELL"] = "sh"
        values["TMPDIR"] = FileManager.default.temporaryDirectory.path
        var host = RSHost()
        host.id = UInt64(UInt(bitPattern: key))
        host.columns = values["COLUMNS"].flatMap(Int32.init) ?? 80
        host.rows = values["LINES"].flatMap(Int32.init) ?? 24
        host.input = input
        host.output = output
        host.error = error
        host.allowed = { path in
            guard let path else { return false }
            if ios_command_path_allowed(path) { return true }
            let reason = errno
            if NeovimCommand.isRuntimePath(String(cString: path)) { return true }
            errno = reason
            return false
        }
        host.parser = { rootshell_grammar($0) }
        #if ENABLE_DEVTOOLS
        host.start_lsp = rootshellStartLanguageServer
        #endif
        #if !CHINA_BUILD
        host.executable = { name in
            guard let name else { return false }
            return LocalShellProcess.canRun(String(cString: name))
        }
        host.launch = { NeovimJobs.launch($0, $1, $2, $3, $4, $5, $6, $7) }
        host.cancel = { NeovimJobs.cancel($0) }
        host.shell = neovimShell
        #endif
        var argv = args.map { strdup($0) } + [nil]
        let env = values.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for arg in argv { free(arg) }
            for entry in env { free(entry) }
        }
        guard !argv.dropLast().contains(nil), !env.dropLast().contains(nil) else { return 1 }
        return cwd.withCString { path in
            host.cwd = path
            return env.map { $0.map { UnsafePointer($0) } }.withUnsafeBufferPointer { entries in
                host.environment = entries.baseAddress
                return api.run(&host, Int32(args.count), &argv)
            }
        }
    }
}

#if !CHINA_BUILD
private nonisolated func neovimShell(
    _ args: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ cwd: UnsafePointer<CChar>?,
    _ env: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ input: UnsafePointer<CChar>?, _ length: Int,
    _ output: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, _ count: UnsafeMutablePointer<Int>?
) -> Int32 {
    guard let args, let cwd, let output, let count else { return -1 }
    var words = [String]()
    while let word = args[words.count] { words.append(String(cString: word)) }
    let argv = words
    let exports = NeovimJobs.exports(env)
    let bytes = input.map { Data(bytes: $0, count: length) }
    let shell = LocalShellProcess(workspace: String(cString: cwd))
    let result = OSAllocatedUnfairLock(initialState: (status: Int32(-1), data: Data()))
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        let collect: @Sendable (Data) -> Void = { data in result.withLock { $0.data.append(data) } }
        do {
            let code = try await shell.run(argv: argv, stdin: bytes, exports: exports, stdout: collect, stderr: collect)
            result.withLock { $0.status = code }
        } catch {
            collect(Data(error.localizedDescription.utf8))
        }
    }
    done.wait()
    let value = result.withLock { $0 }
    guard let buffer = malloc(value.data.count + 1)?.assumingMemoryBound(to: CChar.self) else { return -1 }
    value.data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: value.data.count))
    buffer[value.data.count] = 0
    output.pointee = buffer
    count.pointee = value.data.count
    return value.status
}
#endif
#endif
