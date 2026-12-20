import Foundation
import Sparkle

@main
@MainActor
struct UpdateManagerTests {
    static func main() {
        let domain = Bundle.main.bundleIdentifier!
        precondition(domain.hasPrefix("test.rootshell-updates."))
        let defaults = UserDefaults.standard
        defer { defaults.removePersistentDomain(forName: domain) }

        let manager = UpdateManager()
        precondition(manager.automaticUpdates == .notify)
        precondition(manager.updateCheckInterval == .daily)
        precondition(manager.lastUpdateCheckDate == nil)
        precondition(!manager.canCheckForUpdates)

        manager.setUpdateCheckInterval(.everySixHours)
        manager.setAutomaticUpdates(.installOnQuit)
        precondition(manager.automaticUpdates == .installOnQuit)
        precondition(defaults.bool(forKey: "SUAutomaticallyUpdate"))
        precondition(UpdateManager().automaticUpdates == .installOnQuit)

        manager.setAutomaticUpdates(.off)
        precondition(manager.automaticUpdates == .off)
        precondition(!defaults.bool(forKey: "SUEnableAutomaticChecks"))
        precondition(UpdateManager().automaticUpdates == .off)

        // Sparkle may restore a previous download opt-in when checks resume.
        manager.setAutomaticUpdates(.notify)
        precondition(manager.automaticUpdates == .notify)
        precondition(defaults.bool(forKey: "SUEnableAutomaticChecks"))
        precondition(!defaults.bool(forKey: "SUAutomaticallyUpdate"))
        precondition(UpdateManager().updateCheckInterval == .everySixHours)
        manager.setAutomaticUpdates(.off)
        manager.setAutomaticUpdates(.installOnQuit)
        precondition(manager.automaticUpdates == .installOnQuit)

        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: manager, userDriverDelegate: nil
        )
        let updater = controller.updater
        // A change outside Settings (such as Sparkle's own checkbox) is live.
        updater.automaticallyDownloadsUpdates = false
        precondition(manager.automaticUpdates == .notify)
        updater.automaticallyDownloadsUpdates = true
        precondition(manager.automaticUpdates == .installOnQuit)

        let delegate: SPUUpdaterDelegate = manager
        let finish = delegate.updater(_:didFinishUpdateCycleFor:error:)!
        let check = SPUUpdateCheck.updatesInBackground

        // This fixture needs only the release's version and build number.
        let item = SUAppcastItem(dictionary: [
            "sparkle:version": "42", "sparkle:shortVersionString": "1.2",
            "enclosure": ["url": "https://example.invalid/update.zip", "length": "1000"]
        ])!
        delegate.updater!(updater, didFindValidUpdate: item)
        precondition(manager.status == .available("1.2 (42)"))
        delegate.updater!(updater, willDownloadUpdate: item, with: NSMutableURLRequest(url: item.fileURL!))
        precondition(manager.status == .preparing("1.2 (42)"))
        let intercepted = delegate.updater!(updater, willInstallUpdateOnQuit: item) {
            fatalError("A scheduled update must never restart a running terminal")
        }
        precondition(!intercepted)
        finish(updater, check, nil)
        manager.setAutomaticUpdates(.off)
        delegate.updater!(updater, didFindValidUpdate: item)
        precondition(manager.status == .readyOnQuit("1.2 (42)"))
        precondition(manager.status.actionTitle == String(localized: "Review Update…"))

        let version = "1.2 (42)"
        typealias Status = UpdateManager.Status
        precondition(Status.after(.dismiss, stage: .notDownloaded, version: version) == .available(version))
        precondition(Status.after(.dismiss, stage: .downloaded, version: version) == .available(version))
        precondition(Status.after(.dismiss, stage: .installing, version: version) == .readyOnQuit(version))
        precondition(Status.after(.skip, stage: .downloaded, version: version) == .idle)

        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                              userInfo: [NSLocalizedRecoverySuggestionErrorKey: "Connect to a network."])
        finish(updater, check, failure)
        guard case .failed(let message) = manager.status, message.contains("Connect to a network.") else {
            fatalError("Expected a recovery suggestion")
        }
        finish(updater, check, nil)
        precondition(manager.status == .idle)
        for code: SUError in [.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError] {
            finish(updater, check, NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue)))
            precondition(manager.status == .idle)
        }
        let latest = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue),
            userInfo: [SPUNoUpdateFoundReasonKey: SPUNoUpdateFoundReason.onLatestVersion.rawValue])
        // A scheduled check can report onLatestVersion after filtering a skipped release.
        finish(updater, .updates, latest)
        precondition(manager.status == .upToDate)
        finish(updater, .updatesInBackground, latest)
        precondition(manager.status == .idle, "A filtered result cannot confirm the installed version")

        // Cancelling a manual check before the feed loads ends the cycle without an error.
        finish(updater, .updates, latest)
        precondition(manager.status == .upToDate)
        finish(updater, .updates, nil)
        precondition(manager.status == .idle, "Cancellation must clear the previous success")
        delegate.updater!(updater, didFindValidUpdate: item)
        finish(updater, .updates, nil)
        precondition(manager.status == .available(version))
        print("Update manager tests passed")
    }
}
