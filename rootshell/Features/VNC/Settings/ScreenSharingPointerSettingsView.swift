//
//  ScreenSharingPointerSettingsView.swift
//  rootshell
//
//  Settings → Screen Sharing → Pointer: how touches move the remote pointer,
//  how the pointer is drawn, and how a zoomed screen follows it.
//

import SwiftUI

struct ScreenSharingPointerSettingsView: View {
    @Setting(Settings.ScreenSharing.pointerModeDefault) private var pointerModeDefault
    @Setting(Settings.ScreenSharing.pointerSpeed) private var pointerSpeed
    @Setting(Settings.ScreenSharing.cursorRenderingDefault) private var cursorRenderingDefault
    @Setting(Settings.ScreenSharing.panningDefault) private var panningDefault

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    PreviewSegmentedControl<ScreenSharingPointerModeDefault>(
                        title: "Default Pointer Mode",
                        options: [
                            .init(value: .direct, symbol: "hand.point.up.left",
                                  title: ScreenSharingPointerModeDefault.direct.displayName),
                            .init(value: .trackpad, symbol: "rectangle.and.hand.point.up.left",
                                  title: ScreenSharingPointerModeDefault.trackpad.displayName),
                        ],
                        selection: pointerModeDefault,
                        onSelect: { pointerModeDefault = $0 }
                    )
                    .disabled(SettingFileLock.isReadOnly(Settings.ScreenSharing.pointerModeDefault.name))
                    .settingContextMenu(Settings.ScreenSharing.pointerModeDefault)

                    ScreenSharingGestureTable(rows: gestures)
                }
                .padding(.vertical, 6)
                .themedRow()
            } header: {
                HStack(spacing: 6) {
                    Text("Default Mode")
                    SettingPinTag(Settings.ScreenSharing.pointerModeDefault.erased)
                }
            }

            Section {
                ScreenSharingSliderRow(
                    Settings.ScreenSharing.pointerSpeed,
                    title: "Pointer Speed",
                    range: 0.5...3.0,
                    step: 0.25,
                    value: pointerSpeed.formatted(.number.precision(.fractionLength(1...2))) + "×",
                    caption: "Applies to Trackpad mode."
                )
                .themedRow()
            }

            Section {
                ScreenSharingPickerRow(
                    Settings.ScreenSharing.cursorRenderingDefault,
                    title: "Rendering",
                    options: ScreenSharingCursorRenderingDefault.allCases,
                    label: \.displayName,
                    caption: cursorRenderingDefault == .local
                        ? "Draws the Trackpad pointer on this device, sharp at any zoom. Applies to new connections."
                        : "The Mac draws the pointer into the picture, so it moves with the picture rather than your finger. Applies to new connections."
                )
                .themedRow()

                if cursorRenderingDefault == .local {
                    ScreenSharingPickerRow(
                        Settings.ScreenSharing.cursorSizeDefault,
                        title: "Size",
                        options: ScreenSharingCursorSizeDefault.allCases,
                        label: \.displayName
                    )
                    .themedRow()
                }

                SettingDescribedToggle(
                    Settings.ScreenSharing.kvmLocalCursorDefault,
                    title: "KVM Local Cursor",
                    description: "In KVM sessions, draws a dot where your pointer is, ahead of the remote pointer in the video."
                )
                .themedRow()
            } header: {
                Text("Cursor")
            }

            Section {
                Picker("Screen Panning", selection: $panningDefault) {
                    ForEach(ScreenSharingPanningDefault.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(SettingFileLock.isReadOnly(Settings.ScreenSharing.panningDefault.name))
                .settingContextMenu(Settings.ScreenSharing.panningDefault)
                .themedRow()
            } header: {
                HStack(spacing: 6) {
                    Text("Screen Panning")
                    SettingPinTag(Settings.ScreenSharing.panningDefault.erased)
                }
            } footer: {
                Text("When a zoomed-in screen moves to follow the pointer.")
            }
        }
        .themedList()
        .navigationTitle("Pointer")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The same gestures in the same order for both modes, so switching shows what changes.
    private var gestures: [ScreenSharingGestureTable.Row] {
        let trackpad = pointerModeDefault == .trackpad
        return [
            .init("Tap", "Click"),
            .init("Double-tap", "Double-click"),
            .init("Two-finger tap", "Right-click"),
            .init("Drag", trackpad ? "Move the pointer" : "Scroll"),
            .init("Hold, then drag", "Drag items"),
            .init("Two-finger drag", trackpad ? "Scroll" : "Pan the screen"),
            .init("Pinch", "Zoom"),
        ]
    }
}
