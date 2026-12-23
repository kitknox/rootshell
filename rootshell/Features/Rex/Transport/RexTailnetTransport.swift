//
//  RexTailnetTransport.swift
//  rootshell
//
//  Reaching a Rex server at its HTTPS address on a tailnet, which is what
//  the server's pairing QR code holds. The server knows the device by its
//  tailnet identity, so there is nothing to exchange: being on the tailnet
//  is the pairing. The system opens each connection (TLS and all), through
//  the in-app tailnet engine when that is what carries the host. The
//  WebSocket on it is the app's own: the system's calls back for a pong
//  whatever messages are still unread, and typing prediction needs to know
//  that the output ahead of one has been read.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

#if !CHINA_BUILD

import Foundation
import Network
import os

nonisolated struct RexTailnetTransport: RexTransport {
    /// `https://host[:port]`, nothing more.
    let base: URL
    let isRemote = true

    /// A block's first message is its whole screen and scrollback.
    private static let maxMessageBytes = 64 << 20

    private static func parameters(proxy: ProxyConfiguration?) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        // An HTTP/2 server would otherwise be free to pick that.
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if let proxy {
            let context = NWParameters.PrivacyContext(description: "rex-tailnet")
            context.proxyConfigurations = [proxy]
            parameters.setPrivacyContext(context)
        }
        return parameters
    }

    func openSocket(path: String, subprotocol: String) async throws -> any RexSocket {
        guard let components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let host = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else {
            throw RexError.malformed("tailnet address")
        }
        let port = UInt16(clamping: components.port ?? 443)
        // The in-app engine has no network interface: what it carries goes
        // through its local proxy. Anything else is the system's to route.
        var proxy: ProxyConfiguration?
        if await TailnetDialer.route(host) != nil {
            let info = try await TailnetGo.startProxy()
            guard let proxyPort = NWEndpoint.Port(rawValue: UInt16(clamping: info.port)) else {
                throw RexError.malformed("tailnet proxy")
            }
            let configuration = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: proxyPort))
            configuration.applyCredential(username: info.user, password: info.pass)
            proxy = configuration
        }
        let pipe = NWConnectionBytePipe(host: host, port: port, using: Self.parameters(proxy: proxy))
        let name = host.contains(":") ? "[\(host)]" : host
        let authority = port == 443 ? name : "\(name):\(port)"
        do {
            return try await withTaskCancellationHandler {
                try await withTimeout(seconds: 20) {
                    try await pipe.open()
                    return try await RexWebSocket.connect(
                        pipe: pipe, host: authority, path: path, subprotocol: subprotocol,
                        maxMessageBytes: Self.maxMessageBytes)
                }
            } onCancel: {
                Task { await pipe.close() }
            }
        } catch {
            await pipe.close()
            if case RexError.refused(let status, _) = error {
                throw RexError.refused(status: status, message: String(
                    localized: "The server refused this device (\(status)). Its owner decides which tailnet devices may connect.",
                    comment: "Rex tailnet connection refused"))
            }
            throw Self.readable(error)
        }
    }

    /// The network's own errors are codes; these are shown to the user.
    private static func readable(_ error: any Error) -> any Error {
        let message: String
        switch error {
        case NWError.dns:
            message = String(localized: "The server's address could not be found.", comment: "Rex tailnet connection failed")
        case NWError.tls:
            message = String(localized: "A secure connection to the server could not be made.", comment: "Rex tailnet connection failed")
        case NWError.posix(.ECONNREFUSED):
            message = String(localized: "The server is not accepting connections.", comment: "Rex tailnet connection failed")
        case is NWError:
            message = String(localized: "The server could not be reached.", comment: "Rex tailnet connection failed")
        case is TimeoutError:
            message = String(localized: "The server did not answer in time.", comment: "Rex tailnet connection failed")
        default:
            return error
        }
        return Unreachable(errorDescription: message)
    }

    private struct Unreachable: LocalizedError {
        let errorDescription: String?
    }
}

#endif
