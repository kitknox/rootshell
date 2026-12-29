//
//  ClipboardReadConsent.swift
//  rootshell
//
//  Asks the user before a program in a pane reads the clipboard through
//  OSC 52 or the kitty clipboard protocol. Ghostty runs with
//  `clipboard-read = ask`. `Ghostty.App.readClipboard` forwards each such read
//  here before touching the pasteboard, so the iOS paste prompt can only follow
//  the user's consent. `confirmReadClipboard` forwards any read it did not hold.
//

#if os(iOS) || os(visionOS)

import os
import UIKit

/// Holds a pane weakly so a pending read never keeps a closed pane alive.
nonisolated final class WeakTerminalViewBox: @unchecked Sendable {
    weak var view: Ghostty.TerminalView?
    init(_ view: Ghostty.TerminalView) { self.view = view }
}

/// A clipboard read Ghostty holds open until it is completed or denied.
nonisolated struct PendingClipboardRead: @unchecked Sendable {
    let surface: ghostty_surface_t
    let state: UnsafeMutableRawPointer
    let payload: Payload
    let view: WeakTerminalViewBox

    enum Payload {
        /// Nothing has been read; read these types once the user agrees.
        case unread(mimes: [String], list: Bool)
        /// Copies of what Ghostty lent for the duration of the confirm callback.
        case read(contents: [(mime: String, data: Data)], available: [String])
    }
}

extension ClipboardReadRequestKind {
    nonisolated init(_ request: ghostty_clipboard_request_e) {
        switch request {
        case GHOSTTY_CLIPBOARD_REQUEST_PASTE:
            self = .paste
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ, GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ,
             GHOSTTY_CLIPBOARD_REQUEST_LIST:
            self = .programRead
        default:
            self = .other
        }
    }
}

extension Ghostty.App {
    nonisolated static func copyClipboardContents(
        _ contents: UnsafePointer<ghostty_clipboard_content_s>?, count: Int
    ) -> [(mime: String, data: Data)] {
        guard let contents, count > 0 else { return [] }
        return (0..<count).map { i in
            let item = contents[i]
            return (String(cString: item.mime), Data(bytes: item.data, count: item.len))
        }
    }

    nonisolated static func copyCStrings(_ strings: UnsafePointer<UnsafePointer<CChar>>?, count: Int) -> [String] {
        guard let strings, count > 0 else { return [] }
        return (0..<count).map { String(cString: strings[$0]) }
    }
}

@MainActor
final class ClipboardReadConsent {
    static let shared = ClipboardReadConsent()

    /// Reads waiting on the prompt showing for a pane.
    private struct Waiting {
        weak var alert: UIAlertController?
        var reads: [PendingClipboardRead]
    }
    private var waiting: [ObjectIdentifier: Waiting] = [:]

    func handle(_ read: PendingClipboardRead) {
        guard let view = Self.liveView(for: read) else { return }
        let source = Self.source(for: view)
        switch Self.loadPolicy().decision(for: .programRead, from: source) {
        case .allow:
            Self.finish(read, allowed: true)
        case .deny:
            Self.finish(read, allowed: false)
        case .ask(let canRemember):
            let id = ObjectIdentifier(view)
            if let entry = waiting[id] {
                if entry.alert?.presentingViewController != nil {
                    waiting[id]?.reads.append(read)
                    return
                }
                // The prompt went away without an answer: refuse what it held.
                waiting[id] = nil
                entry.reads.forEach { Self.finish($0, allowed: false) }
            }
            // Fail closed when no prompt can be shown (another sheet or alert is up).
            guard let presenter = Self.presenter(for: view), presenter.presentedViewController == nil else {
                Ghostty.logger.info("Clipboard read denied: no prompt could be shown")
                Self.finish(read, allowed: false)
                return
            }
            let alert = prompt(for: source, canRemember: canRemember, id: id)
            waiting[id] = Waiting(alert: alert, reads: [read])
            presenter.present(alert, animated: true)
        }
    }

    private func prompt(for source: ClipboardReadSource, canRemember: Bool, id: ObjectIdentifier) -> UIAlertController {
        let message: String
        switch source {
        case .host(let key, let name):
            message = String(localized: "A program on \(name ?? key) is asking to read your clipboard.",
                             comment: "Clipboard read prompt; the argument is user@host:port or a server's name")
        case .local:
            message = String(localized: "A program in this local shell is asking to read your clipboard. It may be connected to another machine.",
                             comment: "Clipboard read prompt for the local shell")
        case .unidentified:
            message = String(localized: "A program in this session is asking to read your clipboard.",
                             comment: "Clipboard read prompt for a session without a known host")
        }
        let alert = UIAlertController(
            title: String(localized: "Allow Clipboard Access?", comment: "Clipboard read prompt title"),
            message: message,
            preferredStyle: .alert)
        let answer: (ClipboardReadChoice) -> (UIAlertAction) -> Void = { [weak self] choice in
            { _ in self?.resolve(id: id, source: source, choice: choice) }
        }
        alert.addAction(UIAlertAction(
            title: String(localized: "Allow Once", comment: "Clipboard read prompt button"),
            style: .default, handler: answer(.allowOnce)))
        if canRemember {
            alert.addAction(UIAlertAction(
                title: String(localized: "Always Allow This Host", comment: "Clipboard read prompt button"),
                style: .default, handler: answer(.alwaysAllowThisHost)))
            alert.addAction(UIAlertAction(
                title: String(localized: "Always Allow All Hosts", comment: "Clipboard read prompt button"),
                style: .default, handler: answer(.alwaysAllowAllHosts)))
        }
        alert.addAction(UIAlertAction(
            title: String(localized: "Don't Allow", comment: "Clipboard read prompt button"),
            style: .cancel, handler: answer(.deny)))
        return alert
    }

