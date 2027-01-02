//
//  SettingsTerminalSection.swift
//  rootshell
//
//  Settings → Terminal: keyboard, tabs, gestures, session, agents, shell
//  and program links.
//

import RootshellEffects
import SwiftUI

struct SettingsTerminalSection: View {
    @Setting(Settings.Keyboard.swapCommandOption) private var swapCommandOption
    @Setting(Settings.Keyboard.writingAssistance) private var writingAssistance
    @Setting(Settings.Keyboard.spaceCursorSpeed) private var spaceCursorSpeed
    @Setting(Settings.Dictation.enabled) private var dictationEnabled
    @Setting(Settings.Prompt.useStarship) private var useStarshipPrompt
    @Setting(Settings.Prompt.starshipTheme) private var starshipTheme
    @Setting(Settings.Prompt.customUsername) private var customUsername
    @Setting(Settings.Locale.mode) private var localeMode
    @Setting(Settings.Privacy.geoProviderType) private var geoProviderType
    @Setting(Settings.Locale.custom) private var customLocale
    @Setting(Settings.Terminal.terminalTypeLocal) private var localTerm
    @Setting(Settings.Terminal.terminalTypeRemote) private var remoteTerm
    @Setting(Settings.Gestures.lineScrollback) private var lineScrollbackEnabled
    @Setting(Settings.CodingAgents.detectionEnabled) private var agentDetectionEnabled
    @Setting(Settings.Notifications.taskDetection) private var taskDetectionEnabled
    #if targetEnvironment(macCatalyst)
    #if STANDALONE
    // Read only to redraw the summary; the value itself comes from LocalShellSettings.
    @Setting(Settings.Terminal.localShellCommand) private var localShellCommand
    #endif
    #else
    @Setting(Settings.Gestures.scrollMode) private var scrollModeEnabled
    @Setting(Settings.KeyboardToolbar.hideInScrollback) private var hideInScrollback
    @Setting(Settings.KeyboardToolbar.hideInFullScreenApps) private var hideInFullScreenApps
    @Setting(Settings.Gestures.twoFingerLongPressDuration) private var twoFingerLongPressDuration
    @Setting(Settings.Gestures.trackpadCursorScrollStripWidth) private var trackpadCursorScrollStripWidth
    @Setting(Settings.Gestures.touchScrollSpeed) private var touchScrollSpeed
    @ObservedObject var bookmarkedLocationsManager = BookmarkedLocationsManager.shared
    #endif

