//
//  Settings+Tabs.swift
//  rootshell
//
//  Tab bar, tab sidebar, window chrome, and power keys.
//

import Foundation

extension TabHoverPreviewActivation {
    var displayName: String {
        switch self {
        case .always: return String(localized: "Always", comment: "Tab hover preview activation")
        case .shift: return String(localized: "Shift", comment: "Tab hover preview activation")
        case .command: return String(localized: "Command", comment: "Tab hover preview activation")
        case .option: return String(localized: "Option", comment: "Tab hover preview activation")
        case .control: return String(localized: "Control", comment: "Tab hover preview activation")
        }
    }
}

/// Type size of the top bar's collapsed group menu pill.
enum TabScopeMenuSize: String, CaseIterable, Sendable {
    case small
    case medium
    case large
    case extraLarge

    var displayName: String {
        switch self {
        case .small: return String(localized: "Small", comment: "Group menu size")
        case .medium: return String(localized: "Medium", comment: "Group menu size")
        case .large: return String(localized: "Large", comment: "Group menu size")
        case .extraLarge: return String(localized: "Extra Large", comment: "Group menu size")
        }
    }

    /// Menu and picker label; marks the default size.
    var choiceName: String {
        guard self == Settings.Tabs.scopeMenuSize.defaultValue else { return displayName }
        return String(localized: "\(displayName) (Default)", comment: "Group menu size choice that is the default")
    }
}

/// Where the horizontal tab bar sits relative to the terminal.
nonisolated enum TabBarPosition: String, CaseIterable, Sendable {
    case top
    case bottom

    var displayName: String {
        switch self {
        case .top: String(localized: "Top", comment: "Tab bar position")
        case .bottom: String(localized: "Bottom", comment: "Tab bar position")
        }
    }
}

/// Anchors for the tab sidebar's text size, in points.
nonisolated enum SidebarTextSize {
    static let range: ClosedRange<Double> = 10...20
    /// The former compact and large control presets.
    static let standard = 14.0
    static let large = 17.0
}

/// Preferred size of a top-row button in points.
nonisolated enum SidebarButtonSize {
    static let range: ClosedRange<Double> = 16...44
    static let standard = 28.0
}

/// Vertical padding of the tab sidebar's rows.
nonisolated enum SidebarDensity: String, CaseIterable, Sendable {
    case dense
    case compact
    case comfortable

    var displayName: String {
        switch self {
        case .dense: String(localized: "Dense", comment: "Sidebar row density")
        case .compact: String(localized: "Compact", comment: "Sidebar row density")
        case .comfortable: String(localized: "Comfortable", comment: "Sidebar row density")
        }
    }
}

/// How many lines a coding agent's row takes in the tab sidebar.
nonisolated enum SidebarAgentRowStyle: String, CaseIterable, Sendable {
    case oneLine
    case twoLines
    case card

    var displayName: String {
        switch self {
        case .oneLine: String(localized: "One Line", comment: "Sidebar agent row style")
        case .twoLines: String(localized: "Two Lines", comment: "Sidebar agent row style")
        case .card: String(localized: "Card", comment: "Sidebar agent row style")
        }
    }
}

extension DuoFrontDisplayMode: SettingValue {}
extension NewTabAction: SettingValue {}
extension TabBarPosition: SettingValue {}
extension SidebarDensity: SettingValue {}
extension SidebarAgentRowStyle: SettingValue {}
extension TabHoverPreviewActivation: SettingValue {}
extension TabScopeMenuSize: SettingValue {}
extension TopTabStyle: SettingValue {}
extension SplitFocusBorderStyle: SettingValue {}
extension SplitFocusBorderColor: SettingValue {}
extension PowerManager.RefreshRateSetting: SettingValue {}
extension PowerManager.BatteryRefreshRate: SettingValue {}
extension OpenInFolderPlacement: SettingValue {}

