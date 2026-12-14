//
//  UserDefaultsMigration.swift
//  rootshell
//
//  One-time migrations for UserDefaults key changes.
//

import Foundation

enum UserDefaultsMigration {
    /// Volatile registered defaults. Safe to call before protected data is available
    /// because `register(defaults:)` writes only to the volatile registration domain
    /// and never touches the on-disk plist. Must run before any code reads these keys
    /// (TerminalView gesture setup, scene construction, etc.), so call from
    /// `application(_:didFinishLaunchingWithOptions:)` outside the protected-data gate.
    static func registerVolatileDefaults() {
        UserDefaults.standard.register(defaults: [
            "scrollModeEnabled": true,
            "lineScrollbackEnabled": false,
            "rubberBandScrollbackEnabled": true,
        ])
    }

    static func migrateIfNeeded() {
        undoTextContrastPin()
        migrateTouchScrollMode()
        migrateTouchKeyboardCompactHeight()
        migrateSidebarLargeControls()
        // The migration may have written an explicit value to `scrollModeEnabled`.
        // Notify any TerminalView constructed during the deferred-launch window so it
        // re-runs `applyTouchMode()` against the new value.
        NotificationCenter.default.post(name: .touchModeChanged, object: nil)
    }

    /// 1.0.20-193 pinned upgraders to off, writing past the store. Toggles get a sync
    /// stamp, so an unstamped `false` behind that build's marker is the pin: clear it.
    private static func undoTextContrastPin() {
        let defaults = UserDefaults.standard
        let marker = "textContrastPinUndone"
        guard !defaults.bool(forKey: marker), !SettingsStore.looksCorrupted() else { return }
        let key = Settings.Palette.improveTextContrast.name
        if defaults.bool(forKey: "textContrastDefaultMigrated"),
           persistentDomainContains(key), !defaults.bool(forKey: key),
           SettingsSyncCoordinator.shared.meta(for: key)?.modifiedAt == nil {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: marker)
    }

    /// Migrate "touchScrollMode" (default false) → "scrollModeEnabled" (default true).
    ///
    /// - Old key present: user explicitly chose a value — copy it to the new key.
    /// - Old key absent, new key absent: fresh install or user never changed it — defaults to true.
    /// - New key already present in the persistent domain: already migrated — no-op.
    ///
    /// We check the persistent domain explicitly because `registerVolatileDefaults()` runs
    /// before this and makes `object(forKey: "scrollModeEnabled")` return the registered
    /// `true`. The standard read APIs cannot distinguish "user has not chosen a value" from
    /// "registered default is in effect", which would cause this migration to silently skip
    /// legacy users whose `touchScrollMode` was explicitly `false`.
    private static func migrateTouchScrollMode() {
        let defaults = UserDefaults.standard
        guard !persistentDomainContains("scrollModeEnabled") else { return }

        if defaults.object(forKey: "touchScrollMode") != nil {
            defaults.set(defaults.bool(forKey: "touchScrollMode"), forKey: "scrollModeEnabled")
        }

        defaults.removeObject(forKey: "touchScrollMode")
    }

    /// Fold the "terminalTouchKeyboardCompactHeight" toggle (default on) into
    /// "terminalTouchKeyboardHeight"; only an explicit off needs a value.
    private static func migrateTouchKeyboardCompactHeight() {
        let defaults = UserDefaults.standard
        let legacyKey = "terminalTouchKeyboardCompactHeight"
        guard defaults.object(forKey: legacyKey) != nil else { return }
        if !persistentDomainContains("terminalTouchKeyboardHeight"), !defaults.bool(forKey: legacyKey) {
            defaults.set(TerminalTouchKeyboardModel.Height.extraLarge.rawValue, forKey: "terminalTouchKeyboardHeight")
        }
        defaults.removeObject(forKey: legacyKey)
    }

    /// Fold the "tabSidebarLargeControls" toggle into "tabSidebarTextSize", so an
    /// explicit choice survives where it differs from the platform default.
    private static func migrateSidebarLargeControls() {
        let defaults = UserDefaults.standard
        let legacyKey = "tabSidebarLargeControls"
        guard defaults.object(forKey: legacyKey) != nil else { return }
        let key = Settings.Sidebar.textSize.name
        if !persistentDomainContains(key) {
            defaults.set(defaults.bool(forKey: legacyKey) ? SidebarTextSize.large : SidebarTextSize.standard, forKey: key)
        }
        defaults.removeObject(forKey: legacyKey)
    }

    private static func persistentDomainContains(_ key: String) -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return UserDefaults.standard.persistentDomain(forName: bundleID)?[key] != nil
    }
}
