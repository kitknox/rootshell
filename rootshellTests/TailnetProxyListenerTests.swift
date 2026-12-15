#if !CHINA_BUILD
import Darwin
import XCTest

final class TailnetProxyListenerTests: XCTestCase {
    // A bound socket without a listener can refuse or time out on Darwin.
    private func endpoint(listening: Bool, token: String) throws -> TailnetProxyListener {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        addTeardownBlock { Darwin.close(fd) }
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        try withUnsafeMutablePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(fd, $0, size) == 0, getsockname(fd, $0, &size) == 0 else {
                    throw POSIXError(.EIO)
                }
            }
        }
        if listening { XCTAssertEqual(listen(fd, 4), 0) }
        return .init(port: Int(UInt16(bigEndian: address.sin_port)), user: token, pass: token)
    }

    func testFirstCommandReplacesCachedRefusedPortAndCredentials() throws {
        let stale = try endpoint(listening: false, token: "stale")
        let live = try endpoint(listening: true, token: "fresh")
        var stops = 0
        let proxy = try TailnetProxyListener.ensureRunning(start: { stops == 0 ? stale : live }, stop: { stops += 1 })
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(proxy.environment["ALL_PROXY"], "socks5h://fresh:fresh@127.0.0.1:\(live.port)")
        XCTAssertEqual(proxy.environment["NO_PROXY"], "localhost,127.0.0.1,::1")
    }

    func testHealthyListenerIsReused() throws {
        let live = try endpoint(listening: true, token: "live")
        let proxy = try TailnetProxyListener.ensureRunning(start: { live }, stop: { XCTFail("Stopped live listener") })
        XCTAssertEqual(proxy, live)
    }

    func testRefusedReplacementDoesNotLoop() throws {
        let stale = try endpoint(listening: false, token: "stale")
        var stops = 0
        XCTAssertThrowsError(try TailnetProxyListener.ensureRunning(start: { stale }, stop: { stops += 1 }))
        XCTAssertEqual(stops, 1)
    }

    func testInvalidPortDoesNotStopListener() {
        for port in [0, -1, 65536] {
            let invalid = TailnetProxyListener(port: port, user: "", pass: "")
            XCTAssertThrowsError(try TailnetProxyListener.ensureRunning(
                start: { invalid }, stop: { XCTFail("Invalid port caused a rebind") }
            )) { error in
                XCTAssertEqual((error as? POSIXError)?.code, .EINVAL)
            }
        }
    }

    func testCommandsReuseRecentCheckUntilExpiryOrSuspension() {
        let now = ContinuousClock.now
        var proxy = TailnetShellProxy()
        proxy.enabled = true
        XCTAssertTrue(proxy.needsCheck(at: now))
        let listener = TailnetProxyListener(port: 1234, user: "a", pass: "a")
        proxy.publish(listener, generation: proxy.generation, at: now)
        XCTAssertFalse(proxy.needsCheck(at: now + .seconds(4)))
        XCTAssertTrue(proxy.needsCheck(at: now + .seconds(5)))

        let beforeSuspension = proxy.generation
        proxy.invalidate()
        proxy.publish(listener, generation: beforeSuspension, at: now)
        XCTAssertTrue(proxy.needsCheck(at: now))
        XCTAssertEqual(proxy.environment, listener.environment)
    }

    func testSharedListenerReplacementAndDisableDuringCheck() {
        var proxy = TailnetShellProxy()
        proxy.enabled = true
        let first = TailnetProxyListener(port: 1234, user: "a", pass: "a")
        let replacement = TailnetProxyListener(port: 2345, user: "b", pass: "b")
        proxy.publish(first, generation: proxy.generation)
        proxy.invalidate()
        proxy.publish(replacement, generation: proxy.generation)
        XCTAssertEqual(proxy.environment, replacement.environment)
        let pending = proxy.generation
        proxy.enabled = false
        XCTAssertNil(proxy.environment)
        XCTAssertFalse(proxy.needsCheck())
        proxy.enabled = true
        proxy.publish(first, generation: pending)
        XCTAssertNil(proxy.environment)
        XCTAssertTrue(proxy.needsCheck())
    }
}
#endif
