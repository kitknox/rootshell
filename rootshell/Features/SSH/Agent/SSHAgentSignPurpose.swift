//
//  SSHAgentSignPurpose.swift
//  rootshell
//
//  Decodes the data of a forwarded SSH_AGENTC_SIGN_REQUEST so the approval
//  sheet can say what is being signed (#828).
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import CryptoKit
import Foundation

/// What a forwarded sign request says it is for. Forwarded channels carry no
/// session-bind@openssh.com, so every decoded field is a claim by the remote.
nonisolated enum SSHAgentSignPurpose: Sendable, Equatable {
    /// SSH_MSG_USERAUTH_REQUEST for publickey. `hostKeyBlob` is set for
    /// publickey-hostbound-v00@openssh.com, which names the server's host key.
    case login(user: String, hostKeyBlob: Data?)
    /// An SSHSIG blob (OpenSSH PROTOCOL.sshsig): only the message is hashed.
    case sshsig(namespace: String, hashAlgorithm: String)
    /// A pam_ssh_agent_auth v1 request, also sent by pam_rssh with
    /// `challenge=pam_ssh_agent_auth`.
    case pam(SSHAgentPAMRequest)
    case unrecognized(byteCount: Int)

    static func decode(_ data: Data, signingKeyBlob: Data) -> SSHAgentSignPurpose {
        if let sshsig = decodeSSHSIG(data) { return sshsig }
        if let request = decodeUserAuth(data, signingKeyBlob: signingKeyBlob) { return request }
        return .unrecognized(byteCount: data.count)
    }

    private static let sshsigMagic = Data("SSHSIG".utf8)
    private static let pamRequestV1: UInt32 = 101

    private static func decodeSSHSIG(_ data: Data) -> SSHAgentSignPurpose? {
        guard data.starts(with: sshsigMagic) else { return nil }
        var reader = Reader(data.dropFirst(sshsigMagic.count))
        guard let namespace = reader.readText(),
              reader.readBytes() != nil, // reserved
              let hashAlgorithm = reader.readText(),
              reader.readBytes() != nil, // H(message)
              reader.isAtEnd,
              !namespace.isEmpty
        else { return nil }
        return .sshsig(namespace: namespace, hashAlgorithm: hashAlgorithm)
    }

    /// The layout OpenSSH's ssh-agent checks in parse_userauth_request, plus the
    /// pam_ssh_agent_auth variant whose session ID carries the request.
    private static func decodeUserAuth(_ data: Data, signingKeyBlob: Data) -> SSHAgentSignPurpose? {
        var reader = Reader(data)
        guard let sessionID = reader.readBytes(),
              let messageType = reader.readByte(),
              let user = reader.readText(),
              let service = reader.readText(),
              let method = reader.readText(),
              reader.readByte() == 1,
              reader.readText() != nil, // signature algorithm
              let keyBlob = reader.readBytes(),
              keyBlob == signingKeyBlob
        else { return nil }

        switch (messageType, service, method) {
        case (50, "ssh-connection", "publickey"):
            guard reader.isAtEnd else { return nil }
            return .login(user: user, hostKeyBlob: nil)
        case (50, "ssh-connection", "publickey-hostbound-v00@openssh.com"):
            guard let hostKey = reader.readBytes(), reader.isAtEnd else { return nil }
            return .login(user: user, hostKeyBlob: hostKey)
        case (50, "pam_ssh_agent_auth", "publickey"), (54, "pam_ssh_agent_auth", "publickey"):
            guard reader.isAtEnd, let request = decodePAMRequest(sessionID) else { return nil }
            return .pam(request)
        default:
            return nil
        }
    }

    private static func decodePAMRequest(_ sessionID: Data) -> SSHAgentPAMRequest? {
        var reader = Reader(sessionID)
        guard reader.readUInt32() == pamRequestV1,
              reader.readBytes() != nil, // cookie
              let user = reader.readText(),
              let requestingUser = reader.readText(),
              let service = reader.readText(),
              let workingDirectory = reader.readText(),
              let action = reader.readBytes(),
              let hostname = reader.readText(),
              let timestamp = reader.readUInt64(),
              reader.isAtEnd
        else { return nil }

        // An empty action means the command line was unavailable.
        var commandLine: [String]?
        if !action.isEmpty {
            var actionReader = Reader(action)
            guard let count = actionReader.readUInt32() else { return nil }
            var arguments: [String] = []
            for _ in 0..<count {
                guard let argument = actionReader.readText() else { return nil }
                arguments.append(argument)
            }
            guard actionReader.isAtEnd else { return nil }
            commandLine = arguments
        }

        return SSHAgentPAMRequest(
            user: user,
            requestingUser: requestingUser,
            service: service,
            workingDirectory: workingDirectory,
            commandLine: commandLine,
            hostname: hostname,
            timestamp: Date(timeIntervalSince1970: TimeInterval(min(timestamp, UInt64(Int64.max))))
        )
    }

    /// Minimal SSH wire reader. Strings decode as lossy UTF-8: remote text is shown, never trusted.
    private struct Reader {
        private var bytes: Data.SubSequence

        init(_ data: Data) {
            bytes = data[...]
        }

        var isAtEnd: Bool { bytes.isEmpty }

        mutating func readByte() -> UInt8? {
            guard let byte = bytes.first else { return nil }
            bytes = bytes.dropFirst()
            return byte
        }

        mutating func readUInt32() -> UInt32? {
            guard bytes.count >= 4 else { return nil }
            let value = bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            bytes = bytes.dropFirst(4)
            return value
        }

        mutating func readUInt64() -> UInt64? {
            guard bytes.count >= 8 else { return nil }
            let value = bytes.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            bytes = bytes.dropFirst(8)
            return value
        }

        mutating func readBytes() -> Data? {
            guard let length = readUInt32(), bytes.count >= Int(length) else { return nil }
            let value = Data(bytes.prefix(Int(length)))
            bytes = bytes.dropFirst(Int(length))
            return value
        }

        mutating func readText() -> String? {
            readBytes().map { String(decoding: $0, as: UTF8.self) }
        }
    }
}

