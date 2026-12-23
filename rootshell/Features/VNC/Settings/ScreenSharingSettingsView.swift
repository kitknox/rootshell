//
//  ScreenSharingSettingsView.swift
//  rootshell
//
//  Settings → Screen Sharing: links to the input pages over the defaults for
//  new sessions and what they leave on this device.
//

import SwiftUI
import rootshellVNC

struct ScreenSharingSettingsView: View {
    @Setting(Settings.ScreenSharing.pointerModeDefault) private var pointerModeDefault
    @Setting(Settings.ScreenSharing.clipboardSyncDefault) private var clipboardSyncDefault
    @State private var downloadStore = VNCDownloadStore.shared

    var body: some View {
        List {
            Section {
                NavigationLink(value: SettingsSearchDestination.screenSharingPointer) {
                    SettingsHubLabel(icon: "cursorarrow.rays", title: Text("Pointer"),
                                     value: pointerModeDefault.displayName)
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.screenSharingGestures) {
                    SettingsHubLabel(icon: "hand.draw", title: Text("Gestures"))
                }
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.screenSharingKeyboard) {
                    SettingsHubLabel(icon: "keyboard", title: Text("Keyboard"))
                }
                .themedRow()
            } footer: {
                Text("New sessions start with these settings. Use the Screen Sharing menu to change the current one.")
            }

            Section {
                ScreenSharingPickerRow(
                    Settings.ScreenSharing.clipboardSyncDefault,
                    title: "Shared Clipboard",
                    icon: "doc.on.clipboard",
                    options: ScreenSharingClipboardSyncDefault.allCases,
                    label: \.displayName,
                    caption: clipboardCaption
                )
                .themedRow()

                if VNCPictureInPicture.isSupported {
                    SettingDescribedToggle(
                        Settings.ScreenSharing.automaticPictureInPicture,
                        title: "Automatic Picture in Picture",
                        description: "Keeps the remote screen in a view-only window when you switch apps. You can also add a key for it in Toolbar Keys.",
                        icon: "pip.enter"
                    )
                    .themedRow()
                }
            } header: {
                Text("Session")
            }

            Section {
                SettingDescribedToggle(
                    Settings.ScreenSharing.rememberLastScreen,
                    title: "Remember Last Screen",
                    description: "Shown while reconnecting and beside saved profiles. Encrypted, kept only on this device, and deleted when you turn this off.",
                    icon: "photo.on.rectangle",
                    onChange: { enabled in
                        // The store also deletes on its own; this makes it immediate.
                        if !enabled { RemoteScreenSnapshotStore.shared.removeAll() }
                    }
                )
                .themedRow()

                NavigationLink(value: SettingsSearchDestination.screenSharingDownloads) {
                    SettingsHubLabel(icon: "arrow.down.circle", title: Text("Downloads"),
                                     value: downloadsSummary)
                }
                .themedRow()
            } header: {
                Text("On This Device")
            }
        }
        .themedList()
        .task { await downloadStore.refresh() }
        .navigationTitle("Screen Sharing")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.screenSharing]) }
    }

    private var downloadsSummary: String {
        guard downloadStore.hasLoaded else { return "" }
        return downloadStore.downloads.isEmpty
            ? String(localized: "None", comment: "Settings status: none configured")
            : ScreenSharingDownloadsView.size(downloadStore.totalByteCount)
    }

    private var clipboardCaption: LocalizedStringKey {
        switch clipboardSyncDefault {
        case .automatic:
            "On for connections protected by SSH, tssh, VeNCrypt TLS, or Apple ComCryption."
        case .off:
            "Sessions start with the clipboard not shared."
        case .alwaysOn:
            "Also on for unencrypted connections, where others on the network could read what you copy."
        }
    }
}
