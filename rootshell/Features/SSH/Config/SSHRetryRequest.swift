import Foundation

/// Stable retry context. Never fall back to the current tab if the pane closed.
struct SSHRetryRequest {
    let terminalID: UUID
    let sourceProfileID: UUID?
    let config: SSHConfig
    let failure: SSHConnectionFailure
    var didEditAutoStart = false
    var savedProfileConfig: SSHConfig?

    /// Keep the same terminal and restore-only settings for credential edits.
    /// A changed route must never inherit another connection's scrollback.
    func restorationConfig(for edited: SSHConfig) -> SSHConfig? {
        guard matchesRoute(edited) else { return nil }
        var restored = sameRouteConfig(for: edited)
        restored.initialDirectory = config.initialDirectory
        return restored
    }

    // The form omits the resume target. A replacement can fail again, so it
    // needs the same record of where its auto-start settings came from.
    private func sameRouteConfig(for edited: SSHConfig) -> SSHConfig {
        var retry = edited
        // Changing the picker abandons the detached session. Restore the
        // profile's session name and the command that resume had cleared.
        if didEditAutoStart, let savedProfileConfig {
            retry.multiplexerSessionName = savedProfileConfig.multiplexerSessionName
            retry.copyLaunchCommand(from: savedProfileConfig)
        }
        if !didEditAutoStart, edited.launchCommand == nil, matchesAutoStart(edited),
           edited.multiplexerSessionName == config.multiplexerSessionName {
            retry.muxResumeTarget = config.muxResumeTarget
        } else {
            retry.muxResumeTarget = nil
        }
        return retry
    }

    private func matchesRoute(_ edited: SSHConfig) -> Bool {
        // Account matching checks every jump host in order but accepts cached IP
        // aliases. A retry also requires the exact host the user entered.
        config.host == edited.host && config.reachesSameAccount(as: edited)
    }

    private func matchesAutoStart(_ edited: SSHConfig) -> Bool {
        !edited.rexAutoEnable && !edited.herdrCoreAutoEnable
            && edited.tmuxAutoEnable == config.tmuxAutoEnable && edited.tmuxAutoMode == config.tmuxAutoMode
            && edited.herdrAutoEnable == config.herdrAutoEnable && edited.herdrAutoMode == config.herdrAutoMode
            && edited.zmxAutoEnable == config.zmxAutoEnable
    }

    func replacement(for edited: SSHConfig) -> (config: SSHConfig, sourceProfileID: UUID?) {
        if matchesRoute(edited) { return (sameRouteConfig(for: edited), sourceProfileID) }
        var fresh = edited
        fresh.initialDirectory = nil
        fresh.muxResumeTarget = nil
        if let savedProfileConfig {
            // The form drops endpoint-specific overrides on a destination edit.
            // Use the new profile's startup settings, keeping live credentials.
            fresh.terminalType = savedProfileConfig.terminalType
            fresh.multiplexerSessionName = savedProfileConfig.multiplexerSessionName
            fresh.copyAutoStart(from: savedProfileConfig)
            // Resuming a detached session erased the command from the form.
            // Ordinary retries may instead carry a one-time command override.
            if config.muxResumeTarget != nil {
                fresh.copyLaunchCommand(from: savedProfileConfig)
            }
            return (fresh, sourceProfileID)
        }
        // resumingMultiplexer also populates the form's auto-start picker and
        // session name. Clearing only the name lets tmux recall the last session.
        if config.muxResumeTarget != nil,
           edited.multiplexerSessionName == nil || edited.multiplexerSessionName == config.multiplexerSessionName {
            fresh.multiplexerSessionName = nil
            if !didEditAutoStart, matchesAutoStart(edited) {
                fresh.tmuxAutoEnable = false
                fresh.herdrAutoEnable = false
                fresh.zmxAutoEnable = false
            }
        }
        return (fresh, nil)
    }
}

extension SSHConfig {
    mutating func copyLaunchCommand(from source: SSHConfig) {
        launchCommand = source.launchCommand
        launchCommandMode = source.launchCommandMode
    }

    /// The auto-start picker controls these mutually exclusive options as a unit.
    mutating func copyAutoStart(from source: SSHConfig) {
        tmuxAutoEnable = source.tmuxAutoEnable
        tmuxAutoMode = source.tmuxAutoMode
        herdrAutoEnable = source.herdrAutoEnable
        herdrAutoMode = source.herdrAutoMode
        zmxAutoEnable = source.zmxAutoEnable
        herdrCoreAutoEnable = source.herdrCoreAutoEnable
        rexAutoEnable = source.rexAutoEnable
        rexServerKind = source.rexServerKind
        rexSessionJoinMode = source.rexSessionJoinMode
    }
}