    private func resolve(id: ObjectIdentifier, source: ClipboardReadSource, choice: ClipboardReadChoice) {
        var policy = Self.loadPolicy()
        let allowed = policy.apply(choice, for: source)
        Self.savePolicy(policy)
        for read in waiting.removeValue(forKey: id)?.reads ?? [] {
            Self.finish(read, allowed: allowed)
        }
    }

    // MARK: - Helpers

    /// The pane, if it still owns the surface the request came from. A closed
    /// pane's surface (and the request state with it) may be gone.
    private static func liveView(for read: PendingClipboardRead) -> Ghostty.TerminalView? {
        guard let view = read.view.view, view.surface == read.surface else { return nil }
        return view
    }

    private static func finish(_ read: PendingClipboardRead, allowed: Bool) {
        guard liveView(for: read) != nil else { return }
        // Never hand over the pasteboard while backgrounded, as in readClipboard.
        guard allowed, !Ghostty.isAppBackgroundedAtomic else {
            ghostty_surface_deny_clipboard_request(read.surface, read.state)
            return
        }
        let result: Ghostty.App.PasteboardRead = switch read.payload {
        case .unread(let mimes, let list): Ghostty.App.readPasteboard(mimes: mimes, list: list)
        case .read(let contents, let available): .available(contents: contents, types: available)
        }
        guard let reply = result.approvedReply else {
            ghostty_surface_deny_clipboard_request(read.surface, read.state)
            return
        }
        Ghostty.App.completeClipboardRequest(
            read.surface, contents: reply.contents, available: reply.types,
            state: read.state, confirmed: true)
    }

    /// The session's destination: an SSH, tssh or mosh session launched from
    /// the local shell counts as its target host, as tab grouping does. A
    /// multiplexer pane's own config is always local, so it takes its gateway's.
    static func source(for view: Ghostty.TerminalView) -> ClipboardReadSource {
        // A machine added to a herdr core is not the gateway's host.
        if view.isHerdrCoreMachinePane { return .unidentified }
        if let rex = view.rexPaneBinding {
            // Nor is another host a Rex server placed the block on.
            guard rex.host == nil, let controller = RexController.controller(forGateway: rex.gatewayUUID) else {
                return .unidentified
            }
            if controller.gatewayTerminal == nil {
                let endpoint = controller.endpoint
                switch endpoint {
                case .localSocket: return .local
                // No pane in between, so the server itself is what is approved.
                case .paired, .tailnet: return .host(endpoint.storeKey, name: endpoint.displayName)
                case .gateway: return .unidentified
                }
            }
        }
        guard let owner = TerminalConnectionOwner.resolve(for: view) else { return .unidentified }
        var config = owner.connectionConfig
        if let provider = owner.session as? EmbeddedConnectionConfigProviding,
           let embedded = provider.activeEmbeddedConnectionConfig {
            config = embedded
        }
        if config.underlyingSSHConfig != nil { return .host(TerminalConnectionOwner.targetKey(for: config)) }
        if case .local = config { return .local }
        return .unidentified
    }

    static func loadPolicy() -> ClipboardReadPolicy {
        let store = SettingsStore.shared
        return ClipboardReadPolicy(
            allowAllHosts: store.value(Settings.Clipboard.programReadAllowAllHosts),
            approvedHosts: Set(store.value(Settings.Clipboard.programReadApprovedHosts)))
    }

    static func savePolicy(_ policy: ClipboardReadPolicy) {
        let store = SettingsStore.shared
        if store.value(Settings.Clipboard.programReadAllowAllHosts) != policy.allowAllHosts {
            store.set(Settings.Clipboard.programReadAllowAllHosts, policy.allowAllHosts)
        }
        let hosts = policy.approvedHosts.sorted()
        if store.value(Settings.Clipboard.programReadApprovedHosts) != hosts {
            store.set(Settings.Clipboard.programReadApprovedHosts, hosts)
        }
    }

    /// Clears every remembered approval.
    static func resetApprovals() {
        savePolicy(ClipboardReadPolicy(allowAllHosts: false, approvedHosts: []))
    }

    private static func presenter(for view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return view.window?.rootViewController
    }
}

#endif
