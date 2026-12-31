#if !targetEnvironment(macCatalyst)

import Foundation
import os

/// Runs `rex cp` for the local shell: typed at the prompt, or reached
/// through ios_system inside a list, a pipe or a script.
@MainActor
enum RexCopyRunner {

    /// Prints progress and failures to `output`. The exit status: 0 when the
    /// copy is in place, 130 when it was interrupted, else 1.
    /// `inline` redraws one progress line, which only a terminal shows right;
    /// otherwise each tenth of the way is a line of its own.
    static func run(
        _ copy: RexCopyCommand,
        directory: String,
        inline: Bool,
        output: @escaping @Sendable (String) -> Void
    ) async -> Int32 {
        let showsProgress = copy.progress
        let lastTenth = OSAllocatedUnfairLock(initialState: -1)
        let report: @Sendable (RexTransferProgress) -> Void = { progress in
            guard showsProgress else { return }
            let percent = Int(progress.fraction * 100)
            if !inline {
                guard lastTenth.withLock({ last in
                    defer { last = max(last, percent / 10) }
                    return percent / 10 > last
                }) else { return }
            }
            let done = ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: progress.total, countStyle: .file)
            output(inline ? "\r\u{1B}[K\(percent)%  \(done) of \(total)" : "\(percent)%  \(done) of \(total)\n")
        }
        var failure: String?
        var interrupted = false
        do {
            let transfer = try transfer(for: copy)
            let resolver = LocalPathResolver.current()
            // A quoted or escaped `~` is a folder named ~, as in a shell.
            func local(_ source: RexCopyCommand.LocalSource) -> String {
                let path = source.path
                let expanded: String
                if path.hasPrefix("/") {
                    expanded = path
                } else if source.expandsTilde, let home = ShellTilde.expand(path, home: ShellTilde.defaultHome) {
                    expanded = home
                } else {
                    expanded = (directory as NSString).appendingPathComponent(path)
                }
                return resolver.resolve(expanded)
            }
            // The folder a relative pattern sits in is literal, wildcards and all.
            func globPattern(_ pattern: String) -> String {
                if pattern.hasPrefix("/") { return pattern }
                func literal(_ folder: String) -> String {
                    folder.replacingOccurrences(
                        of: #"[\\*?\[\]]"#, with: #"\\$0"#, options: .regularExpression)
                }
                // Its own `~` is unquoted: the parser escapes a literal one.
                if let expanded = ShellTilde.expand(pattern, home: literal(ShellTilde.defaultHome)) { return expanded }
                return literal(resolver.resolve(directory)) + "/" + pattern
            }
            switch copy.direction {
            case .upload(let sources, let remote):
                let urls = sources.flatMap { source -> [String] in
                    guard let pattern = source.pattern else { return [local(source)] }
                    // No match leaves the word as typed, as a shell would.
                    let matches = expandLocal(globPattern(pattern))
                    return matches.isEmpty ? [local(source)] : matches
                }.map { URL(fileURLWithPath: $0) }
                _ = try await transfer.copyToServer(urls, remote: remote, recursive: copy.recursive, progress: report)
            case .download(let sources, let destination):
                try await transfer.copyFromServer(
                    sources, to: URL(fileURLWithPath: local(destination)), recursive: copy.recursive, progress: report)
            }
        } catch {
            interrupted = Task.isCancelled || error is CancellationError
            failure = interrupted ? "copy cancelled; the destination is unchanged" : RexFileTransfer.describe(error)
        }
        var text = showsProgress && inline ? "\r\u{1B}[K" : ""
        if let failure { text += "rex: \(failure)\n" }
        if !text.isEmpty { output(text) }
        return failure == nil ? 0 : interrupted ? 130 : 1
    }

