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
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
    )

    @Published private(set) var automaticUpdates: AutomaticUpdates = .off
    @Published private(set) var updateCheckInterval: UpdateCheckInterval = .daily
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var lastUpdateCheckDate: Date?
    @Published private(set) var nextUpdateCheckDate: Date?
    @Published private(set) var status: Status = .idle

    // Only an explicit change in Settings can request a check after a busy session.
    // Sparkle's own checkbox applies to future checks, even on Remind Me Later.
    private var pendingOptIn = false
    private var checkingForAutomaticDownload = false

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
        case checking
        case noUpdateFound(String)
        case upToDate
        case available(String, requiresReview: Bool = false)
        case needsApproval(String)
        case preparing(String)
        case readyOnQuit(String)
        case failed(String)

        var canPrepare: Bool {
            switch self {
            case .idle, .upToDate, .noUpdateFound, .failed: true
            case .available(_, let requiresReview): !requiresReview
            case .checking, .preparing, .readyOnQuit, .needsApproval: false
            }
        }

        var isWorking: Bool {
            switch self {
            case .checking, .preparing: true
            default: false
            }
        }

        func afterNoUpdate(_ error: NSError, check: SPUUpdateCheck, mode: AutomaticUpdates) -> Self {
            let reason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)
                .flatMap { SPUNoUpdateFoundReason(rawValue: $0.int32Value) }
            // Background checks can filter out skipped releases, even when
            // Sparkle reports onLatestVersion.
            if check == .updates {
                return reason == .onLatestVersion ? .upToDate : .idle
            }
            guard check == .updatesInBackground, self == .checking, mode == .installOnQuit else { return .idle }
            switch reason {
            case .systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64:
                return .noUpdateFound(error.localizedRecoverySuggestion ?? error.localizedDescription)
            default:
                return .noUpdateFound(String(localized: "No new updates found"))
            }
        }

        static func presentation(stage: SPUUserUpdateStage, item: SUAppcastItem) -> Self {
            switch stage {
            case .notDownloaded:
                // Sparkle defers these offers to its UI even with automatic downloads on.
                .available(item.versionLabel, requiresReview: item.isMajorUpgrade ||
                    item.isInformationOnlyUpdate || item.signingValidationStatus == .failed)
            case .downloaded: .needsApproval(item.versionLabel)
            case .installing: .readyOnQuit(item.versionLabel)
            @unknown default: .available(item.versionLabel, requiresReview: true)
            }
        }

        static func after(_ choice: SPUUserUpdateChoice, stage: SPUUserUpdateStage, item: SUAppcastItem) -> Self {
            switch choice {
            case .skip: .idle
            case .install: .preparing(item.versionLabel)
            case .dismiss:
                // Sparkle uses dismiss for both Remind Me Later and Install on Quit.
                presentation(stage: stage, item: item)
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
        guard mode != automaticUpdates else { return }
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
        if mode == .off { nextUpdateCheckDate = nil }
        if mode != .installOnQuit, case .noUpdateFound = status { status = .idle }
        pendingOptIn = mode == .installOnQuit && status.canPrepare
        prepareAfterOptInIfIdle()
    }

    func setUpdateCheckInterval(_ interval: UpdateCheckInterval) {
        guard interval != updateCheckInterval else { return }
        nextUpdateCheckDate = nil
        controller.updater.updateCheckInterval = interval.rawValue
    }

    // canCheckForUpdates is also true when an existing Sparkle dialog can be
    // brought forward. A background check cannot take over that session.
    var shouldPrepareUpdate: Bool {
        automaticUpdates == .installOnQuit && status.canPrepare && !controller.updater.sessionInProgress
    }

    var actionTitle: String {
        switch status {
        case .checking: String(localized: "Checking for Updates…")
        case .available where shouldPrepareUpdate: String(localized: "Download Update")
        case .available, .needsApproval: String(localized: "Review Update…")
        case .readyOnQuit: String(localized: "Install and Relaunch…")
        case .preparing where !canCheckForUpdates: String(localized: "Preparing Update…")
        case .preparing: String(localized: "Show Update Progress…")
        default: String(localized: "Check for Updates…")
        }
    }

    private func prepareAfterOptInIfIdle() {
        guard pendingOptIn, canCheckForUpdates, !controller.updater.sessionInProgress else { return }
        pendingOptIn = false
        if shouldPrepareUpdate { checkForUpdates() }
    }

    func checkForUpdates(includingSkipped: Bool = false) {
        let updater = controller.updater
        guard updater.canCheckForUpdates else { return }
        if !includingSkipped && shouldPrepareUpdate {
            // The interactive driver always asks before downloading. Request a
            // single automatic cycle and leave subsequent scheduling to Sparkle.
            pendingOptIn = false
            status = .checking
            updater.checkForUpdatesInBackground()
            return
        }
        switch status {
        case .failed, .upToDate, .noUpdateFound: status = .idle
        default: break
        }
        // Sparkle brings an existing alert forward or resumes a staged update
        // for review. It still asks the user before relaunching.
        updater.checkForUpdates()
    }
}

extension UpdateManager: @MainActor SPUStandardUserDriverDelegate {
    // If silent installation requires authorization, Sparkle resumes the
    // downloaded archive in its standard dialog without finishing the cycle.
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                   forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        status = .presentation(stage: state.stage, item: item)
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        nextUpdateCheckDate = Date(timeIntervalSinceNow: delay)
        // Opt-in can coincide with Sparkle's asynchronous installer probe.
        // Let it finish scheduling its timer before initiating the check.
        if pendingOptIn {
            Task { @MainActor in self.prepareAfterOptInIfIdle() }
        }
    }

    func updaterWillNotScheduleUpdateCheck(_ updater: SPUUpdater) {
        nextUpdateCheckDate = nil
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        nextUpdateCheckDate = nil
        // Sparkle has picked its driver by now. A scheduled Notify Me check
        // also runs in the background. Only an explicit Install on Quit check
        // sets .checking before Sparkle's asynchronous installer probe.
        checkingForAutomaticDownload = updateCheck == .updatesInBackground &&
            (automaticUpdates == .installOnQuit || status == .checking)
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard checkingForAutomaticDownload, automaticUpdates != .installOnQuit else { return }
        throw NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationCanceledError.rawValue),
                      userInfo: [NSLocalizedDescriptionKey: String(localized: "Automatic downloads were turned off.")])
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        // Sparkle reports the same item again when reviewing a queued install.
        if status != .readyOnQuit(item.versionLabel) {
            status = .presentation(stage: .notDownloaded, item: item)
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
        status = .after(choice, stage: state.stage, item: item)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        checkingForAutomaticDownload = false
        // If the earlier check showed an offer while the user opted in, give
        // Sparkle one chance to prepare it after that dialog closes. Never
        // retry a skip, an authorization request, an install or a failure.
        if case .available = status, error == nil {
            prepareAfterOptInIfIdle()
            return
        }
        pendingOptIn = false
        guard let error = error as NSError? else {
            // Cancellation has no error. Keep any reminder or queued install.
            switch status {
            case .checking, .failed, .preparing, .upToDate: status = .idle
            default: break
            }
            return
        }
        if error.domain == SUSparkleErrorDomain, let code = Int32(exactly: error.code) {
            switch SUError(rawValue: code) {
            case .noUpdateError:
                status = status.afterNoUpdate(error, check: updateCheck, mode: automaticUpdates)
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
