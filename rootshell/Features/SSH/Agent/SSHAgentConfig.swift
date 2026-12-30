//
//  SSHAgentConfig.swift
//  rootshell
//
//  Configuration for SSH agent forwarding per connection
//
//  Copyright (c) 2025 Kit Knox / Rootshell LLC
//

import Foundation

/// Which keys a forwarded SSH or GPG agent exposes to the remote.
nonisolated enum ForwardedKeySelection: Hashable, Sendable {
    case all
    /// Only these keys. An empty set exposes nothing.
    case only(Set<UUID>)

    var isAll: Bool { self == .all }

    /// The explicitly picked keys; empty for `.all`.
    var selectedIDs: Set<UUID> {
        switch self {
        case .all: return []
        case .only(let ids): return ids
        }
    }

    func allows(_ id: UUID) -> Bool {
        switch self {
        case .all: return true
        case .only(let ids): return ids.contains(id)
        }
    }
}

/// Stored as a plain ID list where empty means "all", the format older builds
/// read. "None" is written as an ID no key has, so they expose nothing either.
nonisolated extension ForwardedKeySelection: Codable {
    private static let noKeysID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    init(from decoder: Decoder) throws {
        let ids = try decoder.singleValueContainer().decode(Set<UUID>.self)
        self = ids.isEmpty ? .all : .only(ids.subtracting([Self.noKeysID]))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .all: try container.encode(Set<UUID>())
        case .only(let ids): try container.encode(ids.isEmpty ? [Self.noKeysID] : ids)
        }
    }
}

/// Configuration for SSH agent forwarding on a specific connection
nonisolated struct SSHAgentConfig: Codable, Hashable, Sendable {
    /// Approval mode for agent forwarding requests
    nonisolated enum ApprovalMode: String, Codable, CaseIterable, Sendable {
        /// Automatically approve all forwarding requests
        case autoApprove = "auto"
        /// Approve all requests for this session (until disconnection)
        case sessionApprove = "session"
        /// Prompt for each individual request
        case perRequest = "prompt"

        var displayName: String {
            switch self {
            case .autoApprove: return String(localized: "Auto-approve", comment: "SSH agent approval: auto-approve")
            case .sessionApprove: return String(localized: "Session", comment: "SSH agent approval: session")
            case .perRequest: return String(localized: "Ask each time", comment: "SSH agent approval: ask each time")
            }
        }

        var description: String {
            switch self {
            case .autoApprove:
                return String(localized: "Automatically approve all signing requests", comment: "SSH agent approval description: auto-approve")
            case .sessionApprove:
                return String(localized: "Approve requests until disconnection", comment: "SSH agent approval description: session")
            case .perRequest:
                return String(localized: "Prompt for approval on each request", comment: "SSH agent approval description: per request")
            }
        }
    }

    /// Whether agent forwarding is enabled for this connection
    var enabled: Bool

    /// The approval mode for signing requests
    var approvalMode: ApprovalMode

    /// Keys the remote may list and sign with
    var forwardedKeys: ForwardedKeySelection

    private enum CodingKeys: String, CodingKey {
        case enabled, approvalMode
        case forwardedKeys = "forwardedKeyIDs"
    }

    /// Default configuration with agent forwarding disabled
    static let disabled = SSHAgentConfig(
        enabled: false,
        approvalMode: .perRequest,
        forwardedKeys: .all
    )

    /// Create a configuration with all available keys forwarded
    static func withAllKeys(mode: ApprovalMode) -> SSHAgentConfig {
        SSHAgentConfig(
            enabled: true,
            approvalMode: mode,
            forwardedKeys: .all
        )
    }
}

/// Represents a pending agent signing request awaiting user approval
struct SSHAgentApprovalRequest: Identifiable, Sendable {
    let id = UUID()

    /// The name of the key being requested for signing
    let keyName: String

    /// The fingerprint of the key
    let fingerprint: String

    /// The remote host making the request
    let remoteHost: String?

    /// Human-readable session name (e.g., "user@host via jumphost")
    let sessionName: String

    /// What the remote says the signature is for.
    let purpose: SSHAgentSignPurpose

    /// Completion handler to call with the result
    let completion: @Sendable (Bool) -> Void

    /// Time the request was created (for timeout display)
    let timestamp = Date()
}