    var body: some View {
        List {
            keyboardSections
            tabsSection
            gesturesSection
            sessionSection
            agentsSection
            shellSection
            programLinksSection
            imageFilesSection
        }
        .themedList()
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Keyboard

    // Mac has no on-screen keyboard, so everything stays in one section there.
    @ViewBuilder
    private var keyboardSections: some View {
        #if targetEnvironment(macCatalyst)
        Section {
            dictationRow
            toolbarKeysRow
            shortcutRows
        } header: {
            Text("Keyboard")
        }
        #else
        Section {
            #if !os(visionOS)
            NavigationLink(value: SettingsSearchDestination.touchKeyboard) {
                Label("Terminal Keyboard", systemImage: "keyboard.badge.ellipsis")
            }
            .themedRow()
            #endif
            dictationRow
            toolbarKeysRow
            onScreenKeyboardRows
        } header: {
            Text("On-Screen Keyboard")
        }

        Section {
            #if !os(visionOS)
            SettingDescribedToggle(
                Settings.KeyboardToolbar.showWithHardwareKeyboard,
                title: "Show Toolbar with Hardware Keyboard",
                description: "Keep the toolbar docked at the bottom of the screen while a hardware keyboard is connected.",
                icon: "keyboard.badge.ellipsis"
            ) { _ in
                NotificationCenter.default.post(name: .keyboardToolbarHardwareSettingChanged, object: nil)
            }
            .themedRow()
            #endif
            shortcutRows
        } header: {
            Text("Keys & Shortcuts")
        }
        #endif
    }

    @ViewBuilder
    private var dictationRow: some View {
        #if canImport(FluidAudio) && !CHINA_BUILD
        NavigationLink(value: SettingsSearchDestination.dictation) {
            SettingsHubLabel(icon: "mic", title: Text("Dictation"), pin: SettingPinTag(group: .dictation),
                             value: .settingsOnOff(dictationEnabled))
        }
        .themedRow()
        .settingGroupContextMenu(.dictation)
        #endif
    }

    // On Mac this edits the Screen Sharing and KVM toolbars, its only ones.
    private var toolbarKeysRow: some View {
        NavigationLink(value: SettingsSearchDestination.toolbarKeys) {
            SettingsHubLabel(icon: "keyboard", title: Text("Toolbar Keys"), pin: SettingPinTag(group: .keyboardToolbar)) {
                if KeyboardToolbarManager.shared.isCustomized {
                    Text("Customized").settingsSummary()
                }
            }
        }
        .themedRow()
        .settingGroupContextMenu(.keyboardToolbar)
    }

    #if !targetEnvironment(macCatalyst)
    /// How the keyboard and toolbar come and go, then typing aids.
    @ViewBuilder
    private var onScreenKeyboardRows: some View {
        #if !os(visionOS)
        SettingDescribedToggle(
            Settings.KeyboardToolbar.persistent,
            title: "Persistent Toolbar",
            description: "Keep the toolbar visible when the on-screen keyboard is dismissed. Tap the terminal to bring the keyboard back.",
            icon: "arrow.up.and.down.text.horizontal"
        )
        .themedRow()

        SettingDescribedToggle(
            Settings.KeyboardToolbar.hideInScrollback,
            title: "Hide Keyboard in Scrollback",
            description: "Slide the docked keyboard and toolbar down as you scroll. Tap the terminal or keyboard area to return to the live prompt.",
            icon: "keyboard.chevron.compact.down",
            isNew: true
        )
        .themedRow()

        if hideInScrollback {
            SettingDescribedToggle(
                Settings.KeyboardToolbar.resizeGridInScrollback,
                title: "Resize Grid with Keyboard",
                description: "Add terminal rows when the keyboard slides away and remove them when it returns. Running programs may redraw.",
                icon: "arrow.up.and.down.square"
            )
            .themedRow()

            SettingDescribedToggle(
                Settings.KeyboardToolbar.hideInFullScreenApps,
                title: "Hide Keyboard in Full-Screen Apps",
                description: "Swipe down to hide the keyboard and tap to bring it back. The app also receives the tap, and the grid always resizes.",
                icon: "rectangle.expand.vertical"
            )
            .themedRow()

            if hideInFullScreenApps {
                SettingDescribedToggle(
                    Settings.KeyboardToolbar.fullScreenSwipeOnlyHides,
                    title: "First Swipe Only Hides Keyboard",
                    description: "The swipe that hides the keyboard doesn't scroll the full-screen app. Swipe again to scroll.",
                    icon: "hand.draw",
                    isNew: true
                )
                .themedRow()
            }

            SettingDescribedToggle(
                Settings.KeyboardToolbar.hideInAllTerminals,
                title: "Hide Keyboard in All Terminals",
                description: "After a swipe hides the keyboard, keep it hidden in every tab and pane of the window until you tap a terminal.",
                icon: "rectangle.on.rectangle",
                isNew: true
            )
            .themedRow()
        }
        #endif

        SettingDescribedToggle(
            Settings.Keyboard.doubleSpaceForPeriod,
            title: "\"\u{200B}.\u{200B}\" Shortcut",
            description: "Double-tap Space on the on-screen keyboard to insert a period followed by a space.",
            icon: "character.cursor.ibeam"
        )
        .themedRow()

        #if !os(visionOS)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "arrow.left.and.right")
                Text("Cursor Speed")
                Spacer()
                Text(spaceCursorSpeedValue.wrappedValue.formatted(.number.precision(.fractionLength(0...2))) + "×")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .settingRow(Settings.Keyboard.spaceCursorSpeed)
            Slider(value: spaceCursorSpeedValue, in: 0.5...3, step: 0.25) {
                Text("Cursor Speed")
            }
            Text("Hold Space on the on-screen keyboard and drag to move the cursor. Drag faster to move farther. Cursor Speed sets how far each drag moves, on the Terminal Keyboard and on Apple's.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .themedRow()
        #endif

        Picker(selection: $writingAssistance) {
            ForEach(TerminalWritingAssistanceMode.allCases, id: \.self) { mode in
                Text(mode.title).tag(mode)
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: TerminalWritingAssistanceMode.toolbarIcon)
                Text("Writing Assistance")
                    .layoutPriority(1)
                SettingPinTag(Settings.Keyboard.writingAssistance.erased)
            }
        }
        .pickerStyle(.menu)
        .themedRow()
        .settingContextMenu(Settings.Keyboard.writingAssistance)

        Text("Assists direct typing with the on-screen keyboard. Corrections are applied only while recent input can be safely tracked.")
            .settingsCaption()
    }

    private var spaceCursorSpeedValue: Binding<Double> {
        Binding(
            get: { TerminalTouchKeyboardModel.cursorSpeed(spaceCursorSpeed) },
            set: { spaceCursorSpeed = $0 }
        )
    }
    #endif

    /// Shortcuts, key repeat and modifier keys, for any keyboard.
    @ViewBuilder
    private var shortcutRows: some View {
        NavigationLink(value: SettingsSearchDestination.keyboardShortcuts) {
            SettingsHubLabel(icon: "command", title: Text("Keyboard Shortcuts"), pin: SettingPinTag(group: .keybinds)) {
                Text("\(KeybindManager.shared.userOverrides.count) custom").settingsSummary()
            }
        }
        .themedRow()
        .settingGroupContextMenu(.keybinds)

        NavigationLink(value: SettingsSearchDestination.keyRepeat) {
            SettingsHubLabel(icon: "repeat", title: Text("Key Repeat"))
        }
        .themedRow()

        NavigationLink(value: SettingsSearchDestination.modTap) {
            ModTapSettingsLabel()
        }
        .themedRow()
        .settingContextMenu(Settings.Keybinds.modTapRules)

        SettingToggle(Settings.Keyboard.swapCommandOption, title: "Swap Command and Option", icon: "arrow.left.arrow.right")
            .themedRow()

        if swapCommandOption {
            VStack(alignment: .leading, spacing: 4) {
                Text("In the terminal, ⌘ sends Alt/Meta and ⌥ runs Command shortcuts, including ⌥C to copy a selection and ⌥V to paste. Mod-Tap uses the swapped keys.")
                #if targetEnvironment(macCatalyst)
                Text("⌘Tab and ⌘. stay on Command. Quit, Hide and Minimize lose their default keyboard shortcuts while the terminal is focused.")
                #else
                Text("System shortcuts such as ⌘Tab and ⌘H on iPad stay on Command.")
                #endif
            }
            .settingsCaption()
        } else {
            OptionKeyAsAltPicker()
                .themedRow()
        }
    }

    // MARK: - Tabs

    private var tabsSection: some View {
        Section {
            NewTabActionSettingsRow()

            MultiplexerTabCloseActionSettingsRow()

            SettingDescribedToggle(
                Settings.Window.confirmBeforeClosingTab,
                title: "Confirm Before Closing Tab",
                description: "Ask before ⌘W on a tab's last pane, the tab's ✕, or Close Tab closes a tab.",
                icon: "questionmark.square"
            )
            .themedRow()

            SettingDescribedToggle(
                Settings.Window.confirmBeforeClosingPane,
                title: "Confirm Before Closing Pane",
                description: "Ask before ⌘W, or a custom Close Tab/Split shortcut, closes one pane in a multi-pane layout.",
                icon: "rectangle.split.2x1"
            )
            .themedRow()
        } header: {
            Text("Tabs")
        } footer: {
            Text("The tab-bar + always opens Connections. tmux -CC and herdr control-mode tabs follow the Multiplexer Close Tab Action instead of the tab confirmation; choose Ask Each Time to confirm those.")
        }
    }

    // MARK: - Gestures

    private var gesturesSection: some View {
        Section {
            NavigationLink(value: SettingsSearchDestination.gestureHelp) {
                SettingsHubLabel(icon: "hand.tap", title: Text("Gesture Help"))
            }
            .themedRow()

            NavigationLink(value: SettingsSearchDestination.swipeGestures) {
                SettingsHubLabel(icon: "hand.draw", title: Text("Swipe Gestures"),
                                 pin: SettingPinTag(Settings.Gestures.swipeBindings.erased)) {
                    if SwipeGestureManager.shared.isCustomized {
                        Text("Customized").settingsSummary()
                    }
                }
            }
            .themedRow()
            .settingContextMenu(Settings.Gestures.swipeBindings)

            #if !os(visionOS)
            SettingDescribedToggle(
                Settings.Gestures.tabExposeGesture,
                title: "Pull Down for Tab Exposé",
                description: UIDevice.current.userInterfaceIdiom == .phone
                    ? "Swipe down from the tab bar to show live previews of your tabs. Two fingers also work from above the terminal."
                    : "Swipe down from the tab bar (one finger, two fingers, or trackpad scroll) to show live previews of your tabs.",
                icon: "rectangle.stack"
            )
            .themedRow()
            #endif

            SettingDescribedToggle(
                Settings.Gestures.equalizeFromDivider,
                title: "Equalize Panes from Divider",
                description: SettingsPlatform.isCatalyst
                    ? "Double-click a divider between split panes to give the panes equal sizes."
                    : "Double-tap a divider between split panes to give the panes equal sizes. Turn off if it happens by accident.",
                icon: "rectangle.split.2x2"
            )
            .themedRow()

            #if !targetEnvironment(macCatalyst)
            touchGestureRows
            #endif
        } header: {
            SettingGroupHeader("Gestures", group: .gestures)
        }
    }

    #if !targetEnvironment(macCatalyst)
    /// Mouse capture, two-finger long press, the trackpad strip and scroll speed.
    @ViewBuilder
    private var touchGestureRows: some View {
        SettingDescribedToggle(
            Settings.Gestures.mouseCaptureByDefault,
            title: "Let Apps Capture the Mouse",
            description: "When off, new panes start with mouse capture off, so touch selects text even in apps like vim or tmux. Toggle Mouse Capture turns it on for one pane.",
            icon: "computermouse"
        )
        .themedRow()

        Picker(selection: touchModeBinding($twoFingerLongPressDuration)) {
            ForEach(TwoFingerLongPressSetting.options) { option in
                Text(option.label).tag(option.value)
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "hand.point.up.left")
                Text("Two-Finger Long Press")
            }
            .settingRow(Settings.Gestures.twoFingerLongPressDuration)
        }
        .pickerStyle(.menu)
        .themedRow()

        Text("Two-finger long press opens the new connection sheet. Increase the duration to avoid accidental triggers, or turn it off.")
            .settingsCaption()

        Picker(selection: touchModeBinding($trackpadCursorScrollStripWidth)) {
            ForEach(TrackpadCursorScrollStripSetting.options) { option in
                Text(option.label).tag(option.value)
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "arrow.up.and.down")
                Text("Trackpad Scroll Strip")
            }
            .settingRow(Settings.Gestures.trackpadCursorScrollStripWidth)
        }
        .pickerStyle(.menu)
        .themedRow()

