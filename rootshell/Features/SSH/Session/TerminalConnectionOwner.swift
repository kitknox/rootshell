//
//  TerminalConnectionOwner.swift
//  rootshell
//

import Foundation

/// Which pane holds the connection a pane's shell actually runs on.
@MainActor
enum TerminalConnectionOwner {
    /// A tmux -CC or herdr pane rides its gateway's session; every other pane
    /// owns its own. nil when the gateway is gone.
    static func resolve(for terminal: Ghostty.TerminalView) -> Ghostty.TerminalView? {
        if let herdr = terminal.herdrPaneBinding {
            // A herdr pane's surface is local; its host is the gateway's.
            return HerdrController.controller(forGateway: herdr.gatewayUUID)?.gateway
        }
        if let core = terminal.herdrCorePaneBinding {
            return HerdrCoreController.controller(forGateway: core.gatewayUUID)?.gateway
        }
        // A Rex block carried by a terminal's connection is on that
        // terminal's host. Reached any other way, it has no such pane.
        if let rex = terminal.rexPaneBinding,
           let gateway = RexController.controller(forGateway: rex.gatewayUUID)?.gatewayTerminal {
            return gateway
        }
        guard let binding = terminal.tmuxPaneBinding else { return terminal }
        for model in TmuxWindowRegistry.allTabsModels() {
            for tab in model.tabs {
                for candidate in tab.splitTree.terminalLeaves where candidate.uuid == binding.parentUUID {
                    return candidate
                }
            }
        }
        return nil
    }

    /// `user@host:port` for a remote owner, `local` otherwise.
    static func targetKey(for owner: Ghostty.TerminalView) -> String {
        targetKey(for: owner.connectionConfig)
    }

    static func targetKey(for config: ConnectionConfig) -> String {
        guard let ssh = config.underlyingSSHConfig else { return TerminalTargetKey.local }
        return TerminalTargetKey.remote(username: ssh.username, host: ssh.host, port: ssh.port)
    }
}
