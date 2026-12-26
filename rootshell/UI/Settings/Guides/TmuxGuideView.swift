//
//  TmuxGuideView.swift
//  rootshell
//
//  Explains session discovery, control mode (gateway tab, auto-hide, tab
//  shortcuts), Tab Exposé and zmx's detach key and attach-or-create
//  behaviour, and shows the recommended ~/.tmux.conf lines, so the
//  Multiplexers screens can stay short.
//

import SwiftUI

struct TmuxGuideView: View {
    private static let recommendedConfig = """
        set -g mouse on
        set -g set-titles on
        set -g set-titles-string '#T'
        """

    var body: some View {
        List {
            // MARK: - Session Discovery
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "network",
                        title: "Automatic",
                        description: "rootshell looks for sessions after an SSH connection opens. It skips connections that start a multiplexer, run a launch or remote command, or resume a session."
                    )

                    Divider()

                    GuideRow(
                        icon: "magnifyingglass",
                        title: "Any Time",
                        description: "Discover Sessions in the terminal's context menu works even when automatic discovery is off. It checks every multiplexer that has Discover Sessions on."
                    )

                    Divider()

                    GuideRow(
                        icon: "rectangle.grid.2x2",
                        title: "Tab Exposé",
                        description: "On a tab attached to tmux, zellij or herdr, Tab Exposé shows that session's tabs with live previews, read over the tab's own connection. Swipe sideways for your app tabs."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("Sessions")
            }

            // MARK: - Control Mode
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "rectangle.stack",
                        title: "Gateway Tab",
                        description: "Attaching with tmux -CC keeps a gateway tab for the tmux client itself. Each tmux window opens as its own tab. herdr control mode keeps your shell in the gateway tab and shows agent status in the sidebar."
                    )

                    Divider()

                    GuideRow(
                        icon: "eye.slash",
                        title: "Auto-hide Gateway",
                        description: "When enabled, the gateway tab hides once the session's windows appear and returns when you detach. A hidden gateway always keeps at least one visible window tab."
                    )

                    Divider()

                    GuideRow(
                        icon: "command",
                        title: "Tab Shortcuts",
                        description: "Multiplexer Close Tab Action sets what ⌘W or the tab's ✕ does on a tmux -CC or herdr control-mode tab. New Tab Action sets what ⌘T does while attached. Outside tmux, ⌘T always opens a local shell."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("Control Mode")
            }

            // MARK: - zmx
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "arrow.right.square",
                        title: "Detaching",
                        description: "Press ctrl+\\ to detach from a zmx session and return to the shell. Set ZMX_NO_DETACH_KEY=1 on the host to disable that key if it conflicts with something you use."
                    )

                    Divider()

                    GuideRow(
                        icon: "plus.square.on.square",
                        title: "Attach or Create",
                        description: "zmx attach joins the session if it exists and creates it otherwise, so auto-start never fails on a fresh host. There is no unnamed default session, so a name is always used — \"main\" unless you set another."
                    )

                    Divider()

                    GuideRow(
                        icon: "arrow.up.left.and.arrow.down.right",
                        title: "Resizing",
                        description: "A zmx session has one size shared by every attached client, and the last client to type sets it. Attaching from rootshell will reflow the session for anyone else attached as soon as you type. This is how zmx works, not a rootshell limitation."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("zmx")
            }

            // MARK: - Recommended Configuration
            Section {
                Text("Add these lines to enable mouse support and pass window titles through to rootshell tab titles.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .themedRow()

                GuideCodeBlock(title: "~/.tmux.conf", code: Self.recommendedConfig)
                .themedRow()
            } header: {
                Text("Recommended Configuration")
            } footer: {
                Text("Add to ~/.tmux.conf on the remote host.")
            }
        }
        .themedList()
        .navigationTitle("Multiplexer Tips")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationView {
        TmuxGuideView()
    }
}