        Text("While the trackpad cursor is on, slide one finger along the right edge of the terminal to scroll. A faint band marks the strip.")
            .settingsCaption()

        if trackpadCursorScrollStripWidth > 0 {
            SettingDescribedToggle(
                Settings.Gestures.trackpadCursorScrollStripNatural,
                title: "Natural Strip Scrolling",
                description: "The content follows your finger. Turn off to scroll like older laptop trackpads: slide up to scroll up.",
                icon: "arrow.up.arrow.down"
            )
            .themedRow()
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "gauge.with.dots.needle.67percent")
                Text("Scroll Speed")
                Spacer()
                Text(touchScrollSpeed.formatted(.number.precision(.fractionLength(0...2))) + "×")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .settingRow(Settings.Gestures.touchScrollSpeed)
            Slider(value: $touchScrollSpeed, in: TouchScrollSpeedSetting.range, step: TouchScrollSpeedSetting.step) {
                Text("Scroll Speed")
            }
        }
        .themedRow()

        SettingDescribedToggle(
            Settings.Gestures.touchScrollAcceleration,
            title: "Scroll Acceleration",
            description: "Fast swipes scroll farther than slow ones, up to four times as far.",
            icon: "hare"
        )
        .themedRow()

        Text("Scroll Speed sets how far a touch scroll moves in apps that use the mouse, like tmux, vim, and less: Scroll Mode, two-finger scrolls, and the trackpad scroll strip. Shell scrollback still follows your finger.")
            .settingsCaption()
    }
    #endif

    /// Terminal views read touch settings when told the mode changed.
    private func touchModeBinding<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                binding.wrappedValue = newValue
                NotificationCenter.default.post(name: .touchModeChanged, object: nil)
            }
        )
    }

    // MARK: - Session

    private var sessionSection: some View {
        Section {
            SettingToggle(Settings.SessionRestore.sessionPersistence, title: "Restore Sessions on Launch", icon: "arrow.counterclockwise")
                .themedRow()

            SettingToggle(Settings.SessionRestore.animation, title: "Animate Returning Sessions", icon: "arrow.up.and.down.and.sparkles")
                .themedRow()

            SettingToggle(Settings.SessionRestore.scrollbackPersistence, title: "Persist Scrollback History", icon: "clock.arrow.circlepath") { newValue in
                if !newValue {
                    ScrollbackPersistenceManager.shared.removeAllScrollbackFiles()
                }
            }
            .themedRow()

            #if targetEnvironment(macCatalyst)
            SettingToggle(Settings.SessionRestore.localShellHistory, title: "Restore Local Shell History", icon: "terminal")
                .themedRow()
            Text("New zsh, Bash, and fish shells keep a local history file for each pane. Reopening a tab or restoring a session brings back its commands for Up Arrow and history search. Turn this off and restart to remove saved pane histories.")
                .settingsCaption()
            #endif
        } header: {
            SettingGroupHeader("Session", group: .sessionRestore)
        }
    }

    // MARK: - Agents & Commands

    // Detection covers every tab type, so this belongs with the
    // terminal settings rather than with the multiplexers.
    private var agentsSection: some View {
        Section("Agents & Commands") {
            NavigationLink(value: SettingsSearchDestination.codingAgents) {
                SettingsHubLabel(icon: "sparkles.rectangle.stack", title: Text("Coding Agents"),
                                 pin: SettingPinTag(group: .codingAgents), value: .settingsOnOff(agentDetectionEnabled))
            }
            .themedRow()
            .settingGroupContextMenu(.codingAgents)

            NavigationLink(value: SettingsSearchDestination.taskDetection) {
                SettingsHubLabel(icon: "clock.badge.checkmark", title: Text("Command Detection"),
                                 pin: SettingPinTag(group: .notifications), value: .settingsOnOff(taskDetectionEnabled))
            }
            .themedRow()
            .settingGroupContextMenu(.notifications)
        }
    }

    // MARK: - Shell

    private var shellSection: some View {
        Section {
            #if targetEnvironment(macCatalyst)
            lineScrollingRows
            localeRow
            terminalTypeRow
            #if STANDALONE
            localShellRow
            #endif
            geolocationRow
            #else
            NavigationLink(value: SettingsSearchDestination.promptAndUsername) {
                SettingsHubLabel(icon: "person.text.rectangle", title: Text("Prompt & Username"), pin: SettingPinTag(group: .prompt)) {
                    if useStarshipPrompt {
                        PromptThemePreview(theme: starshipTheme, compact: true)
                    }
                    SettingsSummaryText(value: customUsername.isEmpty ? NSUserName() : customUsername)
                }
            }
            .themedRow()
            .settingGroupContextMenu(.prompt)

            NavigationLink(value: SettingsSearchDestination.bookmarkedLocations) {
                SettingsHubLabel(icon: "bookmark", title: Text("Bookmarked Locations"),
                                 value: bookmarkedLocationsManager.locations.isEmpty
                                    ? String(localized: "None", comment: "Bookmarked locations: none saved")
                                    : "\(bookmarkedLocationsManager.locations.count)")
            }
            .themedRow()

            localeRow
            terminalTypeRow
            #if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
            NavigationLink(value: SettingsSearchDestination.developerTools) {
                Label("Developer Tools", systemImage: "hammer")
            }
            .themedRow()
            #endif
            geolocationRow

            SettingToggle(Settings.Gestures.scrollMode, title: "Scroll Mode", icon: "hand.draw") { _ in
                NotificationCenter.default.post(name: .touchModeChanged, object: nil)
            }
            .themedRow()

            lineScrollingRows

            if scrollModeEnabled {
                Text("Single finger scrolls. Long press to click or select text. Two-finger tap for menu.")
                    .settingsCaption()
            } else {
                Text("Single finger selects text. Two fingers to scroll. Long press for menu.")
                    .settingsCaption()
            }
            #endif
        } header: {
            Text("Shell")
        }
    }

    @ViewBuilder
    private var lineScrollingRows: some View {
        SettingToggle(Settings.Gestures.lineScrollback, title: "Use Line Scrolling", icon: "line.3.horizontal") { _ in
            NotificationCenter.default.post(name: .touchModeChanged, object: nil)
        }
        .themedRow()

        if !lineScrollbackEnabled {
            SettingToggle(Settings.Gestures.rubberBandScrollback, title: "Rubber Band Scrolling", icon: "arrow.up.arrow.down") { _ in
                NotificationCenter.default.post(name: .touchModeChanged, object: nil)
            }
            .themedRow()
        }
    }

    private var localeRow: some View {
        NavigationLink(value: SettingsSearchDestination.locale) {
            SettingsHubLabel(icon: "globe", title: Text("Locale"), pin: SettingPinTag(group: .locale), value: localeSummary)
        }
        .themedRow()
        .settingGroupContextMenu(.locale)
    }

    private var localeSummary: String {
        switch localeMode {
        case .auto:
            return LocaleHelper.posixLocale
        case .none:
            return String(localized: "Don't Send", comment: "Locale setting: disabled")
        case .custom:
            return customLocale.isEmpty
                ? String(localized: "Don't Send", comment: "Locale setting: disabled")
                : customLocale
        }
    }

    private var geolocationRow: some View {
        NavigationLink(value: SettingsSearchDestination.ipGeolocation) {
            SettingsHubLabel(icon: "location", title: Text("IP Geolocation"),
                             pin: SettingPinTag(Settings.Privacy.geoProviderType.erased),
                             value: GeoProviderType.availableProvider(for: geoProviderRawValue).displayName)
        }
        .themedRow()
        .settingContextMenu(Settings.Privacy.geoProviderType)
    }

    /// Unset falls back to `GeoProviderType.defaultProvider`, which can differ from the registry default.
    private var geoProviderRawValue: String? {
        _geoProviderType.isUserSet ? geoProviderType.rawValue : nil
    }

    private var terminalTypeRow: some View {
        NavigationLink(value: SettingsSearchDestination.terminalType) {
            SettingsHubLabel(icon: "character.cursor.ibeam", title: Text("Terminal Type"),
                             pin: SettingPinTag(group: .terminal), value: terminalTypeSummary)
        }
        .themedRow()
        .settingGroupContextMenu(.terminal)
    }

    /// One value when both scopes agree, otherwise "<local> / <remote>".
    ///
    /// Resolves the stored strings so an invalid custom entry shows what will
    /// actually be sent rather than what was typed.
    private var terminalTypeSummary: String {
        let local = TerminalTypeSettings.resolved(localTerm, fallingBackTo: TerminalTypeSettings.localFallback)
        let remote = TerminalTypeSettings.resolved(remoteTerm)
        return local == remote ? local : "\(local) / \(remote)"
    }

    #if STANDALONE && targetEnvironment(macCatalyst)
    private var localShellRow: some View {
        NavigationLink(value: SettingsSearchDestination.localShell) {
            SettingsHubLabel(icon: "apple.terminal", title: Text("Local Shell"), pin: SettingPinTag(group: .terminal)) {
                Text(localShellSummary)
                    .settingsSummary()
                    .truncationMode(.middle)
            }
        }
        .themedRow()
        .settingGroupContextMenu(.terminal)
    }

    /// Resolves the stored string so the summary shows what will really launch
    /// rather than what was typed.
    private var localShellSummary: String {
        LocalShellSettings.resolved(localShellCommand)
            ?? String(localized: "Login Shell",
                      comment: "Local shell setting: use the login shell from the passwd database")
    }
    #endif

    // MARK: - Images from Files

    private var imageFilesSection: some View {
        Section {
            SettingToggle(Settings.Terminal.imageFilesLocal,
                          title: "Local Panes", icon: "photo")
                .themedRow()
            SettingToggle(Settings.Terminal.imageFilesRemote,
                          title: "Remote Panes", icon: "network")
                .themedRow()
            imageFilesCaption
                .settingsCaption()
        } header: {
            Text("Load Images from Files")
        }
    }

    private var imageFilesCaption: Text {
        #if targetEnvironment(macCatalyst)
        Text("Let programs show an image by naming a file or shared memory on this Mac instead of sending it. Any program or host in an allowed pane can then check which files exist here, and delete temporary image files and shared memory. That includes a host you reach by typing ssh in a local shell. Most programs send the image when this is off.")
        #else
        Text("Let programs show an image by naming a file or shared memory on this device instead of sending it. Any program or host in an allowed pane can then check which files exist here, and delete temporary image files and shared memory. Most programs send the image when this is off.")
        #endif
    }

    // MARK: - Program Links

    private var programLinksSection: some View {
        Section {
            SettingToggle(Settings.Terminal.openLinksFromPrograms,
                          title: "Open Links from Programs", icon: "link")
                .themedRow()
            Text("Let programs open web links in this device's browser using iTerm2's OpenURL sequence (OSC 1337). For Mosh and tmux -CC, use the rootshell-open-clipboard helper.")
                .settingsCaption()
        } header: {
            Text("Program Links")
        }
    }
}
