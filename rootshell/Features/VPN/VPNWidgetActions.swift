//
//  VPNWidgetActions.swift
//  rootshell
//
//  Starts and stops the VPN for the widget and Control Center intents.
//

#if !CHINA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)

import NetworkExtension
import os.log
import WidgetKit

enum VPNWidgetActions {
    private static let logger = Logger(subsystem: "com.rootshell", category: "VPNWidgetActions")

    /// Set by the app: turns in-app Tailscale on or off. The widget extension
    /// has no engine, so it stays nil there.
    static var setInAppTailscale: ((Bool) async throws -> Void)?

    /// Tailscale as set to rootshell Only, which is never a VPN start.
    nonisolated static func isInAppTailscale(_ rawID: String?) -> Bool {
        rawID.flatMap(UUID.init(uuidString:)) == VPNTailnetProfile.id
            && TailnetModeSettings.load().effectiveMode == .rootshellOnly
    }

    static func connect(profileID rawID: String) async {
        if isInAppTailscale(rawID) {
            // Not a failed start: the engine may be running fine in the app.
            guard let setInAppTailscale else { return }
            do {
                try await setInAppTailscale(true)
            } catch {
                // The engine recorded it for the widget.
                logger.error("In-app Tailscale failed to start: \(error.localizedDescription)")
            }
            return VPNStartController.reloadWidgetTimelines()
        }
        guard let profileID = UUID(uuidString: rawID),
              let snapshot = VPNSharedProfileStore.profile(id: profileID) else {
            logger.error("Connect: no profile for \(rawID)")
            VPNStartController.reloadWidgetTimelines()
            return
        }

        do {
            _ = try await VPNStartController.start(profileID: profileID, background: true)
        } catch {
            logger.error("Connect failed: \(error.localizedDescription)")
            VPNWidgetFailure.record(VPNWidgetFailure(profileID: profileID, message: error.localizedDescription))
            VPNStartController.reloadWidgetTimelines()
            return
        }
        await VPNLiveActivityUpdater.syncFromWidgetState()

        // WidgetKit rebuilds the timeline when perform() returns, so wait for
        // the outcome here.
        let outcome = await VPNConnectionPoller.pollForConnection(
            snapshot: snapshot,
            writeConnectedState: true,
            treatUnknownFinalStatusAsFailed: true
        )
        switch outcome {
        case .connected, .timeout, .failed:
            break
        case .needsSignIn:
            await VPNStartController.stopForSignIn()
        case .superseded:
            return // The newer start reports for itself.
        }
        // From the shared state, which may be a newer VPN's by now.
        await VPNLiveActivityUpdater.syncFromWidgetState()
        VPNStartController.reloadWidgetTimelines()
    }

    /// `profileID` guards against a stale widget turning off a different VPN.
    static func disconnect(profileID: String? = nil) async {
        defer { VPNStartController.reloadWidgetTimelines() }
        if isInAppTailscale(profileID) {
            try? await setInAppTailscale?(false)
            return
        }
        do {
            guard let manager = try await NETunnelProviderManager.loadAllFromPreferences().first else {
                logger.error("Disconnect: no manager found")
                return
            }
            // Checked against the system's own configuration, with nothing
            // awaited before the stop.
            let configuredID = VPNStartController.configuredProfileID(of: manager)
            if let profileID, configuredID != UUID(uuidString: profileID) {
                logger.info("Disconnect ignored: another VPN has the slot")
                return
            }
            manager.connection.stopVPNTunnel()
            VPNConnectionPoller.writeDisconnectingState()
            await VPNLiveActivityUpdater.syncFromWidgetState()
            // The other surface (widget or control) updates while this one waits.
            VPNStartController.reloadWidgetTimelines()

            _ = await VPNConnectionPoller.pollForDisconnection(manager: manager, profileID: configuredID, checkSharedState: true)
            await VPNLiveActivityUpdater.syncFromWidgetState()
        } catch {
            logger.error("Disconnect failed: \(error.localizedDescription)")
        }
    }
}

#endif
