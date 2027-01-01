//
//  AgentDetectionGuideView.swift
//  rootshell
//
//  Explains how coding-agent detection works: what it recognizes, what runs
//  on-device, what the tab UI shows, and exactly what the project, image and
//  usage lookups run on connected hosts, read, and keep.
//

import SwiftUI

struct AgentDetectionGuideView: View {
    var body: some View {
        List {
            // MARK: - What It Detects
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recognizes coding agents running in any tab, locally or over SSH.")
                        .font(.subheadline)
                    Text("Claude Code, Codex, GitHub Copilot, Cursor, and more.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("What It Detects")
            }

            // MARK: - How It Works
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "text.viewfinder",
                        title: "On-Device Recognition",
                        description: "Detection reads each pane's title and visible screen on this device. Nothing is installed on the server."
                    )

                    Divider()

                    GuideRow(
                        icon: "power",
                        title: "Zero Overhead When Off",
                        description: "Detect Coding Agents is the master switch. Off, the engine is fully stopped and adds no overhead."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("How It Works")
            }

            // MARK: - What You See
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "timer",
                        title: "Live Tab Status",
                        description: "Tabs show each agent's state: working with elapsed time, needs input, done, or failed."
                    )

                    Divider()

                    GuideRow(
                        icon: "tray.full",
                        title: "Agent Inbox",
                        description: "The tab sidebar becomes an agent inbox with unread states. \"Done\" markers clear when you view the tab."
                    )

                    Divider()

                    GuideRow(
                        icon: "circlebadge.fill",
                        title: "Badges vs. Notifications",
                        description: "Status Badges controls the sidebar dots and cards, for detected work and for progress a terminal reports, even with detection off. Notifications follow their own policy, and push notifications from paired computers always show."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("What You See")
            }

            // MARK: - Project & Branch Lookups
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Project & Branch shows which project and branch each agent is working on. Because your repositories live on the machines you connect to, this runs a short read-only command there, asking tmux for a pane's directory or git for its branch, and only for tabs where an agent was detected.")
                        .font(.subheadline)
                    Text("While an agent remains active, a cached branch may be rechecked after five minutes on the next agent or visibility update. Lookups are batched per host and never open a new authenticated connection.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("Project & Branch Lookups")
            } footer: {
                Text("With the toggle off, no command is sent. The project is then shown only for hosts whose shell reports its directory on its own, and no branch is shown.")
            }

            // MARK: - Image Previews
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "photo.on.rectangle",
                        title: "What You See",
                        description: "When Claude Code, Codex, pi, Oh My Pi or Antigravity views or creates an image, a preview appears in the corner of its pane. Tap it, or use the Images toolbar key, to look through the session's images."
                    )

                    Divider()

                    GuideRow(
                        icon: "terminal",
                        title: "What Runs",
                        description: "A short read-only script on the agent's computer, over the connection the pane already has. It reads the agent's session log when the agent opens an image or finishes a turn, and when you open the gallery."
                    )

                    Divider()

                    GuideRow(
                        icon: "internaldrive",
                        title: "What Is Kept",
                        description: "Images are deleted from this device when the pane closes. In Low Data Mode, those on other computers wait until you open them."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("Image Previews")
            } footer: {
                Text("With the toggle off, nothing is run.")
            }

            // MARK: - Subscription Usage
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    GuideRow(
                        icon: "gauge.with.needle",
                        title: "What You See",
                        description: "How much of your Claude, Codex, GitHub Copilot, Antigravity or Grok allowance is used, at the bottom of the tab sidebar, for agents currently running in a tab."
                    )

                    Divider()

                    GuideRow(
                        icon: "key",
                        title: "Claude, Codex and Copilot",
                        description: "Reads the agent's own sign-in from the connected host and checks usage with its provider from this device, no more than once every 5 to 15 minutes per account depending on the provider."
                    )

                    Divider()

                    GuideRow(
                        icon: "text.page",
                        title: "Oh My Pi, Antigravity and Grok",
                        description: "These are asked for their own usage summary on the host, and their sign-ins are never read. Oh My Pi can be signed in to several providers at once, so every account it reports appears."
                    )

                    Divider()

                    GuideRow(
                        icon: "internaldrive",
                        title: "What Is Kept",
                        description: "Your sign-in is never saved on this device, and nothing is written to the host. Only the usage figures, plan name, account label and their timestamps are kept, so the sidebar can fill in immediately at launch."
                    )
                }
                .padding(.vertical, 4)
                .themedRow()
            } header: {
                Text("Subscription Usage")
            }
        }
        .themedList()
        .navigationTitle("How It Works & Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationView {
        AgentDetectionGuideView()
    }
}
