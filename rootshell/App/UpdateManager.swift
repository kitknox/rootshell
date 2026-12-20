//
//  UpdateManager.swift
//  rootshell
//
//  Sparkle 2 auto-update manager for Mac Catalyst Standalone builds only.
//  This file is excluded from App Store builds via EXCLUDED_SOURCE_FILE_NAMES.
//

#if STANDALONE && targetEnvironment(macCatalyst)
import Combine
import Foundation
import Sparkle
import os

@MainActor
final class UpdateManager: NSObject, ObservableObject {
    static let shared = UpdateManager()

    private static let logger = Logger(subsystem: "com.kk2.rootshell", category: "UpdateManager")

    // The app delegate starts scheduling at launch. Constructing the menu or
    // reading preferences alone must not start a check.
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )

    @Published private(set) var automaticUpdates: AutomaticUpdates = .off
    @Published private(set) var updateCheckInterval: UpdateCheckInterval = .daily
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var lastUpdateCheckDate: Date?
    @Published private(set) var status: Status = .idle

    enum AutomaticUpdates: CaseIterable {
        case off
        case notify
        case installOnQuit

        var displayName: String {
            switch self {
            case .off: String(localized: "Off")
            case .notify: String(localized: "Notify Me")
            case .installOnQuit: String(localized: "Install on Quit")
            }
        }
    }

    /// The current update is independent of the preference for future releases.
    enum Status: Equatable {
        case idle
        case upToDate
        case available(String)
        case preparing(String)
        case readyOnQuit(String)
        case failed(String)

        var actionTitle: String {
            switch self {
            case .available, .readyOnQuit: String(localized: "Review Update…")
            case .preparing: String(localized: "Show Update Progress…")
            default: String(localized: "Check for Updates…")
            }
        }

        static func after(_ choice: SPUUserUpdateChoice, stage: SPUUserUpdateStage, version: String) -> Self {
            switch choice {
            case .skip: .idle
            case .install: .preparing(version)
            case .dismiss:
                // Sparkle uses dismiss for both Remind Me Later and Install on Quit.
                stage == .installing ? .readyOnQuit(version) : .available(version)
            @unknown default: .idle
            }
        }
    }

    /// Supported update check intervals
    enum UpdateCheckInterval: TimeInterval, CaseIterable, Identifiable {
        case hourly = 3600
        case everySixHours = 21600
        case daily = 86400
        case weekly = 604800

        var id: TimeInterval { rawValue }

        var displayName: String {
            switch self {
            case .hourly: return String(localized: "Every Hour", comment: "Update interval: hourly")
            case .everySixHours: return String(localized: "Every 6 Hours", comment: "Update interval: every 6 hours")
            case .daily: return String(localized: "Daily", comment: "Update interval: daily")
            case .weekly: return String(localized: "Weekly", comment: "Update interval: weekly")
            }
        }

        init(seconds: TimeInterval) {
            self = Self.allCases.min(by: { abs($0.rawValue - seconds) < abs($1.rawValue - seconds) }) ?? .daily
        }
    }

    override init() {
        super.init()
        let updater = controller.updater
        // Include changes from Sparkle's own update dialog. Sparkle owns both
        // preferences and reads their initial values from Info.plist.
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .combineLatest(updater.publisher(for: \.automaticallyDownloadsUpdates))
            .map { checks, downloads -> AutomaticUpdates in
                guard checks else { return .off }
                return downloads ? .installOnQuit : .notify
            }
            .removeDuplicates()
            .assign(to: &$automaticUpdates)
        updater.publisher(for: \.updateCheckInterval)
            .map(UpdateCheckInterval.init(seconds:))
            .assign(to: &$updateCheckInterval)
        updater.publisher(for: \.canCheckForUpdates)
            .removeDuplicates()
            .assign(to: &$canCheckForUpdates)
        updater.publisher(for: \.lastUpdateCheckDate)
            .assign(to: &$lastUpdateCheckDate)
    }

    func start() {
        controller.startUpdater()
    }

    func setAutomaticUpdates(_ mode: AutomaticUpdates) {
        let updater = controller.updater
        let checks = mode != .off
        if updater.automaticallyChecksForUpdates != checks {
            updater.automaticallyChecksForUpdates = checks
        }
        // Sparkle only accepts a download preference while checks are on.
        // Re-enabling checks can restore an old opt-in, so apply the chosen
        // mode after enabling them, including an explicit Notify Me choice.
        if checks {
            updater.automaticallyDownloadsUpdates = mode == .installOnQuit
        }
    }

    func setUpdateCheckInterval(_ interval: UpdateCheckInterval) {
        controller.updater.updateCheckInterval = interval.rawValue
    }

    func checkForUpdates() {
        guard controller.updater.canCheckForUpdates else { return }
        switch status {
        case .failed, .upToDate: status = .idle
        default: break
        }
        // Sparkle brings an existing alert forward or resumes a staged update
        // for review. It still asks the user before relaunching.
        controller.updater.checkForUpdates()
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        // Sparkle reports the same item again when reviewing a queued install.
        if status != .readyOnQuit(item.versionLabel) {
            status = .available(item.versionLabel)
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        status = .preparing(item.versionLabel)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        status = .readyOnQuit(item.versionLabel)
        return false // Sparkle keeps scheduling checks and owns installation on quit.
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                 forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        status = .after(choice, stage: state.stage, version: item.versionLabel)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard let error = error as NSError? else {
            // Cancellation has no error. Keep any reminder or queued install.
            switch status {
            case .failed, .preparing, .upToDate: status = .idle
            default: break
            }
            return
        }
        if error.domain == SUSparkleErrorDomain, let code = Int32(exactly: error.code) {
            switch SUError(rawValue: code) {
            case .noUpdateError:
                // Background checks filter skipped releases before determining
                // the latest version. Only a manual check can confirm it here.
                let reason = error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
                let onLatest = reason?.int32Value == SPUNoUpdateFoundReason.onLatestVersion.rawValue
                status = updateCheck == .updates && onLatest ? .upToDate : .idle
                return
            case .installationCanceledError, .installationAuthorizeLaterError:
                status = .idle
                return
            default: break
            }
        }
        status = .failed([error.localizedDescription, error.localizedRecoverySuggestion]
            .compactMap { $0 }.joined(separator: " "))
        Self.logger.error("Update failed: \(error.domain, privacy: .public) (\(error.code))")
    }
}

private extension SUAppcastItem {
    var versionLabel: String {
        displayVersionString == versionString ? versionString : "\(displayVersionString) (\(versionString))"
    }
}
#endif
