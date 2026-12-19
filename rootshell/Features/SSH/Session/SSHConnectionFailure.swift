//
//  SSHConnectionFailure.swift
//  rootshell
//

import Foundation
import Network
import NIOCore
import NIOPosix

/// Guidance for a failed SSH startup. Never infer a credential failure from
/// server-provided text or include that text in the connection form.
enum SSHConnectionFailure: Equatable {
    case dns, refused, reset, timeout, authentication, hostKey, other
    case jumpAuthentication(host: String)

    init(_ error: Error) {
        switch error {
        case SSHJumpError.jumpConnectionFailed(_, let cause),
             SSHJumpError.targetConnectionFailed(_, let cause),
             SSHError.sshHandshakeFailed(let cause):
            self.init(cause)
        case SSHJumpError.authenticationFailed(let host, true):
            self = .jumpAuthentication(host: host)
        case SSHJumpError.authenticationFailed, SSHError.authenticationFailed:
            self = .authentication
        case SSHJumpError.hostKeyRejected, is HostKeyRejectedError:
            self = .hostKey
        case SSHError.connectionTimeout, SSHError.authenticationTimeout, ChannelError.connectTimeout:
            self = .timeout
        case SSHConnectionError.connectionFailed(_, _, _, let reason):
            self = reason
        case let failure as NIOConnectionError:
            // A failed AAAA lookup can coexist with a real IPv4 TCP attempt.
            if let attempt = failure.connectionErrors.first {
                self.init(attempt.error)
            } else if failure.dnsAError != nil || failure.dnsAAAAError != nil {
                self = .dns
            } else {
                self = .other
            }
        case NWError.dns:
            self = .dns
        case NWError.posix(let code):
            self.init(errno: code.rawValue)
        case let io as IOError:
            self.init(errno: io.errnoCode)
        case let posix as POSIXError:
            self.init(errno: posix.code.rawValue)
        default:
            self = .other
        }
    }

    private init(errno: Int32) {
        switch errno {
        case ECONNREFUSED: self = .refused
        case ECONNRESET: self = .reset
        case ETIMEDOUT: self = .timeout
        default: self = .other
        }
    }

    var title: String {
        switch self {
        case .dns: String(localized: "Hostname not found")
        case .refused: String(localized: "Connection refused")
        case .reset: String(localized: "Connection reset")
        case .timeout: String(localized: "Connection timed out")
        case .authentication: String(localized: "Authentication failed")
        case .jumpAuthentication: String(localized: "Jump host authentication failed")
        case .hostKey: String(localized: "Host key rejected")
        case .other: String(localized: "SSH connection failed")
        }
    }

    var guidance: String {
        switch self {
        case .dns: String(localized: "Check the hostname and your DNS or VPN settings.")
        case .refused, .reset: String(localized: "Check the port and make sure the SSH server is listening.")
        case .timeout: String(localized: "Check your network or VPN and make sure the server is reachable.")
        case .authentication: String(localized: "Check the username, password or SSH key for the destination.")
        case .jumpAuthentication(let host): String(localized: "Check the username, password or SSH key for \(host).")
        case .hostKey: String(localized: "Verify the host key fingerprint with the server administrator before retrying.")
        case .other: String(localized: "Check the connection settings and try again.")
        }
    }
}
