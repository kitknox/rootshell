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

        // Sparkle claims a session synchronously, then probes the installer
        // on the next run loop turn. Exit before any feed request or UI.
        if let scenario = CommandLine.arguments.dropFirst().first {
            defaults.set(Date(), forKey: "SULastCheckTime")
            defaults.set(scenario == "check", forKey: "SUAutomaticallyUpdate")
            let manager = UpdateManager()
            manager.start()
            precondition(manager.canCheckForUpdates && manager.status == .idle)
            if scenario == "check" {
                precondition(manager.shouldPrepareUpdate)
                manager.checkForUpdates()
            } else {
                precondition(!manager.shouldPrepareUpdate)
                if scenario == "off" { manager.setAutomaticUpdates(.off) }
                manager.setAutomaticUpdates(.installOnQuit)
            }
            precondition(manager.automaticUpdates == .installOnQuit)
            precondition(manager.status == .checking && !manager.canCheckForUpdates)
            precondition(!manager.shouldPrepareUpdate)
            manager.checkForUpdates()
            precondition(manager.status == .checking)
            // A late result must respect an intervening change of mode.
            if scenario == "off" { manager.setAutomaticUpdates(.off) }
            let updater = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil
            ).updater
            let noUpdate = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue))
            manager.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: noUpdate)
            let noUpdates = UpdateManager.Status.noUpdateFound(String(localized: "No new updates found"))
            precondition(manager.status == (scenario == "off" ? .idle : noUpdates))
            print("Automatic update session started (\(scenario))")
            return
        }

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
        let scheduled = delegate.updater(_:willScheduleUpdateCheckAfterDelay:)!
        scheduled(updater, 3600)
        precondition(abs(manager.nextUpdateCheckDate!.timeIntervalSinceNow - 3600) < 5)
        manager.setUpdateCheckInterval(.hourly)
        precondition(manager.nextUpdateCheckDate == nil)
        scheduled(updater, 60)
        delegate.updaterWillNotScheduleUpdateCheck!(updater)
        precondition(manager.nextUpdateCheckDate == nil)
        let driver: SPUStandardUserDriverDelegate = manager
        precondition(driver.standardUserDriverWillHandleShowingUpdate(_:forUpdate:state:) != nil)

        // This fixture needs only the release's version and build number.
        let item = SUAppcastItem(dictionary: [
            "sparkle:version": "42", "sparkle:shortVersionString": "1.2",
            "enclosure": ["url": "https://example.invalid/update.zip", "length": "1000"]
        ])!
        // The driver is already selected when mayPerform runs. Opting out
        // while the appcast loads must stop it before didFindValidUpdate.
        precondition(manager.responds(to: NSSelectorFromString("updater:shouldProceedWithUpdate:updateCheck:error:")))
        for mode: UpdateManager.AutomaticUpdates in [.off, .notify] {
            scheduled(updater, 60)
            try! manager.updater(updater, mayPerform: check)
            precondition(manager.nextUpdateCheckDate == nil)
            manager.setAutomaticUpdates(mode)
            do {
                try manager.updater(updater, shouldProceedWithUpdate: item, updateCheck: check)
                fatalError("An automatic download must respect a change of mode")
            } catch let error as NSError {
                precondition(error.domain == SUSparkleErrorDomain)
                precondition(error.code == Int(SUError.installationCanceledError.rawValue))
                finish(updater, check, error)
                precondition(manager.status == .idle)
            }
            manager.setAutomaticUpdates(.installOnQuit)
        }
        // Notify Me also uses background checks. Both it and manual review
        // must be allowed to present the offer without an automatic download.
        manager.setAutomaticUpdates(.notify)
        for kind: SPUUpdateCheck in [check, .updates] {
            try! manager.updater(updater, mayPerform: kind)
            try! manager.updater(updater, shouldProceedWithUpdate: item, updateCheck: kind)
            finish(updater, kind, nil)
        }
        manager.setAutomaticUpdates(.installOnQuit)
        try! manager.updater(updater, mayPerform: check)
        try! manager.updater(updater, shouldProceedWithUpdate: item, updateCheck: check)
        delegate.updater!(updater, didFindValidUpdate: item)
        precondition(manager.status == .available("1.2 (42)"))
        precondition(manager.shouldPrepareUpdate)
        precondition(manager.actionTitle == String(localized: "Download Update"))
        manager.setAutomaticUpdates(.notify)
        precondition(!manager.shouldPrepareUpdate)
        precondition(manager.actionTitle == String(localized: "Review Update…"))
        manager.setAutomaticUpdates(.installOnQuit)
        delegate.updater!(updater, willDownloadUpdate: item, with: NSMutableURLRequest(url: item.fileURL!))
        precondition(manager.status == .preparing("1.2 (42)"))
        precondition(!manager.shouldPrepareUpdate)
        let intercepted = delegate.updater!(updater, willInstallUpdateOnQuit: item) {
            fatalError("A scheduled update must never restart a running terminal")
        }
        precondition(!intercepted)
        finish(updater, check, nil)
        precondition(!manager.shouldPrepareUpdate)
        manager.setAutomaticUpdates(.off)
        manager.setAutomaticUpdates(.installOnQuit)
        delegate.updater!(updater, didFindValidUpdate: item)
        precondition(manager.status == .readyOnQuit("1.2 (42)"))
        precondition(!manager.shouldPrepareUpdate)
        precondition(manager.actionTitle == String(localized: "Install and Relaunch…"))

        let version = "1.2 (42)"
        typealias Status = UpdateManager.Status
        precondition(Status.after(.dismiss, stage: .notDownloaded, item: item) == .available(version))
        precondition(!Status.available(version, requiresReview: true).canPrepare)
        precondition(Status.after(.dismiss, stage: .downloaded, item: item) == .needsApproval(version))
        precondition(!Status.needsApproval(version).canPrepare)
        precondition(Status.after(.dismiss, stage: .installing, item: item) == .readyOnQuit(version))
        precondition(Status.after(.skip, stage: .downloaded, item: item) == .idle)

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
        let neutral = Status.noUpdateFound(String(localized: "No new updates found"))
        precondition(Status.checking.afterNoUpdate(latest, check: check, mode: .installOnQuit) == neutral)
        for reason: SPUNoUpdateFoundReason in [.systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64] {
            let error = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue),
                userInfo: [SPUNoUpdateFoundReasonKey: reason.rawValue,
                           NSLocalizedRecoverySuggestionErrorKey: "Compatibility details"])
            let result = Status.checking.afterNoUpdate(error, check: check, mode: .installOnQuit)
            precondition(result == .noUpdateFound("Compatibility details"))
            precondition(Status.idle.afterNoUpdate(error, check: check, mode: .installOnQuit) == .idle)
        }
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
