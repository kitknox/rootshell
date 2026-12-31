//
//  TailscaleNetcat.swift
//  rootshell
//
//  `tailscale nc`: joins a command's standard input and output to a TCP
//  connection over the tailnet.
//

#if !CHINA_BUILD && !targetEnvironment(macCatalyst)

import Darwin
import Foundation
import os

nonisolated enum TailscaleNetcat {
    private struct Failure: Error { var message: String }
    private static let connectTimeout: Duration = .seconds(15)

    /// Runs on the command's own thread. `cancelFD` becomes readable on Ctrl-C.
    static func run(host: String, port: UInt16, cancelFD: Int32) -> Int32 {
        // The routing below needs the main actor.
        guard !IOSSystemBridge.isMainThreadSourcing.withLock({ $0 }) else {
            IOSSystemBridge.writeError("tailscale: not available from .rootshellrc or source\n")
            return 1
        }
        let done = DispatchSemaphore(value: 0)
        // `abandoned` hands a connection that arrives after Ctrl-C back to close.
        let state = OSAllocatedUnfairLock<(result: Result<Int32, Error>?, abandoned: Bool)>(uncheckedState: (nil, false))
        Task.detached {
            let result: Result<Int32, Error>
            do { result = .success(try await connect(host: host, port: port)) } catch { result = .failure(error) }
            let abandoned = state.withLockUnchecked { state in
                state.result = result
                return state.abandoned
            }
            if abandoned, case .success(let fd) = result { close(fd) }
            done.signal()
        }
        while done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            guard ios_sessionCancelRequested() else { continue }
            let late = state.withLockUnchecked { state in
                state.abandoned = true
                return state.result
            }
            if case .success(let fd) = late { close(fd) }
            return 130
        }
        switch state.withLockUnchecked({ $0.result }) {
        case .success(let fd):
            defer { close(fd) }
            return relay(fd, cancelFD: cancelFD)
        case .failure(let error):
            let message = (error as? Failure)?.message ?? error.localizedDescription
            IOSSystemBridge.writeError("tailscale: \(TailscaleCommand.safe(message))\n")
            return 1
        case nil:
            return 1
        }
    }

    private static func connect(host: String, port: UInt16) async throws -> Int32 {
        guard await TailnetController.isOn else { throw Failure(message: "Tailscale is stopped. Run 'tailscale up' to connect.") }
        if await TailnetController.mode == .rootshellOnly {
            if let ip = await TailnetDialer.route(host) {
                return try await TailnetGo.dialTCP(host: ip, port: Int(port), timeout: connectTimeout)
            }
            guard await !TailnetDialer.blocksDirectFallback(for: host) else {
                throw Failure(message: "can't reach \(host) through Tailscale")
            }
        }
        // The VPN, or the network for a host off the tailnet, takes it from here.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try systemConnect(host: host, port: port) })
            }
        }
    }

    private static func systemConnect(host: String, port: UInt16) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &list)
        guard status == 0 else { throw Failure(message: "\(host): \(String(cString: gai_strerror(status)))") }
        defer { freeaddrinfo(list) }
        var lastError = ECONNREFUSED
        var next = list
        while let address = next?.pointee {
            next = address.ai_next
            let fd = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
            guard fd >= 0 else { lastError = errno; continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var failure: Int32 = 0
            if Darwin.connect(fd, address.ai_addr, address.ai_addrlen) != 0 {
                failure = errno
                if failure == EINPROGRESS {
                    var item = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    var length = socklen_t(MemoryLayout<Int32>.size)
                    if poll(&item, 1, Int32(connectTimeout.components.seconds * 1000)) <= 0 {
                        failure = ETIMEDOUT
                    } else if getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) != 0 {
                        failure = errno
                    }
                }
            }
            if failure == 0 { return fd }
            lastError = failure
            close(fd)
        }
        throw Failure(message: "\(host) port \(port): \(String(cString: strerror(lastError)))")
    }

    /// Copies both ways until the other end closes. The end of standard input
    /// only ends sending, so a reply still arrives.
    private static func relay(_ socket: Int32, cancelFD: Int32) -> Int32 {
        guard let output = IOSSystemBridge.outputStream() else { return 1 }
        _ = fcntl(socket, F_SETFL, fcntl(socket, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Nested commands can have an input without a descriptor: nothing to send.
        let input = ios_get_thread_stdin().map { fileno($0) } ?? -1
        var isReading = input >= 0
        var hasShutDown = false
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var pending: ArraySlice<UInt8> = []

        while true {
            if !isReading, pending.isEmpty, !hasShutDown {
                hasShutDown = true
                shutdown(socket, SHUT_WR)
            }
            // poll skips negative descriptors.
            var items = [
                pollfd(fd: socket, events: Int16(POLLIN) | (pending.isEmpty ? 0 : Int16(POLLOUT)), revents: 0),
                pollfd(fd: isReading && pending.isEmpty ? input : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: cancelFD, events: Int16(POLLIN), revents: 0),
            ]
            if poll(&items, nfds_t(items.count), -1) < 0 {
                if errno == EINTR { continue }
                return fail(errno)
            }
            if items[2].revents != 0 { return 130 }
            if items[0].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
                let count = read(socket, &buffer, buffer.count)
                if count == 0 { return 0 }
                if count > 0 {
                    // The reader is gone, as with `| head`.
                    guard fwrite(buffer, 1, count, output) == count, fflush(output) == 0 else { return 1 }
                } else if errno != EAGAIN, errno != EINTR {
                    return fail(errno)
                }
            }
            if items[0].revents & Int16(POLLOUT) != 0, !pending.isEmpty {
                let count = pending.withUnsafeBytes { write(socket, $0.baseAddress, $0.count) }
                if count > 0 {
                    pending = pending.dropFirst(count)
                } else if errno != EAGAIN, errno != EINTR {
                    return fail(errno)
                }
            }
            if items[1].revents != 0 {
                let count = read(input, &buffer, buffer.count)
                if count > 0 {
                    pending = buffer[..<count]
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    isReading = false
                }
            }
        }
    }

    private static func fail(_ code: Int32) -> Int32 {
        IOSSystemBridge.writeError("tailscale: \(String(cString: strerror(code)))\n")
        return 1
    }
}

#endif
