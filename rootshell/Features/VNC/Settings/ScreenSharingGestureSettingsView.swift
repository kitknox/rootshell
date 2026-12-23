//
//  ScreenSharingGestureSettingsView.swift
//  rootshell
//
//  Settings → Screen Sharing → Gestures: three-finger swipes, held mouse
//  buttons, and the swipes that switch rootshell's own tabs and panes.
//

import SwiftUI
import UIKit

struct ScreenSharingGestureSettingsView: View {
    @Setting(Settings.ScreenSharing.touchHoldDelay) private var touchHoldDelay
    @Setting(Settings.ScreenSharing.fourFingerNavigation) private var fourFingerNavigation

    var body: some View {
        List {
            Section {
                swipePicker("Swipe Up", Settings.ScreenSharing.swipeUpAction)
                swipePicker("Swipe Down", Settings.ScreenSharing.swipeDownAction)
                swipePicker("Swipe Left", Settings.ScreenSharing.swipeLeftAction)
                swipePicker("Swipe Right", Settings.ScreenSharing.swipeRightAction)
            } header: {
                Text("Three-Finger Swipes")
            } footer: {
                Text("Sends the Mac keyboard shortcut for each action. Choose Off for computers that are not Macs.")
            }

            Section {
                ScreenSharingGestureTable(rows: [
                    .init("Three-finger tap", "Middle-click"),
                    .init("Hold two fingers, then drag", "Right-drag"),
                    .init("Hold three fingers, then drag", "Middle-drag"),
                ])
                .padding(.vertical, 4)
                .themedRow()

                ScreenSharingSliderRow(
                    Settings.ScreenSharing.touchHoldDelay,
                    title: "Hold Delay",
                    range: 0.15...1.0,
                    step: 0.05,
                    value: String(localized: "\(touchHoldDelay.formatted(.number.precision(.fractionLength(2)))) s",
                                  comment: "Screen Sharing hold delay in seconds"),
                    caption: "How long fingers rest before a button goes down, one-finger drags included."
                )
                .themedRow()

                SettingDescribedToggle(
                    Settings.ScreenSharing.showsHeldButton,
                    title: "Show Held Button",
                    description: "Names the mouse button on screen while it is held."
                )
                .themedRow()
            } header: {
                Text("Mouse Buttons")
            }

            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            Section {
                SettingDescribedToggle(
                    Settings.ScreenSharing.fourFingerNavigation,
                    title: "Use Four Fingers",
                    description: "Switch tabs and panes with four fingers, leaving every three-finger swipe to the remote computer."
                )
                .themedRow()
            } header: {
                Text("Tab and Pane Swipes")
            } footer: {
                if !fourFingerNavigation {
                    Text("While this is off, three-finger swipes switch tabs or panes only in directions set to Off above.")
                } else if UIDevice.current.userInterfaceIdiom == .pad {
                    Text("On iPad, a four-finger swipe switches apps unless Four & Five Finger Gestures is turned off in the Settings app under Multitasking & Gestures.")
                }
            }
            #endif
        }
        .themedList()
        .navigationTitle("Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func swipePicker(_ title: LocalizedStringKey, _ key: SettingKey<ScreenSharingSwipeAction>) -> some View {
        ScreenSharingPickerRow(key, title: title, options: ScreenSharingSwipeAction.allCases, label: \.displayName)
            .themedRow()
    }
}
