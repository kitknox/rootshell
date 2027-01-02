//
//  MainView+ConnectionSheet.swift
//  rootshell
//
//  Connection sheet content and per-protocol connect dispatch for MainView.
//  Extracted from MainView.swift for build parallelization.
//

import SwiftUI
import Combine
import GhosttyKit
import os
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

extension MainView {

    // MARK: - Connection Sheet Content
    
    /// iPhone variant: no onClose (shows "Cancel", uses dismiss()), initialTab for starting tab
    @ViewBuilder
    var connectionSheetContentForPhone: some View {
        SSHConnectionView(
            initialConfig: sshRetryRequest?.config ?? reconnectConfig,
            retryFailure: sshRetryRequest?.failure,
            retryProfile: retryProfile,
            onRetryAutoStartEdit: { sshRetryRequest?.didEditAutoStart = true },
            initialBrowseSelection: pendingBrowseSelection,
            onConnect: { (config: SSHConfig?, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleSSHOrLocalConnection(config: config, splitOption: splitOption)
            },
            onMoshConnect: { (moshConfig: MoshConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleMoshConnection(config: moshConfig, splitOption: splitOption)
            },
            onTrzszConnect: { (trzszConfig: TrzszConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleTrzszConnection(config: trzszConfig, splitOption: splitOption)
            },
            onVNCConnect: { (vncConfig: VNCConnectionConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleVNCConnection(config: vncConfig, splitOption: splitOption)
            },
            onKVMConnect: { (kvmConfig: KVMConnectionConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleKVMConnection(config: kvmConfig, splitOption: splitOption)
            },
            onRexConnect: { endpoint in
                pendingBrowseSelection = nil
                connectRex(endpoint: endpoint)
            },
            onKubernetesConnect: { (k8sConfig: KubernetesNodeShellConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleKubernetesConnection(config: k8sConfig, splitOption: splitOption)
            },
            onConsoleConnect: { (consoleConfig: ConsoleConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleConsoleConnection(config: consoleConfig, splitOption: splitOption)
            },
            onEC2ConsoleConnect: { (ec2Config: EC2ConsoleConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil
                handleEC2ConsoleConnection(config: ec2Config, splitOption: splitOption)
            },
            onProfileConnect: { profile, splitOption in
                showConnectionSidebar = false
                connectToProfile(profile, splitOption: splitOption)
            },
            allowsNewWindow: allowsNewConnectionWindow,
            onFileManagerOpen: { endpoint, presentation in
                openFileManagerFromConnectionView(endpoint, presentation: presentation)
            },
            preventDismissal: terminals.isEmpty && tabBarHidden,
            initialTab: connectionSidebarInitialTab,
            sectionRequest: connectionSectionRequest
        )
        .id(sshRetryRequest?.terminalID)
    }

    /// iPad/Catalyst/visionOS variant: onClose set (shows "Done"), initialTab for starting tab
    @ViewBuilder
    var connectionSheetContent: some View {
        SSHConnectionView(
            initialConfig: sshRetryRequest?.config ?? reconnectConfig,
            retryFailure: sshRetryRequest?.failure,
            retryProfile: retryProfile,
            onRetryAutoStartEdit: { sshRetryRequest?.didEditAutoStart = true },
            initialBrowseSelection: pendingBrowseSelection,
            onConnect: { (config: SSHConfig?, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleSSHOrLocalConnection(config: config, splitOption: splitOption)
            },
            onMoshConnect: { (moshConfig: MoshConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleMoshConnection(config: moshConfig, splitOption: splitOption)
            },
            onTrzszConnect: { (trzszConfig: TrzszConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleTrzszConnection(config: trzszConfig, splitOption: splitOption)
            },
            onVNCConnect: { (vncConfig: VNCConnectionConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleVNCConnection(config: vncConfig, splitOption: splitOption)
            },
            onKVMConnect: { (kvmConfig: KVMConnectionConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleKVMConnection(config: kvmConfig, splitOption: splitOption)
            },
            onRexConnect: { endpoint in
                pendingBrowseSelection = nil
                connectRex(endpoint: endpoint)
            },
            onKubernetesConnect: { (k8sConfig: KubernetesNodeShellConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleKubernetesConnection(config: k8sConfig, splitOption: splitOption)
            },
            onConsoleConnect: { (consoleConfig: ConsoleConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleConsoleConnection(config: consoleConfig, splitOption: splitOption)
            },
            onEC2ConsoleConnect: { (ec2Config: EC2ConsoleConfig, splitOption: SSHConnectionView.SplitOption) in
                pendingBrowseSelection = nil  // Clear after use
                handleEC2ConsoleConnection(config: ec2Config, splitOption: splitOption)
            },
            onProfileConnect: { profile, splitOption in
                showConnectionSidebar = false
                connectToProfile(profile, splitOption: splitOption)
            },
            allowsNewWindow: allowsNewConnectionWindow,
            onFileManagerOpen: { endpoint, presentation in
                openFileManagerFromConnectionView(endpoint, presentation: presentation)
            },
            preventDismissal: terminals.isEmpty && tabBarHidden,
            onClose: { showConnectionSidebar = false },
            initialTab: connectionSidebarInitialTab,
            sectionRequest: connectionSectionRequest
        )
        .id(sshRetryRequest?.terminalID)
    }

    private var allowsNewConnectionWindow: Bool {
        // Duo advertises multiple scenes even when the front display rejects activation.
        !terminals.isEmpty && !duoLayout.isFrontDisplay && UIApplication.shared.supportsMultipleScenes
    }

    /// iPhone and visionOS present the connection view as a sheet; iPad and Mac as a side panel.
    var connectionViewIsSheet: Bool {
#if os(visionOS)
        true
#else
        isPhone
#endif
    }

    /// Opens after the connection view closes so the terminal's focus restore can't win:
    /// the panel flushes from the close handler, a sheet from its onDismiss.
    private func openFileManagerFromConnectionView(_ endpoint: FileEndpoint, presentation: PanelPresentation?) {
        pendingFileManagerOpen = (endpoint, presentation)
        showConnectionSidebar = false
    }

    func flushPendingFileManagerOpen() {
        guard let pending = pendingFileManagerOpen else { return }
        pendingFileManagerOpen = nil
        openFileManager(at: pending.endpoint, presentation: pending.presentation)
    }
    
    /// Resolve live attachments before requesting a scene so it won't be left empty.
    func openConnectionWindow(_ config: ConnectionConfig, sourceProfileID: UUID? = nil,
                              password: RemoteScreenPasswordHandoff? = nil) {
        if let ssh = config.underlyingSSHConfig, focusLiveMuxAttachmentIfPresent(for: ssh) { return }
        AppIntentCoordinator.shared.depositForNewWindow(
            .openConnection(config, sourceProfileID: sourceProfileID, password: password))
    }

    private var retryProfile: SSHRetryProfileUpdate? {
        guard let request = sshRetryRequest, let id = request.sourceProfileID else { return nil }
        return SSHRetryProfileUpdate(profileID: id, original: request.config,
                                     didEditAutoStart: request.didEditAutoStart, lookup: { profileID in
            guard sshRetryRequest?.terminalID == request.terminalID,
                  request.target(in: terminals) != nil, ghosttyApp.app != nil else { return nil }
            return ConnectionProfileManager.shared.profile(for: profileID)
        }) { editedProfile in
            try ConnectionProfileManager.shared.updateProfile(editedProfile)
        } didSave: { saved, edits in
            sshRetryRequest?.savedProfileConfig = saved
            DeviceKeyOverrideManager.shared.reconcile(edits, forProfile: id)
        }
    }

    private func handleSSHOrLocalConnection(config: SSHConfig?, splitOption: SSHConnectionView.SplitOption) {
        if let config = config {
            // SSH connection
            if let request = sshRetryRequest {
                // Resolve the failing pane, never the current selection/index.
                reconnectTerminal(for: request, with: config)
            } else {
                handleSSHConnection(config: config, splitOption: splitOption)
            }
        } else {
            // Local shell
            if splitOption == .newWindow {
                AppIntentCoordinator.shared.depositForNewWindow(.openLocalShell(directory: nil, command: nil))
            } else if let placement = splitOption.panePlacement {
                createLocalShellConnectionPane(placement: placement)
            } else {
                createLocalShellTab()
            }
        }
        // Clear reconnection state
        sshRetryRequest = nil
        reconnectConfig = nil
    }

    private func handleSSHConnection(config: SSHConfig, splitOption: ConnectionPlacement, sourceProfileID: UUID? = nil) {
        if splitOption == .newWindow {
            openConnectionWindow(.ssh(config), sourceProfileID: sourceProfileID)
        } else if let placement = splitOption.panePlacement {
            createSSHConnectionPane(with: config, placement: placement, sourceProfileID: sourceProfileID)
        } else {
            createSSHTab(with: config, sourceProfileID: sourceProfileID)
        }
    }

    private func handleMoshConnection(config: MoshConfig, splitOption: ConnectionPlacement, sourceProfileID: UUID? = nil) {
        if splitOption == .newWindow {
            openConnectionWindow(.mosh(config), sourceProfileID: sourceProfileID)
        } else if let placement = splitOption.panePlacement {
            createMoshConnectionPane(with: config, placement: placement, sourceProfileID: sourceProfileID)
        } else {
            createMoshTab(with: config, sourceProfileID: sourceProfileID)
        }
    }

    private func handleTrzszConnection(config: TrzszConfig, splitOption: ConnectionPlacement, sourceProfileID: UUID? = nil) {
        if splitOption == .newWindow {
            openConnectionWindow(.trzsz(config), sourceProfileID: sourceProfileID)
        } else if let placement = splitOption.panePlacement {
            createTrzszConnectionPane(with: config, placement: placement, sourceProfileID: sourceProfileID)
        } else {
            createTrzszTab(with: config, sourceProfileID: sourceProfileID)
        }
    }

    /// Route a Screen Sharing connect to the VNC pane creators. A password
    /// the connect form typed for this route is claimed here and travels
    /// with this attempt, through the transport warning, to its own pane.
    private func handleVNCConnection(
        config: VNCConnectionConfig,
        splitOption: SSHConnectionView.SplitOption,
        sourceProfileID: UUID? = nil,
        passwordHandoff: RemoteScreenPasswordHandoff? = nil
    ) {
        let handoff = passwordHandoff
            ?? VNCPasswordManager.shared.takeEphemeralPassword(for: config.passwordKey)
        if config.quality == .adaptive, config.usesUnreliableHighPerformancePath {
            alerts.handleVNCHighPerformanceTransportWarning(
                MainAlertController.PendingVNCHighPerformanceConnection(
                    config: config,
                    splitOption: splitOption,
                    sourceProfileID: sourceProfileID,
                    passwordHandoff: handoff
                )
            )
            return
        }

        performVNCConnection(
            config: config,
            splitOption: splitOption,
            sourceProfileID: sourceProfileID,
            passwordHandoff: handoff
        )
    }

    /// Create a Screen Sharing pane after any user-initiated transport
    /// warning has been resolved. Window restoration deliberately calls the
    /// lower-level pane factory directly and therefore remains non-blocking.
    func performVNCConnection(
        config: VNCConnectionConfig,
        splitOption: SSHConnectionView.SplitOption,
        sourceProfileID: UUID? = nil,
        passwordHandoff: RemoteScreenPasswordHandoff? = nil
    ) {
        if splitOption == .newWindow {
            openConnectionWindow(.vnc(config), sourceProfileID: sourceProfileID, password: passwordHandoff)
        } else if let placement = splitOption.panePlacement {
            createVNCConnectionPane(
                with: config, placement: placement, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
        } else {
            createVNCTab(with: config, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
        }
    }

    private func handleKubernetesConnection(config: KubernetesNodeShellConfig, splitOption: SSHConnectionView.SplitOption) {
        if splitOption == .newWindow {
            openConnectionWindow(.kubernetes(config))
        } else if let placement = splitOption.panePlacement {
            createKubernetesNodeShellConnectionPane(with: config, placement: placement)
        } else {
            createKubernetesNodeShellTab(with: config)
        }
    }
    
    private func handleConsoleConnection(config: ConsoleConfig, splitOption: SSHConnectionView.SplitOption) {
        if splitOption == .newWindow {
            openConnectionWindow(.console(config))
        } else if let placement = splitOption.panePlacement {
            createConsoleConnectionPane(with: config, placement: placement)
        } else {
            createConsoleTab(with: config)
        }
    }
    
    private func handleEC2ConsoleConnection(config: EC2ConsoleConfig, splitOption: SSHConnectionView.SplitOption) {
        if splitOption == .newWindow {
            openConnectionWindow(.ec2Console(config))
        } else if let placement = splitOption.panePlacement {
            createEC2ConsoleConnectionPane(with: config, placement: placement)
        } else {
            createEC2ConsoleTab(with: config)
        }
    }

    func connectToProfile(_ profile: ConnectionProfile, splitOption: SSHConnectionView.SplitOption) {
        guard !profile.isDeleted, profile.isAvailableOnCurrentPlatform else {
            alerts.showProfileUnavailableAlert = true
            alerts.enqueue(.profileUnavailable)
            return
        }
        if splitOption == .newWindow, profile.connectionProtocol == .local {
            AppIntentCoordinator.shared.depositForNewWindow(.openProfile(
                ProfileIntentRequest(profileID: profile.id, launchCommandOverride: nil)))
            return
        }
        if profile.connectionProtocol == .local {
            ConnectionProfileManager.shared.recordUsage(id: profile.id)
            createLocalProfile(profile, splitOption: splitOption)
            return
        }
        // Record usage
        ConnectionProfileManager.shared.recordUsage(id: profile.id)

        // Screen Sharing profiles route to the VNC pane path — their
        // sshConfig is a display-only placeholder, never connectable.
        if profile.connectionProtocol == .vnc {
            connectToVNCProfile(profile, splitOption: splitOption)
            return
        }
        if profile.connectionProtocol == .kvm {
            connectToKVMProfile(profile, splitOption: splitOption)
            return
        }
        if profile.connectionProtocol == .browser {
            connectToBrowserProfile(profile, splitOption: splitOption)
            return
        }

        var config = profile.sshConfig
        let connectionProtocol = profile.connectionProtocol

        // Resume-or-focus: opening a mux auto-start profile while already
        // attached to that host/session focuses the live UI instead of a
        // second client (especially important for zmx — one PTY per name).
        if focusLiveMuxAttachmentIfPresent(for: config) {
            return
        }

        let transportMode = profile.trzszTransportMode
        let profileMTU = profile.trzszMTU
        let profilePortMin = profile.trzszPortMin
        let profilePortMax = profile.trzszPortMax
        let profileServerPath = profile.trzszServerPath

        // Pre-flight key resolution for synced profiles
        let resolution = ConnectionKeyResolver.resolve(config: config, profileID: profile.id)
        switch resolution {
        case .resolved(let resolvedConfig):
            config = resolvedConfig
        case .unresolved(let partialConfig, let unresolvedKeys):
            // Show key resolution sheet
            keyResolutionConfig = partialConfig
            keyResolutionUnresolvedKeys = unresolvedKeys
            keyResolutionProfileID = profile.id
            keyResolutionConnectionIdentity = nil
            keyResolutionProtocol = connectionProtocol
            keyResolutionTransportMode = transportMode
            keyResolutionTrzszMTU = profileMTU
            keyResolutionTrzszPortMin = profilePortMin
            keyResolutionTrzszPortMax = profilePortMax
            keyResolutionTrzszServerPath = profileServerPath
            keyResolutionSplitOption = splitOption
            showKeyResolutionSheet = true
            return
        }

        // Check auth method
        switch config.authMethod {
        case .savedPassword:
            // Has saved password - load and connect directly
            Task { @MainActor in
                do {
                    let resolvedConfig = try await config.resolvedConfig()
                    connectWithConfig(resolvedConfig, connectionProtocol: connectionProtocol, splitOption: splitOption, trzszTransportMode: transportMode, trzszMTU: profileMTU, trzszPortMin: profilePortMin, trzszPortMax: profilePortMax, trzszServerPath: profileServerPath, sourceProfileID: profile.id)
                } catch SSHPasswordManager.PasswordError.authenticationCancelled {
                    // User cancelled biometric - do nothing
                } catch {
                    // Password load failed (e.g., deleted) - show password prompt
                    passwordPromptProfile = profile
                    passwordPromptSplitOption = splitOption
                    showPasswordPromptSheet = true
                }
            }

        case .password(let pwd) where !pwd.isEmpty:
            // Has inline password - connect directly
            connectWithConfig(config, connectionProtocol: connectionProtocol, splitOption: splitOption, trzszTransportMode: transportMode, trzszMTU: profileMTU, trzszPortMin: profilePortMin, trzszPortMax: profilePortMax, trzszServerPath: profileServerPath, sourceProfileID: profile.id)

        case .password:
            // Password auth but no password yet - try saved password if available
            if SSHPasswordManager.shared.hasPassword(host: config.host, port: config.port, username: config.username) {
                Task { @MainActor in
                    var savedConfig = config
                    savedConfig.authMethod = .savedPassword
                    do {
                        let resolvedConfig = try await savedConfig.resolvedConfig()
                        connectWithConfig(resolvedConfig, connectionProtocol: connectionProtocol, splitOption: splitOption, trzszTransportMode: transportMode, trzszMTU: profileMTU, trzszPortMin: profilePortMin, trzszPortMax: profilePortMax, trzszServerPath: profileServerPath, sourceProfileID: profile.id)
                    } catch SSHPasswordManager.PasswordError.authenticationCancelled {
                        // User cancelled biometric - do nothing
                    } catch {
                        // Password load failed (e.g., deleted) - show password prompt
                        passwordPromptProfile = profile
                        passwordPromptSplitOption = splitOption
                        showPasswordPromptSheet = true
                    }
                }
            } else {
                // No saved password - show password prompt sheet
                passwordPromptProfile = profile
                passwordPromptSplitOption = splitOption
                showPasswordPromptSheet = true
            }

        case .key, .none, .keyboardInteractive, .unknown:
            // Key / no-auth / keyboard-interactive connect directly (the
            // keyboard-interactive UI handles any prompts). An `.unknown` method
            // falls through here and surfaces the "unsupported" error on connect.
            connectWithConfig(config, connectionProtocol: connectionProtocol, splitOption: splitOption, trzszTransportMode: transportMode, trzszMTU: profileMTU, trzszPortMin: profilePortMin, trzszPortMax: profilePortMax, trzszServerPath: profileServerPath, sourceProfileID: profile.id)
        }
    }

    /// Screen Sharing profile connect: Keychain hit (or no-security) connects
    /// directly; a miss routes through the shared profile password prompt,
    /// whose submit path branches for VNC in `handlePasswordSubmit`.
    func connectToVNCProfile(_ profile: ConnectionProfile, splitOption: SSHConnectionView.SplitOption) {
        guard let vncConfig = profile.vncConfig else {
            // Materialized without a decodable extension envelope (e.g.
            // synced from a newer build) — nothing to connect with.
            Ghostty.logger.warning("VNC profile has no Screen Sharing configuration - showing alert")
            alerts.showVNCProfileInvalidAlert = true
            return
        }

        // A route whose jump profile hasn't synced goes straight to the pane,
        // which reports it missing: no password belongs to that route yet.
        let passwords = VNCPasswordManager.shared
        if vncConfig.currentRoute.isUnresolved
            || passwords.hasEphemeralPassword(for: vncConfig.passwordKey)
            || vncConfig.security == .none
            || passwords.savedState(for: vncConfig) != .notSaved {
            handleVNCConnection(config: vncConfig, splitOption: splitOption, sourceProfileID: profile.id)
        } else {
            passwordPromptProfile = profile
            passwordPromptSplitOption = splitOption
            passwordPromptRouteKey = vncConfig.passwordKey
            showPasswordPromptSheet = true
        }
    }

    func handleProfileIntent(_ request: ProfileIntentRequest) {
        guard var profile = ConnectionProfileManager.shared.profile(for: request.profileID) else {
            return
        }

        if showConnectionSidebar {
            showConnectionSidebar = false
        }

        if let override = request.launchCommandOverride {
            if profile.connectionProtocol == .local {
                profile.localConfig?.startupCommand = override
            } else {
                profile.sshConfig.launchCommand = override
            }
        }

        connectToProfile(profile, splitOption: .newTab)
    }

    #if !CHINA_BUILD
    func handleVPNIntent() {
        consumePendingVPNIntent()
    }
    #endif

    func connectWithConfig(_ config: SSHConfig, connectionProtocol: ConnectionProtocol = .ssh, splitOption: SSHConnectionView.SplitOption, trzszTransportMode: ProfileTransportMode = .default, trzszMTU: Int? = nil, trzszPortMin: Int? = nil, trzszPortMax: Int? = nil, trzszServerPath: String? = nil, sourceProfileID: UUID? = nil) {
        // History / duplicate / deep-link paths also land here — resume before
        // spawning another client to the same mux session.
        if focusLiveMuxAttachmentIfPresent(for: config) {
            return
        }

        // Safety net: verify key is still resolvable before creating session
        if case .key(let keyID) = config.authMethod, SSHKeyManager.shared.findKey(id: keyID) == nil {
            let resolution = ConnectionKeyResolver.resolve(config: config)
            switch resolution {
            case .resolved(let resolvedConfig):
                // Re-enter with resolved config
                connectWithConfig(resolvedConfig, connectionProtocol: connectionProtocol, splitOption: splitOption, trzszTransportMode: trzszTransportMode, trzszMTU: trzszMTU, trzszPortMin: trzszPortMin, trzszPortMax: trzszPortMax, trzszServerPath: trzszServerPath, sourceProfileID: sourceProfileID)
                return
            case .unresolved(let partialConfig, let unresolvedKeys):
                keyResolutionConfig = partialConfig
                keyResolutionUnresolvedKeys = unresolvedKeys
                keyResolutionProfileID = sourceProfileID
                keyResolutionConnectionIdentity = nil
                keyResolutionProtocol = connectionProtocol
                keyResolutionTransportMode = trzszTransportMode
                keyResolutionTrzszMTU = trzszMTU
                keyResolutionTrzszPortMin = trzszPortMin
                keyResolutionTrzszPortMax = trzszPortMax
                keyResolutionTrzszServerPath = trzszServerPath
                keyResolutionSplitOption = splitOption
                showKeyResolutionSheet = true
                return
            }
        }

        switch connectionProtocol {
        case .local:
            if let sourceProfileID,
               let profile = ConnectionProfileManager.shared.profile(for: sourceProfileID) {
                connectToProfile(profile, splitOption: splitOption)
            }
        case .mosh:
            // Create Mosh connection
            let ports = sourceProfileID.flatMap {
                ConnectionProfileManager.shared.profile(for: $0)?.moshUDPPorts
            }
            let moshConfig = MoshConfig(sshConfig: config, udpPorts: ports ?? MoshConfig.preferredUDPPorts)
            handleMoshConnection(config: moshConfig, splitOption: splitOption, sourceProfileID: sourceProfileID)
        case .trzsz:
            // Create Trzsz connection with profile overrides
            let trzszConfig = TrzszConfig(
                sshConfig: config,
                transportMode: trzszTransportMode.resolved,
                udpPortMin: trzszPortMin ?? TrzszConfig.preferredUDPPortMin,
                udpPortMax: trzszPortMax ?? TrzszConfig.preferredUDPPortMax,
                serverPath: trzszServerPath,
                mtu: trzszMTU ?? 0,
                connectTimeoutSec: sourceProfileID.flatMap { ConnectionProfileManager.shared.profile(for: $0)?.trzszConnectTimeoutSec }
            )
            handleTrzszConnection(config: trzszConfig, splitOption: splitOption, sourceProfileID: sourceProfileID)
        case .ssh:
            // Create SSH connection
            handleSSHConnection(config: config, splitOption: splitOption, sourceProfileID: sourceProfileID)
        case .vnc:
            // VNC doesn't ride an SSHConfig; recover the profile's real
            // Screen Sharing config when a generic path lands here.
            if let sourceProfileID,
               let profile = ConnectionProfileManager.shared.profile(for: sourceProfileID) {
                connectToVNCProfile(profile, splitOption: splitOption)
            } else {
                Ghostty.logger.warning("connectWithConfig called for a VNC profile without a source profile - ignoring")
            }
        case .kvm:
            if let sourceProfileID,
               let profile = ConnectionProfileManager.shared.profile(for: sourceProfileID) {
                connectToKVMProfile(profile, splitOption: splitOption)
            } else {
                Ghostty.logger.warning("connectWithConfig called for a KVM profile without a source profile - ignoring")
            }
        case .browser:
            if let sourceProfileID,
               let profile = ConnectionProfileManager.shared.profile(for: sourceProfileID) {
                connectToBrowserProfile(profile, splitOption: splitOption)
            }
        }
    }

    func handlePasswordSubmit(profile: ConnectionProfile, password: String, shouldSave: Bool) {
        showPasswordPromptSheet = false
        passwordPromptProfile = nil

        let routeKey = passwordPromptRouteKey
        passwordPromptRouteKey = nil

        // KVM panes prompt for themselves; this sheet never opened for a
        // KVM route, so the typed password isn't bound to one.
        if profile.connectionProtocol == .kvm {
            guard let kvmConfig = profile.kvmConfig else { return }
            handleKVMConnection(
                config: kvmConfig,
                splitOption: passwordPromptSplitOption,
                sourceProfileID: profile.id)
            return
        }

        // The password goes to this attempt alone, and only while the route
        // matches the one the sheet opened for. If it moved, the password is
        // dropped and the pane asks for the new route itself.
        if profile.connectionProtocol == .vnc {
            guard let vncConfig = profile.vncConfig else { return }
            var handoff: RemoteScreenPasswordHandoff?
            if let routeKey, routeKey == vncConfig.passwordKey {
                handoff = RemoteScreenPasswordHandoff(password: password, passwordKey: routeKey)
                if shouldSave {
                    try? VNCPasswordManager.shared.savePassword(password, for: vncConfig)
                }
            }
            handleVNCConnection(
                config: vncConfig,
                splitOption: passwordPromptSplitOption,
                sourceProfileID: profile.id,
                passwordHandoff: handoff
            )
            return
        }

        var config = profile.sshConfig
        let connectionProtocol = profile.connectionProtocol

        // Optionally save password for future connections
        var savedSuccessfully = false
        if shouldSave {
            do {
                try SSHPasswordManager.shared.savePassword(
                    password,
                    host: config.host,
                    port: config.port,
                    username: config.username
                )
                savedSuccessfully = true
            } catch {
                savedSuccessfully = false
            }
        }

        // Update profile auth method to reflect saved password preference
        // Reconnect can carry a temporary startup override. Save only the auth
        // change to the stored profile, not that one-shot attachment target.
        var updatedProfile = ConnectionProfileManager.shared.profile(for: profile.id) ?? profile
        updatedProfile.sshConfig.authMethod = savedSuccessfully ? .savedPassword : .password("")
        try? ConnectionProfileManager.shared.updateProfile(updatedProfile)

        // Set password on config for this connection
        config.authMethod = .password(password)
        config.usedSavedPassword = savedSuccessfully

        // Connect with the resolved config
        connectWithConfig(config, connectionProtocol: connectionProtocol, splitOption: passwordPromptSplitOption, trzszTransportMode: profile.trzszTransportMode, trzszMTU: profile.trzszMTU, trzszPortMin: profile.trzszPortMin, trzszPortMax: profile.trzszPortMax, trzszServerPath: profile.trzszServerPath, sourceProfileID: profile.id)
    }
}
