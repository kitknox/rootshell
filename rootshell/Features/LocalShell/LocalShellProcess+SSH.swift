#if !targetEnvironment(macCatalyst) && !CHINA_BUILD

import Foundation

extension LocalShellProcess {
    @MainActor
    static func sshCommand(_ argv: [String], io: ShellCommandIO, run: SSH) async -> Int32 {
        let usage = "usage: ssh [-nTq] [-p port] [-i identity] [-J jump] [user@]host 'remote command'\n"
        func usageError() async -> Int32 {
            await io.deliver(Data(usage.utf8), to: io.stderr)
            return 255
        }
        func fail(_ message: String) async -> Int32 {
            await io.deliver(Data("ssh: \(message)\n".utf8), to: io.stderr)
            return 255
        }

        let invocation = SSHCommandParser.parseExec(argv: ["ssh"] + argv.dropFirst())
        switch invocation.result {
        case .help:
            guard argv.last == "-h" || argv.last == "--help" else { return await usageError() }
            await io.deliver(Data(usage.utf8), to: io.stdout)
            return 0
        case .error(let message):
            return await fail(message)
        case .needsPassword:
            return await fail("No saved authentication. Configure a key or saved password in rootshell before retrying.")
        case .success(let config):
            guard let command = config.remoteCommand else { return await usageError() }
            do {
                let resolved = try await resolve(config)
                var streams = io
                if invocation.nullStdin { streams.stdin = nil }
                return try await run(resolved, SSHConfig.command(command, applying: config.remoteCommandPolicy), streams)
            } catch is CancellationError {
                return 130
            } catch let error as HeadlessSSHExecutor.ExecError {
                return await fail(String(localized: error.localizedStringResource))
            } catch {
                return await fail(error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func resolve(_ config: SSHConfig) async throws -> SSHConfig {
        try Task.checkCancellation()
        var config = config
        var chain = config.jumpChain
        for index in chain.indices {
            let hop = chain[index]
            if case .password("") = hop.authMethod {
                guard SSHPasswordManager.shared.hasPassword(host: hop.host, port: hop.port, username: hop.username) else {
                    throw ShellError.ioError("Configure a saved key or password for the jump host in rootshell.")
                }
                chain[index].authMethod = .savedPassword
            }
        }
        config.jumpChain = chain
        let resolved = try await config.resolvedConfig()
        try Task.checkCancellation()
        return resolved
    }

    /// Select the process session only for this synchronous check. A pane
    /// may have selected its own session on the main thread between awaits.
    @MainActor
    static func validateSCPPath(_ path: String, sessionID: UUID, download: Bool) throws {
        let previous = ios_getContext()
        ios_switchSession(IOSSystemSessionKey.key(for: sessionID))
        defer {
            if let previous { ios_switchSession(previous) } else { ios_releaseCurrentSession() }
        }
        if download {
            var info = stat()
            if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
                throw ShellError.ioError("Refusing to download to a symbolic link")
            }
        }
        // Recursive downloads can have new intermediate directories. Check
        // the nearest existing parent before creating them, then recheck the
        // concrete path immediately before opening it.
        var candidate = path
        if download {
            var info = stat()
            while lstat(candidate, &info) != 0, errno == ENOENT {
                let parent = (candidate as NSString).deletingLastPathComponent
                if parent.isEmpty || parent == candidate { break }
                candidate = parent
            }
        }
        let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
        guard !path.isEmpty, ios_command_path_allowed(candidate),
              BookmarkedLocationsManager.shared.isAccessiblePath(resolved) else {
            throw ShellError.ioError("Local path must be in Documents or a bookmarked location")
        }
    }

    @MainActor
    static func scpCommand(_ argv: [String], cwd: String, sessionID: UUID, io: ShellCommandIO) async -> Int32 {
        do {
            switch SCPCommandParser.parse(argv: ["scp"] + argv.dropFirst()) {
            case .help:
                await io.deliver(Data("usage: scp [-r] [-P port] [-i key] [-J jump] source destination\n".utf8), to: io.stdout)
                return argv.count == 1 ? 1 : 0
            case .error(let message):
                throw ShellError.ioError(message)
            case .needsPassword:
                throw ShellError.ioError("Configure a key or saved password in rootshell before retrying.")
            case .success(var command, let config):
                if let identity = command.identityFile, SSHCommandParser.findKeyByIdentityPath(identity) == nil {
                    throw ShellError.ioError("No matching rootshell identity for -i")
                }
                guard (1...65535).contains(config.port) else { throw ShellError.ioError("Invalid port") }
                // SCPTransfer normally resolves relative paths against the app's
                // physical cwd, which can belong to a different pane.
                func resolveFile(_ file: SCPParsedCommand.FileSpec) throws -> SCPParsedCommand.FileSpec {
                    switch file {
                    case .local(let path):
                        let url = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
                        guard !path.isEmpty else { throw ShellError.ioError("Missing local path") }
                        let absolute = url.absoluteURL.path
                        try validateSCPPath(absolute, sessionID: sessionID, download: command.direction == .download)
                        return .local(path: absolute)
                    case .remote(let user, let host, _):
                        guard host == config.host, user == nil || user == config.username else {
                            throw ShellError.ioError("Use one remote host per scp command")
                        }
                        return file
                    }
                }
                command.sources = try command.sources.map(resolveFile)
                command.destination = try resolveFile(command.destination)
                let transfer = SCPTransfer(command: command, config: try await resolve(config))
                let downloading = command.direction == .download
                transfer.validateLocalPath = { try validateSCPPath($0, sessionID: sessionID, download: downloading) }
                // No prompt callbacks. The existing SSH validator rejects an
                // untrusted key and keyboard-interactive challenges fail.
                try await transfer.run()
                return 0
            }
        } catch is CancellationError {
            return 130
        } catch is HostKeyRejectedError {
            await io.deliver(Data("scp: verify the host key in a terminal session before retrying.\n".utf8), to: io.stderr)
            return 1
        } catch {
            await io.deliver(Data("scp: \(error.localizedDescription)\n".utf8), to: io.stderr)
            return 1
        }
    }

    @MainActor
    static func runSSH(
        _ config: SSHConfig, command: String, io: ShellCommandIO,
        onKeyboardInteractiveChallenge: ((KeyboardInteractiveChallenge) async -> [String]?)? = nil
    ) async throws -> Int32 {
        let connection = try await HeadlessSSHExecutor.open(
            config: config, logLabel: "Local shell", onKeyboardInteractiveChallenge: onKeyboardInteractiveChallenge
        )
        do {
            let status = try await connection.stream(command: command, io: io)
            await connection.close()
            return status
        } catch {
            await connection.close()
            throw error
        }
    }
}

#endif
