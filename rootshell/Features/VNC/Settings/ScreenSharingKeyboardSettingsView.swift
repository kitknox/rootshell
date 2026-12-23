//
//  ScreenSharingKeyboardSettingsView.swift
//  rootshell
//
//  Settings → Screen Sharing → Keyboard: hardware keyboard shortcuts and the
//  keyboard toolbar over a remote screen.
//

import SwiftUI

struct ScreenSharingKeyboardSettingsView: View {
    #if targetEnvironment(macCatalyst)
    /// On Mac this setting has no other use: only remote screens have a toolbar.
    @Setting(Settings.KeyboardToolbar.showWithHardwareKeyboard) private var showKeyboardToolbar
    #endif

    var body: some View {
        List {
            Section {
                SettingDescribedToggle(
                    Settings.ScreenSharing.controlOptionAsCommandDefault,
                    title: "Control+Option as Command",
                    description: "Works with Tab and Shift too. Replaces shortcuts that use Control+Option, including Dictate."
                )
                .themedRow()

                #if targetEnvironment(macCatalyst)
                SettingDescribedToggle(
                    Settings.ScreenSharing.routeReservedShortcutsToVNCDefault,
                    title: "Route Reserved Shortcuts to Remote Computer",
                    description: "Sends rootshell’s keyboard shortcuts, such as Command+T and Command+1, to the remote computer."
                )
                .themedRow()
                #else
                SettingDescribedToggle(
                    Settings.ScreenSharing.routeReservedShortcutsToVNCDefault,
                    title: "Route Reserved Shortcuts to Remote Computer",
                    description: "Sends rootshell’s own keyboard shortcuts to the remote computer."
                )
                .themedRow()
                #endif
            } header: {
                Text("Hardware Keyboard")
            } footer: {
                Text("Command+Shift+M switches shortcut routing for the current session and always stays local.")
            }

            #if !os(visionOS)
            toolbarSection
            #endif
        }
        .themedList()
        .navigationTitle("Keyboard")
        .navigationBarTitleDisplayMode(.inline)
    }

    #if !os(visionOS)
    private var toolbarSection: some View {
        Section {
            #if targetEnvironment(macCatalyst)
            SettingDescribedToggle(
                Settings.KeyboardToolbar.showWithHardwareKeyboard,
                isOn: Binding(
                    get: { showKeyboardToolbar },
                    set: {
                        showKeyboardToolbar = $0
                        NotificationCenter.default.post(name: .keyboardToolbarHardwareSettingChanged, object: nil)
                    }
                ),
                title: "Show Keyboard Toolbar",
                description: "Adds a bar of keys to Screen Sharing and KVM sessions whose connection follows the app setting."
            )
            .themedRow()

            SettingDescribedToggle(
                Settings.ScreenSharing.floatingToolbarDefault,
                title: "Floating Toolbar",
                description: "Puts the bar in glass over the remote screen, where you can drag and fold it away. Turn it off to dock the bar along the bottom."
            )
            .themedRow()

            // Also under Keyboard; here is where a Mac user looks for it.
            NavigationLink(value: SettingsSearchDestination.toolbarKeys) {
                HStack {
                    Text("Toolbar Keys")
                    Spacer()
                    if KeyboardToolbarManager.shared.isCustomized {
                        Text("Customized").settingsSummary()
                    }
                }
            }
            .themedRow()
            #else
            SettingDescribedToggle(
                Settings.ScreenSharing.floatingToolbarDefault,
                title: "Floating Toolbar",
                description: "Puts the toolbar in a glass bar over the remote screen that you can drag and fold away. Turn it off to dock the toolbar to the keyboard."
            )
            .themedRow()
            #endif
        } header: {
            Text("Keyboard Toolbar")
        } footer: {
            #if targetEnvironment(macCatalyst)
            Text("Click and hold the bar's chevron to switch the current session.")
            #else
            Text("Touch and hold the bar's chevron, or the docked toolbar's keyboard key, to switch the current session.")
            #endif
        }
    }
    #endif
}
