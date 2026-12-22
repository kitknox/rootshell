import Foundation
import Darwin

/// Owns the read ends. Completion drains bytes already queued without waiting
/// for EOF from a native worker whose cleanup may still own a writer.
nonisolated final class IOSCommandOutputReader: @unchecked Sendable {
    // Darwin FIONREAD: _IOR('f', 127, int). Swift cannot import this macro.
    private static let bytesAvailable: UInt = 0x4004_667f
    private let lock = NSLock()
    private var finished = false

    func finish() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func drain(_ descriptors: [Int32], consume: (Int, Data) -> Void) {
        defer { for fd in descriptors { close(fd) } }
        var live = descriptors.map { fd in
            let flags = fcntl(fd, F_GETFL)
            return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
        }
        var remaining: [Int]?
        var buffer = [UInt8](repeating: 0, count: 16384)
        while live.contains(true) {
            if remaining == nil && isFinished {
                remaining = descriptors.enumerated().map { index, fd in
                    guard live[index] else { return 0 }
                    var queued: Int32 = 0
                    // Pipes support FIONREAD. Bound the fallback too, so even
                    // an unexpected descriptor cannot keep completion waiting.
                    return ioctl(fd, Self.bytesAvailable, &queued) == 0 ? max(0, Int(queued)) : 256 * 1024
                }
            }
            var didRead = false
            for index in descriptors.indices where live[index] {
                // Fair turns avoid an idle stdout or busy stderr starving the
                // other stream, cancellation, or the final queued-byte snapshot.
                for _ in 0..<16 {
                    let count = min(buffer.count, remaining?[index] ?? buffer.count)
                    if count == 0 { live[index] = false; break }
                    let bytes = read(descriptors[index], &buffer, count)
                    if bytes > 0 {
                        didRead = true
                        if remaining != nil { remaining![index] -= bytes }
                        consume(index, Data(buffer.prefix(bytes)))
                    } else if bytes == 0 {
                        live[index] = false
                        break
                    } else if errno == EINTR {
                        continue
                    } else {
                        if remaining != nil || (errno != EAGAIN && errno != EWOULDBLOCK) {
                            live[index] = false
                        }
                        break
                    }
                }
            }
            if !didRead && remaining == nil && live.contains(true) {
                var events = descriptors.enumerated().map { index, fd in
                    pollfd(fd: live[index] ? fd : -1, events: Int16(POLLIN), revents: 0)
                }
                _ = poll(&events, nfds_t(events.count), 20)
            }
        }
    }
}