nonisolated extension Settings {
    enum Tabs {
        // Keep the persisted identity so sync records, per-key pins, and old
        // preferences survive the move out of Multiplexers without migration.
        static let newTabAction = SettingKey(
            "tmuxNewTabAction", default: NewTabAction.localShell, group: .tabs, configKey: "new-tab-action",
            title: String(localized: "New Tab Action", comment: "Setting title"))
        static let barHidden = SettingKey(
            "tabBarHidden", default: false, group: .tabs, configKey: "tab-bar-hidden",
            title: String(localized: "Show Top Tab Bar", comment: "Setting title"))
        static let barPosition = SettingKey(
            "tabBarPosition", default: TabBarPosition.top, group: .tabs, policy: .localByDefault,
            configKey: "tab-bar-position",
            title: String(localized: "Tab Bar Position", comment: "Setting title"))
        static let barAnimationsDisabled = SettingKey(
            "tabBarAnimationsDisabled", default: false, group: .tabs, configKey: "tab-bar-animations-disabled",
            title: String(localized: "Disable Tab Animations", comment: "Setting title"))
        static let topTabStyle = SettingKey(
            "topTabStyle", default: SettingsPlatform.isPhone ? TopTabStyle.pills : .integrated,
            group: .tabs, configKey: "top-tab-style",
            title: String(localized: "Tab Style", comment: "Setting title"))
        // These choices describe this device's physical display, so never sync them.
        static let duoFrontDisplayMode = SettingKey(
            "duoFrontDisplayMode", default: DuoFrontDisplayMode.sideRail, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Duo Front Display", comment: "Setting title"))
        static let duoTerminalWideView = SettingKey(
            "duoTerminalWideView", default: false, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Duo Terminal Wide View", comment: "Setting title"))
        static let duoBehindCameraShowsTabs = SettingKey(
            "duoBehindCameraShowsTabs", default: true, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Show Top Tabs Behind Camera", comment: "Setting title"))
        static let duoInnerTabsInRail = SettingKey(
            "duoInnerTabsInRail", default: false, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Duo Tabs in Side Rail", comment: "Setting title"))
        static let duoFullScreenOnRailOverflow = SettingKey(
            "duoFullScreenOnRailOverflow", default: true, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Full Screen on Duo Side Rail Overflow", comment: "Setting title"))
        static let duoInnerHidesRailInFullScreen = SettingKey(
            "duoInnerHidesRailInFullScreen", default: false, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Hide Duo Side Rail in Full Screen", comment: "Setting title"))
        static let compactPillSpacing = SettingKey(
            "compactPillTabSpacing", default: false, group: .tabs, configKey: "compact-pill-tab-spacing",
            title: String(localized: "Compact Tab Spacing", comment: "Setting title"))
        static let showScopeMenu = SettingKey(
            "showTabScopeMenu", default: true, group: .tabs, configKey: "show-tab-scope-menu",
            title: String(localized: "Show Group Menu", comment: "Setting title"))
        static let scopeMenuSize = SettingKey(
            "tabScopeMenuSize", default: TabScopeMenuSize.small, group: .tabs, policy: .localByDefault,
            configKey: "tab-scope-menu-size",
            title: String(localized: "Group Menu Size", comment: "Setting title"))
        static let showShortcutIndicators = SettingKey(
            "showTabShortcutIndicators", default: false, group: .tabs, configKey: "show-tab-shortcut-indicators",
            title: String(localized: "Show Tab Shortcuts", comment: "Setting title"))
        static let exposeShowsCaptions = SettingKey(
            "tabExposeShowsCaptions", default: true, group: .tabs, configKey: "tab-expose-shows-captions",
            title: String(localized: "Tab Exposé Captions", comment: "Setting title"))
        /// Shell and program logos on tabs and sidebar rows, and their Running cards.
        static let programIcons = SettingKey(
            "tabProgramIconsEnabled", default: true, group: .tabs, configKey: "tab-program-icons",
            title: String(localized: "Show Program Icons", comment: "Setting title"))
        /// Preview thumbnail scale set by pinching in the exposé; 1 = auto-fit.
        static let exposeZoom = SettingKey(
            "tabExposeZoom", default: 1.0, group: .tabs, policy: .localByDefault, configKey: "tab-expose-zoom", range: 0.1...10,
            title: String(localized: "Tab Exposé Preview Size", comment: "Setting title"))
        /// Live thumbnail while the pointer rests on a tab (top bar or sidebar).
        static let hoverPreviews = SettingKey(
            "tabHoverPreviewsEnabled", default: true, group: .tabs, configKey: "tab-hover-previews",
            title: String(localized: "Tab Hover Previews", comment: "Setting title"))
        /// Whether hover alone is enough, or a hardware modifier must also be held.
        static let hoverPreviewActivation = SettingKey(
            "tabHoverPreviewActivation", default: TabHoverPreviewActivation.shift, group: .tabs,
            configKey: "tab-hover-preview-activation",
            title: String(localized: "Tab Hover Preview Activation", comment: "Setting title"))
        /// Pinch-set hover preview scale; 1 = the default size.
        static let hoverPreviewZoom = SettingKey(
            "tabHoverPreviewZoom", default: 1.0, group: .tabs, policy: .localByDefault,
            configKey: "tab-hover-preview-zoom", range: 0.1...10,
            title: String(localized: "Tab Hover Preview Size", comment: "Setting title"))
        /// Open in Folder history, a JSON blob of folders per target.
        static let openInFolderRecents = SettingKey<Data?>(
            "openInFolder.recents", default: nil, group: .tabs, policy: .localByDefault,
            title: String(localized: "Open in Folder Recents", comment: "Setting title"))
        /// Last placement chosen in the Open in Folder palette.
        static let openInFolderPlacement = SettingKey(
            "openInFolder.placement", default: OpenInFolderPlacement.newTab, group: .tabs, policy: .localByDefault,
            configKey: "open-in-folder-placement",
            title: String(localized: "Open in Folder Placement", comment: "Setting title"))
        static let openInFolderHUDWidth = SettingKey(
            "openInFolder.hud.width", default: 720.0, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Open in Folder Width", comment: "Setting title"))
        static let openInFolderHUDHeight = SettingKey(
            "openInFolder.hud.height", default: 520.0, group: .tabs, policy: .deviceOnly,
            title: String(localized: "Open in Folder Height", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            newTabAction.erased, barHidden.erased, barPosition.erased, barAnimationsDisabled.erased, topTabStyle.erased, compactPillSpacing.erased,
            duoFrontDisplayMode.erased, duoTerminalWideView.erased, duoBehindCameraShowsTabs.erased,
            duoFullScreenOnRailOverflow.erased, duoInnerTabsInRail.erased, duoInnerHidesRailInFullScreen.erased,
            showScopeMenu.erased, scopeMenuSize.erased, showShortcutIndicators.erased, exposeShowsCaptions.erased, programIcons.erased, exposeZoom.erased,
            hoverPreviews.erased, hoverPreviewActivation.erased, hoverPreviewZoom.erased,
            openInFolderRecents.erased, openInFolderPlacement.erased,
            openInFolderHUDWidth.erased, openInFolderHUDHeight.erased,
        ]
    }

    enum Sidebar {
        static let autoHideOnSelect = SettingKey(
            "tabSidebarAutoHideOnSelect", default: false, group: .sidebar, configKey: "tab-sidebar-auto-hide-on-select",
            title: String(localized: "Auto-Hide Sidebar After Selection", comment: "Setting title"))
        static let rowLines = SettingKey(
            "tabSidebarRowLines", default: 1, group: .sidebar, configKey: "tab-sidebar-row-lines", range: 1...10,
            title: String(localized: "Sidebar Title Lines", comment: "Setting title"))
        /// Title size in points, also used to scale the list and search field.
        static let textSize = SettingKey(
            "tabSidebarTextSize", default: SettingsPlatform.isPhone ? SidebarTextSize.large : SidebarTextSize.standard,
            group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-text-size", range: SidebarTextSize.range,
            title: String(localized: "Sidebar Text Size", comment: "Setting title"))
        static let buttonSize = SettingKey(
            "tabSidebarButtonSize", default: SettingsPlatform.isPhone ? SidebarButtonSize.range.upperBound : SidebarButtonSize.standard,
            group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-button-size", range: SidebarButtonSize.range,
            title: String(localized: "Sidebar Button Size", comment: "Setting title"))
        static let density = SettingKey(
            "tabSidebarDensity", default: SidebarDensity.comfortable, group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-density",
            title: String(localized: "Sidebar Row Density", comment: "Setting title"))
        static let agentRowStyle = SettingKey(
            "tabSidebarAgentRowStyle", default: SidebarAgentRowStyle.card, group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-agent-rows",
            title: String(localized: "Sidebar Agent Rows", comment: "Setting title"))
        /// Nested groups get a thin border each instead of deeper indentation.
        static let groupOutlines = SettingKey(
            "tabSidebarGroupOutlines", default: false, group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-group-outlines",
            title: String(localized: "Sidebar Group Outlines", comment: "Setting title"))
        static let pinned = SettingKey(
            "tabSidebarPinned", default: false, group: .sidebar, policy: .localByDefault,
            configKey: "tab-sidebar-pinned",
            title: String(localized: "Pin Tab Sidebar", comment: "Setting title"))
        static let translucent = SettingKey(
            "tabSidebarTranslucent", default: true, group: .transparency, policy: .localByDefault,
            configKey: "tab-sidebar-translucent",
            title: String(localized: "Translucent Tab Sidebar", comment: "Setting title"))
        static let dockedWidth = SettingKey(
            "tabSidebar.docked.width", default: 420.0, group: .sidebar, policy: .deviceOnly,
            title: String(localized: "Docked Sidebar Width", comment: "Setting title"))
        static let collapsedGateways = SettingKey(
            "tabSidebarCollapsedGateways", default: [String](), group: .sidebar, policy: .deviceOnly,
            title: String(localized: "Collapsed Gateway Groups", comment: "Setting title"))
        static let collapsedGroups = SettingKey(
            "tabSidebarCollapsedGroups", default: [String](), group: .sidebar, policy: .deviceOnly,
            title: String(localized: "Collapsed Tab Groups", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            autoHideOnSelect.erased, rowLines.erased, textSize.erased, buttonSize.erased, density.erased, agentRowStyle.erased,
            groupOutlines.erased, pinned.erased, translucent.erased,
            dockedWidth.erased, collapsedGateways.erased, collapsedGroups.erased,
        ]
    }

    enum Window {
        static let hideTitleBar = SettingKey(
            "hideWindowTitleBar", default: false, group: .window, policy: .localByDefault,
            configKey: "hide-window-title-bar",
            title: String(localized: "Hide Title Bar", comment: "Setting title"))
        static let tabsInTitlebar = SettingKey(
            "tabsInTitlebarEnabled", default: true, group: .window, policy: .localByDefault,
            configKey: "tabs-in-titlebar-enabled",
            title: String(localized: "Tabs in Title Bar", comment: "Setting title"))
        static let fullScreenMode = SettingKey(
            "fullScreenModeEnabled", default: false, group: .window, policy: .localByDefault,
            configKey: "full-screen-mode-enabled",
            title: String(localized: "Full Screen Mode", comment: "Setting title"))
        static let fullScreenLaunchNoticeDismissed = SettingKey(
            "fullScreenLaunchNoticeDismissed", default: false, group: .window, policy: .deviceOnly,
            title: String(localized: "Full Screen Reminder Dismissed", comment: "Setting title"))
        static let extendUnderHomeIndicator = SettingKey(
            "extendUnderHomeIndicator", default: false, group: .window, policy: .localByDefault,
            configKey: "extend-under-home-indicator",
            title: String(localized: "Extend Under Home Indicator", comment: "Setting title"))
        static let dimInactivePanes = SettingKey(
            "dimInactivePanes", default: true, group: .window,
            configKey: "dim-inactive-panes",
            title: String(localized: "Dim Inactive Panes", comment: "Setting title"))
        static let splitFocusBorderStyle = SettingKey(
            "splitFocusBorderStyle", default: SplitFocusBorderStyle.subtle, group: .window,
            configKey: "split-focus-border-style",
            title: String(localized: "Split Focus Border", comment: "Setting title"))
        static let splitFocusBorderColor = SettingKey(
            "splitFocusBorderColor", default: SplitFocusBorderColor.accent, group: .window,
            configKey: "split-focus-border-color",
            title: String(localized: "Split Border Color", comment: "Setting title"))
        static let splitFocusBorderCustomColor = SettingKey(
            "splitFocusBorderCustomColor", default: "007AFF", group: .window,
            configKey: "split-focus-border-custom-color",
            title: String(localized: "Split Border Custom Color", comment: "Setting title"))
        static let roundedPanes = SettingKey(
            "roundedPanes", default: !SettingsPlatform.isPhone, group: .window, policy: .localByDefault,
            configKey: "rounded-panes",
            title: String(localized: "Rounded Panes", comment: "Setting title"))
        /// The globe at the bottom-right of the terminal that lists the host's
        /// listening TCP ports. Off by default: while it is on, each visible
        /// pane polls the host every few seconds, which is a standing cost the
        /// user should opt into rather than inherit.
        static let showRemotePorts = SettingKey(
            "showRemotePorts", default: false, group: .window, policy: .localByDefault,
            configKey: "show-remote-ports",
            title: String(localized: "Show Remote Ports", comment: "Setting title"))
        static let confirmBeforeClosingPane = SettingKey(
            "confirmBeforeClosingPane", default: false, group: .window,
            configKey: "confirm-before-closing-pane",
            title: String(localized: "Confirm Before Closing Pane", comment: "Setting title"))
        static let confirmBeforeClosingTab = SettingKey(
            "confirmBeforeClosingTab", default: false, group: .window,
            configKey: "confirm-before-closing-tab",
            title: String(localized: "Confirm Before Closing Tab", comment: "Setting title"))
        static let lastWidth = SettingKey(
            "lastWindowWidth", default: 0.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Last Window Width", comment: "Setting title"))
        static let lastHeight = SettingKey(
            "lastWindowHeight", default: 0.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Last Window Height", comment: "Setting title"))
        static let lastOriginX = SettingKey(
            "lastWindowOriginX", default: 0.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Last Window Origin X", comment: "Setting title"))
        static let lastOriginY = SettingKey(
            "lastWindowOriginY", default: 0.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Last Window Origin Y", comment: "Setting title"))
        static let lastHasOrigin = SettingKey(
            "lastWindowHasOrigin", default: false, group: .window, policy: .deviceOnly,
            title: String(localized: "Last Window Has Origin", comment: "Setting title"))
        static let titlebarLeadingInset = SettingKey(
            "titlebarLeadingInset", default: 0.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Titlebar Leading Inset", comment: "Setting title"))
        static let quickSettingsHUDWidth = SettingKey(
            "quickSettings.hud.width", default: 520.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Quick Settings Overlay Width", comment: "Setting title"))
        static let quickSettingsHUDHeight = SettingKey(
            "quickSettings.hud.height", default: 560.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Quick Settings Overlay Height", comment: "Setting title"))
        static let themePickerHUDWidth = SettingKey(
            "themePicker.hud.width", default: 380.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Theme Picker Overlay Width", comment: "Setting title"))
        static let themePickerHUDHeight = SettingKey(
            "themePicker.hud.height", default: 620.0, group: .window, policy: .deviceOnly,
            title: String(localized: "Theme Picker Overlay Height", comment: "Setting title"))
        /// Off leaves connected displays and AirPlay to the system mirror.
        static let externalDisplayEnabled = SettingKey(
            "externalDisplayEnabled", default: true, group: .window, policy: .localByDefault,
            configKey: "external-display",
            title: String(localized: "Use External Display", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            hideTitleBar.erased, tabsInTitlebar.erased, fullScreenMode.erased,
            fullScreenLaunchNoticeDismissed.erased, extendUnderHomeIndicator.erased,
            dimInactivePanes.erased, splitFocusBorderStyle.erased, splitFocusBorderColor.erased, splitFocusBorderCustomColor.erased,
            roundedPanes.erased,
            showRemotePorts.erased,
            confirmBeforeClosingPane.erased, confirmBeforeClosingTab.erased,
            lastWidth.erased, lastHeight.erased, lastOriginX.erased, lastOriginY.erased, lastHasOrigin.erased,
            titlebarLeadingInset.erased, quickSettingsHUDWidth.erased, quickSettingsHUDHeight.erased,
            themePickerHUDWidth.erased, themePickerHUDHeight.erased,
            externalDisplayEnabled.erased,
        ]
    }

    enum Power {
        static let autoSaver = SettingKey(
            "powerAutoSaver", default: true, group: .power, policy: .localByDefault,
            configKey: "power-auto-saver",
            title: String(localized: "Automatic Battery Saver", comment: "Setting title"))
        static let maxRefreshRate = SettingKey(
            "powerMaxRefreshRate", default: PowerManager.RefreshRateSetting.auto, group: .power, policy: .localByDefault,
            configKey: "power-max-refresh-rate",
            title: String(localized: "Maximum Refresh Rate", comment: "Setting title"))
        static let batteryRefreshRate = SettingKey(
            "powerBatteryRefreshRate", default: PowerManager.BatteryRefreshRate.sixty, group: .power, policy: .localByDefault,
            configKey: "power-battery-refresh-rate",
            title: String(localized: "Refresh Rate on Battery", comment: "Setting title"))
        static let alwaysOnDisplayMinutes = SettingKey(
            "alwaysOnDisplayMinutes", default: 0, group: .power, policy: .localByDefault,
            configKey: "always-on-display-minutes", range: 0...31,
            title: String(localized: "Always On Display", comment: "Setting title"))
        static let alwaysOnDisplayEnabledLegacy = SettingKey(
            "alwaysOnDisplayEnabled", default: false, group: .power, policy: .deviceOnly,
            title: String(localized: "Always On Display (legacy)", comment: "Setting title"))
        static let brightnessGain = SettingKey(
            "brightnessGain", default: 1.0, group: .power, policy: .localByDefault,
            configKey: "brightness-gain", range: 1...16,
            title: String(localized: "Brightness Boost", comment: "Setting title"))

        static let all: [AnySettingDefinition] = [
            autoSaver.erased, maxRefreshRate.erased, batteryRefreshRate.erased,
            alwaysOnDisplayMinutes.erased, alwaysOnDisplayEnabledLegacy.erased, brightnessGain.erased,
        ]
    }
}
