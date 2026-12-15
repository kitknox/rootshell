#if !CHINA_BUILD
import Darwin
import Foundation

nonisolated struct TailnetProxyListener: Decodable, Sendable, Equatable {
    let port: Int
    let user: String
    let pass: String

    var environment: [String: String] {
        [
            "ALL_PROXY": "socks5h://\(user):\(pass)@127.0.0.1:\(port)",
            "NO_PROXY": "localhost,127.0.0.1,::1",
        ]
    }

    /// Go can return its cached listener until Accept reports the socket loss.
    /// Check the same address curl will dial, without sending any credentials.
    static func ensureRunning(start: () throws -> Self, stop: () -> Void) throws -> Self {
        let listener = try start()
        do {
            try listener.checkConnection()
            return listener
        } catch POSIXError.ECONNREFUSED, POSIXError.ETIMEDOUT, POSIXError.ECONNRESET, POSIXError.ECONNABORTED {
            stop()
            let replacement = try start()
            try replacement.checkConnection()
            return replacement
        }
    }

    private func checkConnection() throws {
        do {
            try connectOnce()
        } catch POSIXError.EINTR {
            // The interrupted connect may still be pending. Use a new socket.
            try connectOnce()
        }
    }

    private func connectOnce() throws {
        guard let port = UInt16(exactly: port), port != 0 else { throw POSIXError(.EINVAL) }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(fd) }

        var timeout: Int32 = 1
        guard setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &timeout,
                         socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

/// Part of the thread-safe routing snapshot. A check that began before
/// suspension cannot mark the listener healthy for the next foreground.
nonisolated struct TailnetShellProxy: Sendable {
    var enabled = false {
        didSet {
            if oldValue && !enabled {
                environment = nil
                invalidate()
            }
        }
    }
    private(set) var environment: [String: String]?
    private(set) var generation: UInt64 = 0
    private var verifiedAt: ContinuousClock.Instant?

    mutating func invalidate() {
        generation &+= 1
        verifiedAt = nil
    }

    func needsCheck(at now: ContinuousClock.Instant = .now) -> Bool {
        guard enabled else { return false }
        guard let verifiedAt else { return true }
        // Bound the cost in scripts without relying solely on lifecycle events.
        return now - verifiedAt >= .seconds(5)
    }

    mutating func publish(_ listener: TailnetProxyListener, generation: UInt64,
                          at now: ContinuousClock.Instant = .now) {
        guard enabled, self.generation == generation else { return }
        environment = listener.environment
        verifiedAt = now
    }
}
#endif
