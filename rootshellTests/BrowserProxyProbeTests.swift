import CFNetwork
import Foundation
import Network
import XCTest

nonisolated final class BrowserProxyProbeTests: XCTestCase {
    func testConnectionFailuresTriggerVerification() {
        let domain = kCFErrorDomainCFNetwork as String
        for code in [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut] {
            XCTAssertTrue(BrowserProxyProbe.shouldVerify(after: NSError(domain: NSURLErrorDomain, code: code)))
            XCTAssertTrue(BrowserProxyProbe.shouldVerify(after: NSError(domain: domain, code: code)))
        }
        for code: CFNetworkErrors in [.cfsocks5ErrorBadCredentials, .cfsocks5ErrorNoAcceptableMethod,
                                     .cfErrorHTTPProxyConnectionFailure, .cfErrorHTTPSProxyConnectionFailure] {
            XCTAssertTrue(BrowserProxyProbe.shouldVerify(after: NSError(domain: domain, code: Int(code.rawValue))))
        }
        XCTAssertFalse(BrowserProxyProbe.shouldVerify(after: URLError(.cancelled)))
        XCTAssertFalse(BrowserProxyProbe.shouldVerify(after: URLError(.serverCertificateUntrusted)))
        XCTAssertFalse(BrowserProxyProbe.shouldVerify(after: NSError(domain: "WebKitErrorDomain", code: 122)))
    }

    func testAcceptsOnlyTheBrowserProxyMethod() async throws {
        let healthy = try await probe(reply: [5, 2])
        XCTAssertTrue(healthy)
        let otherService = try await probe(reply: [5, 0])
        XCTAssertFalse(otherService)
    }

    func testStalledListenerTimesOut() async throws {
        let stalled = try await probe(reply: nil)
        XCTAssertFalse(stalled)
    }

    func testStoppedListenerFailsTheNextCheck() async throws {
        let listener = try makeListener()
        let ready = expectation(description: "Listening")
        let stopped = expectation(description: "Stopped")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
            if case .cancelled = state { stopped.fulfill() }
        }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: DispatchQueue(label: "BrowserProxyProbeTests"))
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        listener.cancel()
        await fulfillment(of: [stopped], timeout: 3)
        let start = ContinuousClock.now
        let responds = await BrowserProxyProbe.responds(port: Int(port.rawValue), timeout: 5)
        XCTAssertFalse(responds)
        XCTAssertLessThan(start.duration(to: .now), .seconds(2), "Refusal should not wait for the probe deadline")
    }

    private func makeListener() throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return try NWListener(using: parameters)
    }

    private func probe(reply: [UInt8]?) async throws -> Bool {
        let listener = try makeListener()
        defer { listener.cancel() }
        let ready = expectation(description: "Loopback listener ready")
        let finished = expectation(description: "Server finished handling the greeting")
        let queue = DispatchQueue(label: "BrowserProxyProbeTests")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 3, maximumLength: 3) { bytes, _, _, _ in
                XCTAssertEqual(bytes, Data([5, 1, 2]))
                if let reply {
                    connection.send(content: Data(reply), completion: .contentProcessed { _ in
                        connection.cancel()
                        finished.fulfill()
                    })
                } else {
                    // Leave the socket open until the client's deadline.
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, _, _ in
                        XCTAssertNil(data)
                        connection.cancel()
                        finished.fulfill()
                    }
                }
            }
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port)
        let result = await BrowserProxyProbe.responds(port: Int(port.rawValue), timeout: 0.5)
        await fulfillment(of: [finished], timeout: 1)
        return result
    }
}
