import Foundation
import Darwin

/// Ordered input for one command. Pipe backpressure never parks the main actor.
nonisolated final class ScriptInputWriter: @unchecked Sendable {
    private nonisolated final class State: @unchecked Sendable {
        let lock = UnfairLock()
        var generation: UInt64 = 0
        var accepting = true
        var cancelled = false
        // Accessed only by the serial queue after initialization.
        var fd: Int32

        init(fd: Int32) { self.fd = fd }
        deinit { if fd >= 0 { close(fd) } }

        func isCurrent(_ ticket: UInt64) -> Bool {
            lock.withLock { !cancelled && generation == ticket }
        }

        func closeDescriptor() {
            if fd >= 0 { close(fd); fd = -1 }
        }

        func stop() {
            lock.withLock {
                cancelled = true
                accepting = false
                generation &+= 1
            }
        }

        func write(_ data: Data, ticket: UInt64) -> Bool {
            data.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return true }
                var offset = 0
                while offset < bytes.count {
                    guard isCurrent(ticket) else { return true }
                    let count = Darwin.write(fd, base.advanced(by: offset), min(65536, bytes.count - offset))
                    if count > 0 { offset += count; continue }
                    if count < 0 && errno == EINTR { continue }
                    guard count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) else { return false }
                    var ready = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let result = poll(&ready, 1, 25)
                    if result < 0 && errno != EINTR { return false }
                    if ready.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return false }
                }
                return true
            }
        }
    }

    private let state: State
    private let queue = DispatchQueue(label: "com.rootshell.script.stdin", qos: .userInitiated)

    init?(copying descriptor: Int32) {
        let fd = dup(descriptor)
        guard fd >= 0 else { return nil }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0 else {
            close(fd)
            return nil
        }
        state = State(fd: fd)
    }

    deinit { cancel() }

    func enqueue(_ data: Data, eof: Bool = false) {
        state.lock.withLock {
            guard state.accepting && !state.cancelled else { return }
            let ticket = state.generation
            if eof { state.accepting = false }
            scheduleWrite(data, ticket: ticket, eof: eof)
        }
    }

    /// Replace pending paste with Ctrl-C, retrying it through backpressure.
    /// Later interactive keys stay ordered after the interrupt.
    @discardableResult
    func interrupt() -> Bool {
        state.lock.withLock {
            guard state.accepting && !state.cancelled else { return false }
            state.generation &+= 1
            scheduleWrite(Data([0x03]), ticket: state.generation, eof: false)
            return true
        }
    }

    // Called with state.lock held so submissions retain keyboard event order.
    private func scheduleWrite(_ data: Data, ticket: UInt64, eof: Bool) {
        queue.async { [state] in
            if !state.write(data, ticket: ticket) {
                state.stop()
                state.closeDescriptor()
            }
            if eof { state.closeDescriptor() }
        }
    }

    /// Stop without waiting for a reader or for a native worker's cleanup.
    func cancel() {
        state.stop()
        queue.async { [state] in state.closeDescriptor() }
    }
}