nonisolated struct SSHAgentPAMRequest: Sendable, Equatable {
    /// PAM_USER: the account being authenticated.
    var user: String
    /// PAM_RUSER, or the user running the program (the sudo caller).
    var requestingUser: String
    var service: String
    var workingDirectory: String
    /// Nil when the remote couldn't read its command line.
    var commandLine: [String]?
    var hostname: String
    var timestamp: Date
}

// MARK: - Approval sheet text

nonisolated extension SSHAgentSignPurpose {
    /// Whether the text comes from the remote. Only the byte count of
    /// unrecognized data is our own observation.
    var isRemoteClaim: Bool {
        if case .unrecognized = self { return false }
        return true
    }

    /// Lines for the approval sheet. `hostName` maps a host key blob to a known host's name.
    func approvalLines(hostName: (Data) -> String?) -> [String] {
        switch self {
        case .login(let user, let hostKeyBlob):
            guard let hostKeyBlob else {
                return [String(localized: "Log in as “\(Self.display(user))”", comment: "SSH agent approval: the remote asks to sign an SSH login for this user")]
            }
            let host = hostName(hostKeyBlob).map { Self.display($0) } ?? Self.fingerprint(of: hostKeyBlob)
            return [String(localized: "Log in as “\(Self.display(user))” to \(host)", comment: "SSH agent approval: SSH login for a user to a host (known host name or host key fingerprint)")]

        case .sshsig(let namespace, _):
            return [String(localized: "Sign a message for namespace “\(Self.display(namespace))”", comment: "SSH agent approval: SSHSIG signature (ssh-keygen -Y sign, git commit signing) for a namespace")]

        case .pam(let request):
            let service = Self.display(request.service)
            var lines = [String(localized: "Authenticate to “\(service)”", comment: "SSH agent approval: PAM authentication (sudo, su, polkit) for a service")]
            let user = Self.display(request.user)
            let requestingUser = Self.display(request.requestingUser)
            if request.user == request.requestingUser || request.requestingUser.isEmpty {
                lines.append(String(localized: "User: \(user)", comment: "SSH agent approval: PAM user line"))
            } else {
                lines.append(String(localized: "User: \(user), requested by \(requestingUser)", comment: "SSH agent approval: PAM target user and the user who asked"))
            }
            if let commandLine = request.commandLine {
                let command = Self.display(Self.shellJoined(commandLine), limit: 300)
                lines.append(String(localized: "Command: \(command)", comment: "SSH agent approval: PAM command line"))
            }
            if !request.workingDirectory.isEmpty {
                lines.append(String(localized: "Directory: \(Self.display(request.workingDirectory))", comment: "SSH agent approval: PAM working directory"))
            }
            if !request.hostname.isEmpty {
                lines.append(String(localized: "Host: \(Self.display(request.hostname))", comment: "SSH agent approval: PAM hostname"))
            }
            let time = request.timestamp.formatted(date: .abbreviated, time: .standard)
            lines.append(String(localized: "Time: \(time)", comment: "SSH agent approval: PAM request time"))
            return lines

        case .unrecognized(let byteCount):
            return [String(localized: "Unrecognized data (\(byteCount) bytes)", comment: "SSH agent approval: the data to sign matches no known format")]
        }
    }

    /// Remote text with control, format and separator characters replaced, so it
    /// can't add lines to the sheet or reorder it with bidi overrides.
    static func display(_ text: String, limit: Int = 120) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator:
                scalars.append("\u{FFFD}")
            default:
                scalars.append(scalar)
            }
        }
        let cleaned = String(scalars)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }

    private static func shellJoined(_ arguments: [String]) -> String {
        arguments.map { argument in
            let plain = !argument.isEmpty && argument.allSatisfy { !$0.isWhitespace && !"'\"\\$`".contains($0) }
            return plain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    static func fingerprint(of blob: Data) -> String {
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }
}
