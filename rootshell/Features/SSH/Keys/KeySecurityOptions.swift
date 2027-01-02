import Foundation

// MARK: - Key Security Options

/// Controls where and how the key is stored in the keychain
nonisolated enum KeyStorageLevel: String, Codable, CaseIterable, Sendable {
    /// Key stays on this device only - not included in backups or sync
    case deviceOnly
    /// Key is included in encrypted device backups but not synced to iCloud
    case backupOnly
    /// Key syncs across devices via iCloud Keychain
    case iCloudSync

    var displayName: String {
        switch self {
        case .deviceOnly: return String(localized: "This Device Only", comment: "Key storage: device only")
        case .backupOnly: return String(localized: "Include in Backups", comment: "Key storage: include in backups")
        case .iCloudSync: return String(localized: "Sync with iCloud", comment: "Key storage: iCloud sync")
        }
    }

    var description: String {
        switch self {
        case .deviceOnly:
            return String(localized: "Key stays on this device only. Not included in backups or sync. Lost if device is reset.", comment: "Key storage description: device only")
        case .backupOnly:
            return String(localized: "Key is included in encrypted device backups but not synced to iCloud.", comment: "Key storage description: include in backups")
        case .iCloudSync:
            return String(localized: "Key syncs across your devices via iCloud Keychain.", comment: "Key storage description: iCloud sync")
        }
    }

    var iconName: String {
        switch self {
        case .deviceOnly: return "iphone"
        case .backupOnly: return "externaldrive"
        case .iCloudSync: return "icloud"
        }
    }
}

/// Controls when biometric/passcode authentication is required to use the key
nonisolated enum KeyAuthRequirement: String, Codable, CaseIterable, Sendable {
    static let iCloudAuthenticationAdvisory = String(
        localized: "For iCloud-synced keys, rootshell enforces this prompt before use; the synchronized Keychain item itself cannot use a device-bound access control.",
        comment: "Advisory explaining the app-level authentication gate for synchronized SSH and GPG keys"
    )

    /// No additional authentication required beyond device unlock
    case none
    /// Authenticate once, on first use after the app opens
    case perSession
    /// Authenticate every time the key is used for signing
    case perUse

    var displayName: String {
        switch self {
        case .none: return String(localized: "None", comment: "Key auth requirement: none")
        case .perSession: return String(localized: "Once Per Session", comment: "Key auth requirement: per session")
        case .perUse: return String(localized: "Every Time", comment: "Key auth requirement: every use")
        }
    }

    var description: String {
        switch self {
        case .none:
            return String(localized: "No additional authentication required.", comment: "Key auth requirement description: none")
        case .perSession:
            return String(localized: "Authenticate once when you first use this key after opening the app.", comment: "Key auth requirement description: per session")
        case .perUse:
            return String(localized: "Authenticate every time this key is used for a connection.", comment: "Key auth requirement description: every use")
        }
    }

    var iconName: String {
        switch self {
        case .none: return "lock.open"
        case .perSession: return "timer"
        case .perUse: return "faceid"
        }
    }
}
