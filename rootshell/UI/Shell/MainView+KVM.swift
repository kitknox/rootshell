//
//  MainView+KVM.swift
//  rootshell
//
//  KVM over IP tab and split creation for MainView.
//

import SwiftUI
import os

extension MainView {

    /// Mirrors `makeVNCPane`: window-active and focus stamping before the
    /// pane joins the hierarchy, plus host-key and certificate prompts through
    /// the alert queue of the window holding the pane.
    func makeKVMPane(
        config: KVMConnectionConfig,
        sourceProfileID: UUID?,
        passwordHandoff: RemoteScreenPasswordHandoff? = nil,
        uuid: UUID = UUID(),
        logicallyFocused: Bool = true
    ) -> KVMPaneView {
        let pane = KVMPaneView(config: config, windowId: windowId, uuid: uuid)
        pane.sourceProfileID = sourceProfileID
        pane.passwordHandoff = passwordHandoff
        pane.setWindowActive(isWindowFocused)
        pane.isLogicallyFocused = logicallyFocused

        let sessionLabel = config.displayName
        pane.onHostKeyValidation = { @Sendable [weak pane] request in
            await MainAlertController.routeHostKeyValidation(request, sessionLabel: sessionLabel, from: pane)
        }
        pane.onCertificateValidation = { @Sendable [weak pane] request in
            await MainAlertController.routeCertificateValidation(request, sessionLabel: sessionLabel, from: pane)
        }
        return pane
    }

    func createKVMTab(
        with config: KVMConnectionConfig,
        sourceProfileID: UUID? = nil,
        passwordHandoff: RemoteScreenPasswordHandoff? = nil
    ) {
        let pane = makeKVMPane(config: config, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
        insertPaneAsTab(pane, title: config.displayName, profileThemeSourceID: sourceProfileID)
    }

    func createKVMConnectionPane(
        with config: KVMConnectionConfig,
        placement: ConnectionPanePlacement,
        sourceProfileID: UUID? = nil,
        passwordHandoff: RemoteScreenPasswordHandoff? = nil
    ) {
        guard terminals.indices.contains(selectedTabIndex) else {
            createKVMTab(with: config, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
            return
        }
        var focusedPane = terminals[selectedTabIndex].focusedPane
        if focusedPane == nil, let firstPane = terminals[selectedTabIndex].splitTree.first {
            focusedPane = firstPane
            terminals[selectedTabIndex].focusedPane = firstPane
        }
        guard let targetPane = focusedPane else {
            createKVMTab(with: config, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
            return
        }
        let pane = makeKVMPane(config: config, sourceProfileID: sourceProfileID, passwordHandoff: passwordHandoff)
        insertConnectionPane(
            pane,
            at: targetPane,
            inTab: selectedTabIndex,
            placement: placement,
            logLabel: "KVM",
            profileThemeSourceID: sourceProfileID
        )
    }

    /// Claims a password the connect form typed for this route, so only the
    /// pane this call creates can use it.
    func handleKVMConnection(
        config: KVMConnectionConfig,
        splitOption: SSHConnectionView.SplitOption,
        sourceProfileID: UUID? = nil
    ) {
        let handoff = VNCPasswordManager.kvm.takeEphemeralPassword(for: config.passwordKey)
        if splitOption == .newWindow {
            openConnectionWindow(.kvm(config), sourceProfileID: sourceProfileID, password: handoff)
        } else if let placement = splitOption.panePlacement {
            createKVMConnectionPane(with: config, placement: placement, sourceProfileID: sourceProfileID, passwordHandoff: handoff)
        } else {
            createKVMTab(with: config, sourceProfileID: sourceProfileID, passwordHandoff: handoff)
        }
    }

    /// The pane resolves the password itself (Keychain, then its own prompt).
    func connectToKVMProfile(_ profile: ConnectionProfile, splitOption: SSHConnectionView.SplitOption) {
        guard let kvmConfig = profile.kvmConfig else {
            Ghostty.logger.warning("KVM profile has no KVM configuration - showing alert")
            alerts.showVNCProfileInvalidAlert = true
            return
        }
        handleKVMConnection(config: kvmConfig, splitOption: splitOption, sourceProfileID: profile.id)
    }
}
