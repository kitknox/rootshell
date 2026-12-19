#if !targetEnvironment(macCatalyst)

import Foundation

/// A shared stdin cursor for a redirect, pipeline stage or process request.
/// Substitutions and child commands borrow this object, including any unread
/// bytes buffered by read. The first native command creates a local socket
/// pair so read can peek through the next newline without stealing bytes.
nonisolated final class ShellInput: @unchecked Sendable {
    private let lock = UnfairLock()
    private let next: @Sendable () -> Data?
    private var buffer: Data
    private var reader: Int32 = -1

    init(_ data: Data) {
        buffer = data
        next = { nil }
    }

    init(next: @escaping @Sendable () -> Data?) {
        buffer = Data()
        self.next = next
    }

    deinit {
        if reader >= 0 { close(reader) }
    }

    /// Called under lock. A single producer keeps unread bytes available
    /// to later commands even if the first consumer exits early.
    private func prepareReader() -> Bool {
        if reader >= 0 { return true }
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { return false }
        let writer = fds[1]
        var enabled: Int32 = 1
        guard setsockopt(writer, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0 else {
            close(fds[0])
            close(writer)
            return false
        }
        reader = fds[0]
        let first = buffer
        buffer = Data()
        // Don't retain self. Closing the last reader breaks a blocked
        // write, and the pipeline closes the upstream on stage exit.
        DispatchQueue.global(qos: .userInitiated).async { [next] in
            defer { close(writer) }
            if !Self.write(first, to: writer) { return }
            while let chunk = next(), !chunk.isEmpty {
                if !Self.write(chunk, to: writer) { return }
            }
        }
        return true
    }

    /// Every command receives its own FILE, but dup shares the unread bytes.
    /// A producer blocked on the upstream stage never delays a command's exit.
    func openStream() -> UnsafeMutablePointer<FILE>? {
        lock.withLock {
            guard prepareReader() else { return nil }
            let fd = dup(reader)
            guard fd >= 0 else { return nil }
            guard let stream = fdopen(fd, "r") else {
                close(fd)
                return nil
            }
            setvbuf(stream, nil, _IONBF, 0)
            return stream
        }
    }

    /// Only one consumer borrows this cursor at a time. Peek before the
    /// async write and commit only bytes accepted by the remote channel.
    /// A cancelled writer never consumes the next command's input.
    func forward(to send: @Sendable (Data) async throws -> Void) async throws {
        let stopped = CancellationToken()
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let chunk = try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(with: Result { try self.peek(until: stopped) })
                    }
                }
                guard let chunk else { return }
                try Task.checkCancellation()
                try await send(chunk)
                try consume(chunk.count)
            }
        } onCancel: {
            stopped.cancel()
        }
    }

    private func peek(until stopped: CancellationToken) throws -> Data? {
        try lock.withLock {
            guard prepareReader() else { throw ShellError.ioError("Cannot open shell input") }
            var probe = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
            var bytes = [UInt8](repeating: 0, count: 8192)
            while !stopped.isCancelled {
                let ready = poll(&probe, 1, 25)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw ShellError.ioError("Cannot wait for shell input") }
                let n = recv(reader, &bytes, 8192, MSG_PEEK | MSG_DONTWAIT)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                if n == 0 { return nil }
                guard n > 0 else { throw ShellError.ioError("Cannot read shell input") }
                return Data(bytes.prefix(n))
            }
            return nil
        }
    }

    private func consume(_ count: Int) throws {
        try lock.withLock {
            var bytes = [UInt8](repeating: 0, count: count)
            var remaining = count
            while remaining > 0 {
                let n = recv(reader, &bytes, remaining, MSG_DONTWAIT)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw ShellError.ioError("Cannot advance shell input") }
                remaining -= n
            }
        }
    }

    func readChunk() -> Data? {
        lock.withLock {
            if reader >= 0 {
                var bytes = [UInt8](repeating: 0, count: 8192)
                var n: Int
                repeat { n = read(reader, &bytes, 8192) } while n < 0 && errno == EINTR
                return n > 0 ? Data(bytes.prefix(n)) : nil
            }
            guard !buffer.isEmpty else { return next() }
            let count = min(8192, buffer.count)
            defer { buffer.removeFirst(count) }
            return Data(buffer.prefix(count))
        }
    }

    func readLine() -> String? {
        lock.withLock {
            if reader >= 0 {
                // No user-space read-ahead here. The next command may dup
                // this descriptor and must see the byte after the newline.
                var line = Data()
                var bytes = [UInt8](repeating: 0, count: 8192)
                while true {
                    let available = recv(reader, &bytes, 8192, MSG_PEEK)
                    if available < 0 && errno == EINTR { continue }
                    if available <= 0 { break }
                    let count = bytes[..<available].firstIndex(of: 10).map { $0 + 1 } ?? available
                    let n = read(reader, &bytes, count)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { break }
                    if bytes[n - 1] == 10 {
                        line.append(contentsOf: bytes.prefix(n - 1))
                        return String(decoding: line, as: UTF8.self)
                    }
                    line.append(contentsOf: bytes.prefix(n))
                }
                return line.isEmpty ? nil : String(decoding: line, as: UTF8.self)
            }
            while true {
                if let nl = buffer.firstIndex(of: 10) {
                    let line = buffer[..<nl]
                    buffer.removeSubrange(buffer.startIndex...nl)
                    return String(decoding: line, as: UTF8.self)
                }
                guard let chunk = next(), !chunk.isEmpty else {
                    defer { buffer = Data() }
                    return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
                }
                buffer.append(chunk)
            }
        }
    }

    private static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, start.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}

#endif