    /// The server's file methods, holding the copy's block in the session
    /// `-s` names when it does.
    private static func transfer(for copy: RexCopyCommand) throws -> RexFileTransfer {
        let controller = try server(named: copy.server)
        let transfer = try controller.fileTransfer()
        guard let wanted = copy.session else { return transfer }
        let attached = controller.sessions.filter { controller.attachedSessionIDs.contains($0.sessionId) }
        guard let session = attached.first(where: { $0.label == wanted || $0.sessionId == wanted }) else {
            throw RexActionFailure.refused("no attached session \(wanted) on \(controller.serverName)")
        }
        return RexFileTransfer(
            channel: transfer.channel, transport: transfer.transport, serverKey: transfer.serverKey,
            isLocalSocket: transfer.isLocalSocket, sessionID: session.sessionId
        )
    }

    /// The connected server a name picks: its name or this device's name
    /// for it, ignoring case. With no name, the only one connected.
    private static func server(named name: String?) throws -> RexController {
        let connected = RexController.all.filter(\.isActive)
        func qualifiedName(_ server: RexController) -> String {
            "\(server.serverKind.rawValue)@\(server.serverName)"
        }
        let names = connected.map { qualifiedName($0) }.sorted().joined(separator: ", ")
        guard let name else {
            guard connected.count == 1, let only = connected.first else {
                throw RexActionFailure.refused(connected.isEmpty
                    ? "rootshell is not connected to a multiplexer server"
                    : "rootshell is connected to several servers (\(names)); name one with -S or NAME:PATH")
            }
            return only
        }
        let matches = connected.filter {
            $0.serverName.caseInsensitiveCompare(name) == .orderedSame
                || qualifiedName($0).caseInsensitiveCompare(name) == .orderedSame
                || $0.endpoint.displayName.caseInsensitiveCompare(name) == .orderedSame
        }
        guard let match = matches.first else {
            throw RexActionFailure.refused(connected.isEmpty
                ? "rootshell is not connected to a multiplexer server"
                : "no connected server is named \(name) (connected: \(names))")
        }
        // Two servers can share a name; guessing could copy to the wrong one.
        guard matches.count == 1 else {
            let choices = matches.map(qualifiedName).sorted()
            if Set(choices).count == choices.count {
                throw RexActionFailure.refused("several servers are named \(name). Choose one with -S \(choices.joined(separator: " or -S "))")
            }
            throw RexActionFailure.refused("several servers share the same qualified name. Disconnect the others first.")
        }
        return match
    }

    /// A pattern's matches; empty when it has none.
    private static func expandLocal(_ pattern: String) -> [String] {
        var matches = glob_t()
        defer { globfree(&matches) }
        guard glob(pattern, 0, nil, &matches) == 0 else { return [] }
        return (0..<Int(matches.gl_matchc)).compactMap { matches.gl_pathv[$0].map { String(cString: $0) } }
    }
}

// MARK: - ios_system entry point

/// `rex` inside a list, a pipe or a script. ios_system has already split,
/// unquoted and expanded the words.
@_cdecl("rex_main")
func rex_main(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32 {
    let arguments = ["rex"] + IOSSystemBridge.arguments(argc: argc, argv: argv)
    switch RexCopyCommand.parse(arguments: arguments) {
    case .help:
        IOSSystemBridge.write(RexCopyCommand.helpText)
        return 0
    case .error(let message):
        IOSSystemBridge.write("rex: \(message)\n")
        return 1
    case .copy(let copy):
        // The invoking session's own folder: the process-wide one belongs to
        // whichever pane changed it last.
        let directory = ios_getenv("PWD").map { String(cString: $0) } ?? FileManager.default.currentDirectoryPath
        guard !ios_sessionCancelRequested() else { return 130 }
        // Interrupting the command, or closing its pane, cancels the copy.
        let cancelFD = ios_sessionCancelFD()
        return IOSSystemBridge.pump(name: "rex", blockingWrites: true) { writer in
            let cancelSource = cancelFD >= 0 ? DispatchSource.makeReadSource(fileDescriptor: cancelFD, queue: .global()) : nil
            let copying = Task { @MainActor in
                let status = await RexCopyRunner.run(copy, directory: directory, inline: false) { writer.write($0) }
                cancelSource?.cancel()
                writer.finish(exitStatus: status)
            }
            cancelSource?.setEventHandler {
                copying.cancel()
                cancelSource?.cancel()
            }
            cancelSource?.resume()
        }
    }
}

#endif
