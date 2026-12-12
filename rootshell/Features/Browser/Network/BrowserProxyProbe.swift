//
//  BrowserProxyProbe.swift
//  rootshell
//

import CFNetwork
import Foundation
import Network

nonisolated enum BrowserProxyProbe {
    private static let queue = DispatchQueue(label: "com.rootshell.browser.proxy-probe", qos: .userInitiated)

    static func shouldVerify(after error: Error) -> Bool {
        let error = error as NSError
        let isCFNetwork = error.domain == kCFErrorDomainCFNetwork as String
        guard isCFNetwork || error.domain == NSURLErrorDomain else { return false }
        switch error.code {
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut:
            return true
        default:
            guard isCFNetwork, let code = Int32(exactly: error.code) else { return false }
            switch CFNetworkErrors(rawValue: code) {
            case .cfsocksErrorUnknownClientVersion, .cfsocksErrorUnsupportedServerVersion,
                 .cfsocks5ErrorBadState, .cfsocks5ErrorBadResponseAddr, .cfsocks5ErrorBadCredentials,
                 .cfsocks5ErrorUnsupportedNegotiationMethod, .cfsocks5ErrorNoAcceptableMethod,
                 .cfErrorHTTPProxyConnectionFailure, .cfErrorHTTPSProxyConnectionFailure:
                return true
            default:
                return false
            }
        }
    }

    /// A suspended app can lose its listening socket before NIO observes a
    /// close. Require a real SOCKS5 method reply, not just a TCP handshake.
    /// Stop before sending credentials or asking for an upstream connection.
    static func responds(port: Int, timeout: TimeInterval = 1) async -> Bool {
        guard let rawPort = UInt16(exactly: port), rawPort != 0,
              let port = NWEndpoint.Port(rawValue: rawPort) else { return false }
        let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        return await withCheckedContinuation { continuation in
            // Cancellation also completes the pending receive, so there is
            // only one path that resumes the continuation.
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .waiting, .failed:
                    // A path change won't bring back our loopback listener.
                    connection?.cancel()
                default:
                    break
                }
            }
            connection.send(content: Data([5, 1, 2]), completion: .idempotent)
            connection.receive(minimumIncompleteLength: 2, maximumLength: 2) { data, _, _, error in
                connection.cancel()
                continuation.resume(returning: error == nil && data == Data([5, 2]))
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { [weak connection] in
                connection?.cancel()
            }
        }
    }
}
