#if !targetEnvironment(macCatalyst)

import Foundation

/// Shared, non-TTY ios_system transport for shell pipelines and process hosts.
/// The caller owns the selected session until the command and both drains finish.
nonisolated final class IOSSystemCommand: @unchecked Sendable {
    // One coordinator per ios_system session. The pinned framework's kill
    // operation wakes EVERY command sharing the session. Close a broken
    // producer's pipe immediately, but only use the session wakeup once no
    // live siblings remain. Joining here, rather than inside a stopped
    // pipeline stage, lets downstream consumers receive EOF and finish.
    private let lock = NSLock()
    private var active = 0
    private var stopped: [(handle: OpaquePointer, release: () -> Void)] = []

    func begin() {
        lock.lock()
        active += 1
        lock.unlock()
    }

    func end(session: UnsafeRawPointer, stopping: (handle: OpaquePointer, release: () -> Void)? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let stopping { stopped.append(stopping) }
        active -= 1
        // Reap commands that exited on EPIPE even if another job is still
        // running. The lock also excludes new launches during the final wake.
        repeat {
            stopped.removeAll { worker in
                if ios_command_try_wait(worker.handle, nil) {
                    worker.release()
                    return true
                }
                if active == 0 { rootshell_cancel_command(worker.handle, session) }
                return false
            }
            if active != 0 || stopped.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.01)
        } while true
    }

    /// Call after bookmark restoration. No TTY, user startup scripts or pane state.
    @MainActor
    static func configureNoninteractiveSession(_ sessionID: UUID, workingDirectory: String?) {
        let ptr = IOSSystemSessionKey.key(for: sessionID)
        ios_switchSession(ptr)

        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].path

        // Deliberately pinned rather than reading TerminalTypeSettings.local:
        // this is a non-interactive harness whose output the agent parses, and
        // it already fixes COLUMNS/LINES for the same reason.
        ios_setenv("TERM", "xterm-256color", 1)
        ios_setenv("HOME", documentsPath, 1)
        ios_setenv("COLUMNS", "200", 1)
        ios_setenv("LINES", "50", 1)

        // Set SSL certificate file path for curl HTTPS support
        if let cacertPath = CurlResourceManager.shared.cacertPath {
            ios_setenv("SSL_CERT_FILE", cacertPath, 1)
        }

        // Search the dedicated tools directory, never the Documents root.
        var paths = ["\(documentsPath)/bin"]
        #if !targetEnvironment(simulator)
        paths += ["/usr/bin", "/bin", "/usr/local/bin"]
        #endif
        ios_setenv("PATH", paths.joined(separator: ":"), 1)

        // Set ios_system's mini root FIRST (resets CWD to miniroot)
        ios_setMiniRoot(documentsPath)
        BookmarkedLocationsManager.shared.configureIOSSystem()

        // Set working directory — use provided CWD if valid, otherwise Documents
        if let wd = workingDirectory, wd.hasPrefix("/") {
            ios_setDirectoryURL(URL(fileURLWithPath: wd))
        }
        let cwdPath = (ios_getLogicalPWD(ptr) as String?) ?? documentsPath
        ios_setenv("PWD", cwdPath, 1)

        // Set window size for the session
        ios_setWindowSize(200, 50, ptr)
    }

    func stream(
        _ command: String,
        session sessionPtr: UnsafeRawPointer,
        cancellationToken: CancellationToken,
        isLocallyCancelled: @Sendable () -> Bool = { false },
        stdoutReaderClosed: CancellationToken? = nil,
        inputProvider: ShellInput?,
        outputSink: @escaping @Sendable (Data) -> Bool,
        errorSink: @escaping @Sendable (Data) -> Void,
        didStart: (OpaquePointer) -> Void = { _ in },
        willRelease: @escaping (OpaquePointer) -> Void = { _ in }
    ) -> Int32 {
        guard !cancellationToken.isCancelled, !isLocallyCancelled() else { return 130 }
        // Each successful pipe transfers one end to stdio and the other to
        // the pump. Roll back partial setup, including fdopen failures.
        func outputPipe() -> (UnsafeMutablePointer<FILE>, Int32)? {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { return nil }
            guard let file = fdopen(fds[1], "w") else {
                close(fds[0])
                close(fds[1])
                return nil
            }
            _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
            setvbuf(file, nil, _IONBF, 0)
            return (file, fds[0])
        }

        let input = inputProvider.map { $0.openStream() } ?? fopen("/dev/null", "r")
        guard let stdinFile = input else { return 1 }
        guard let (stdoutFile, stdoutReadFd) = outputPipe() else {
            fclose(stdinFile)
            return 1
        }
        guard let (stderrFile, stderrReadFd) = outputPipe() else {
            fclose(stdinFile)
            fclose(stdoutFile)
            close(stdoutReadFd)
            return 1
        }
        func closeStreams() {
            fclose(stdinFile)
            fclose(stdoutFile)
            fclose(stderrFile)
        }

        // Configure async execution
        var options = ios_async_default_options()
        options.input = stdinFile
        options.output = stdoutFile
        options.error = stderrFile
        options.session = UnsafeMutableRawPointer(mutating: sessionPtr)
        options.timeout_ms = -1

        begin()
        guard let cmdHandle = ios_system_async(command, &options) else {
            close(stdoutReadFd)
            close(stderrReadFd)
            closeStreams()
            end(session: sessionPtr)
            return 1
        }

        var filesClosed = false
        var stopWorker = false
        defer {
            close(stdoutReadFd)
            close(stderrReadFd)
            // The handle borrows all three FILEs until the worker exits.
            let release = {
                if !filesClosed { closeStreams() }
                willRelease(cmdHandle)
                ios_command_release(cmdHandle)
            }
            if stopWorker {
                end(session: sessionPtr, stopping: (cmdHandle, release))
            } else {
                release()
                end(session: sessionPtr)
            }
        }

        // Stream stdout to sink
        _ = fcntl(stdoutReadFd, F_SETFL, fcntl(stdoutReadFd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(stderrReadFd, F_SETFL, fcntl(stderrReadFd, F_GETFL) | O_NONBLOCK)
        let readBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: 8192)
        defer { readBuf.deallocate() }

        didStart(cmdHandle)

        var sinkClosed = false
        var producedOutput = false
        var stdoutEOF = false
        var stderrEOF = false

        func drain(_ fd: Int32, sink: ((Data) -> Bool)? = nil, eofFlag: inout Bool) -> Bool {
            var didRead = false
            // Bound each turn so a busy stdout cannot starve stderr or cancellation.
            for _ in 0..<16 {
                let bytesRead = read(fd, readBuf, 8192)
                if bytesRead > 0 {
                    didRead = true
                    if fd == stdoutReadFd { producedOutput = true }
                    if let sink, !sink(Data(bytes: readBuf, count: bytesRead)) {
                        sinkClosed = true
                        return true
                    }
                    continue
                }

                if bytesRead == 0 {
                    eofFlag = true
                    return didRead
                }

                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    return didRead
                }
                if err == EINTR {
                    continue
                }
                eofFlag = true
                return didRead
            }
            return didRead
        }

        while true {
            var didWork = false

            if !stdoutEOF {
                didWork = drain(stdoutReadFd, sink: outputSink, eofFlag: &stdoutEOF) || didWork
            }
            if !stderrEOF {
                didWork = drain(stderrReadFd, sink: { chunk in
                    errorSink(chunk)
                    return true
                }, eofFlag: &stderrEOF) || didWork
            }

            // A closed reader is not a cancellation request. A command
            // such as touch still runs. After the first write, closure also
            // ends an idle producer (tail -f) without waiting for more data.
            let cancelled = cancellationToken.isCancelled
            if cancelled || sinkClosed || isLocallyCancelled()
                || (producedOutput && stdoutReaderClosed?.isCancelled == true) {
                stopWorker = !filesClosed
                return cancelled ? 130 : 141
            }
            if !filesClosed && ios_command_try_wait(cmdHandle, nil) {
                closeStreams()
                filesClosed = true
                let status = ios_command_get_status(cmdHandle)
                if status == IOS_CMD_KILLED || status == IOS_CMD_TIMEOUT {
                    // Deferred cleanup can retain its private writers. Drain a
                    // bounded final turn and finish without waiting for EOF.
                    if !stdoutEOF { _ = drain(stdoutReadFd, sink: outputSink, eofFlag: &stdoutEOF) }
                    if !stderrEOF {
                        _ = drain(stderrReadFd, sink: { chunk in
                            errorSink(chunk)
                            return true
                        }, eofFlag: &stderrEOF)
                    }
                    break
                }
            }

            if filesClosed && stdoutEOF && stderrEOF {
                break
            }

            if !didWork {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }

        return ios_command_wait(cmdHandle)
    }

}

#endif
