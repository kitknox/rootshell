//
//  ClipboardReadPolicy.swift
//  rootshell
//
//  Decides whether a program in a pane may read the clipboard (OSC 52 or
//  kitty clipboard protocol). User-initiated pastes are always allowed.
//

import Foundation

/// Where a clipboard read request comes from.
nonisolated enum ClipboardReadSource: Equatable, Sendable {
    /// An SSH-based session, keyed by its target (`user@host:port`), not a jump
    /// host, or a server reached directly, keyed by its endpoint and shown by `name`.
    case host(String, name: String? = nil)
    /// The local shell with no session the app can attribute. A program here
    /// may itself be talking to a remote machine, so approvals are never remembered.
    case local
    /// A session the app cannot attribute to a host (Kubernetes, consoles, ...).
    case unidentified

    /// The key approvals are stored under, when they can be remembered.
    var rememberKey: String? {
        if case .host(let key, _) = self { return key }
        return nil
    }
}

/// What kind of clipboard request Ghostty is asking to confirm.
nonisolated enum ClipboardReadRequestKind: Equatable, Sendable {
    /// The user pasted.
    case paste
    /// A program asked for the clipboard contents or its available types.
    case programRead
    /// Anything else; denied.
    case other
}

nonisolated enum ClipboardReadDecision: Equatable, Sendable {
    case allow
    case deny
    /// Ask the user. `canRemember` is false for sources without a stable key.
    case ask(canRemember: Bool)
}

/// The user's answer to the prompt.
nonisolated enum ClipboardReadChoice: Equatable, Sendable {
    case allowOnce
    case alwaysAllowThisHost
    case alwaysAllowAllHosts
    case deny
}

nonisolated struct ClipboardReadPolicy: Equatable, Sendable {
    var allowAllHosts: Bool
    var approvedHosts: Set<String>

    func decision(for kind: ClipboardReadRequestKind, from source: ClipboardReadSource) -> ClipboardReadDecision {
        switch kind {
        case .paste:
            return .allow
        case .other:
            return .deny
        case .programRead:
            if allowAllHosts { return .allow }
            if let key = source.rememberKey {
                return approvedHosts.contains(key) ? .allow : .ask(canRemember: true)
            }
            return .ask(canRemember: false)
        }
    }

    /// How long after a kitty paste event a pane's reads may belong to that paste.
    static let pasteEventWindow: TimeInterval = 30

    /// Whether to ask before the pasteboard is read, rather than leave it to
    /// Ghostty to ask about contents already read. Only programs' reads arrive
    /// during a tick; user pastes do not. A read that only lists types reveals no
    /// contents. A read soon after a kitty paste event may carry that paste's
    /// one-time password, which only Ghostty can check, so it decides.
    static func asksBeforeReading(
        duringTick: Bool, requestsContents: Bool, sincePasteEvent: TimeInterval?
    ) -> Bool {
        guard duringTick, requestsContents else { return false }
        guard let sincePasteEvent else { return true }
        return sincePasteEvent > pasteEventWindow
    }

    /// Applies a choice; returns whether the pending request is allowed.
    /// Remembering is ignored for sources without a stable key.
    mutating func apply(_ choice: ClipboardReadChoice, for source: ClipboardReadSource) -> Bool {
        switch choice {
        case .allowOnce:
            return true
        case .deny:
            return false
        case .alwaysAllowThisHost:
            if let key = source.rememberKey { approvedHosts.insert(key) }
            return true
        case .alwaysAllowAllHosts:
            guard source.rememberKey != nil else { return true }
            allowAllHosts = true
            return true
        }
    }
}
