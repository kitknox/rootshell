//
//  CodingAgentSettingsView.swift
//  rootshell
//
//  Coding-agent settings: a live preview, the detection switch, what agents
//  add to the tabs, and how they get your attention. Detection runs on every
//  terminal pane regardless of connection type (local shell, SSH, mosh,
//  tmux -CC windows), so this lives under Terminal rather than with the
//  multiplexer settings.
//

import SwiftUI

struct CodingAgentSettingsView: View {
    @Setting(Settings.CodingAgents.detectionEnabled) private var detectionEnabled
    @Setting(Settings.CodingAgents.attentionBadges) private var badgesEnabled

    var body: some View {
        List {
            Section {
                AgentSettingsPreview()
                    // Stands on the page, like the Window and Cursor previews.
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                SettingDescribedToggle(
                    Settings.CodingAgents.detectionEnabled,
                    title: "Detect Coding Agents",
                    description: "Finds agents in any tab by reading its title and screen on this device.",
                    icon: "sparkles.rectangle.stack"
                ) { enabled in
                    AgentAttentionCenter.shared.setDetectionEnabled(enabled)
                }
                .themedRow()

                DetectedAgentMarks()
                    .opacity(detectionEnabled ? 1 : 0.4)
                    .themedRow()
            }

            tabsSection
            attentionSection

            Section {
                NavigationLink {
                    AgentDetectionGuideView()
                        .settingsCloseItem()
                } label: {
                    SettingsHubLabel(icon: "hand.raised", title: Text("How It Works & Privacy"))
                }
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle("Coding Agents")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var tabsSection: some View {
        Section {
            SettingDescribedToggle(
                Settings.CodingAgents.attentionBadges,
                title: "Status Badges",
                description: "Shows which agents and commands are working, waiting for you or done.",
                icon: "circlebadge.fill"
            )
            .themedRow()

            AgentRowStylePicker(icon: "list.bullet.rectangle")
                .disabled(!badgesEnabled)
                .themedRow()

            SettingDescribedToggle(
                Settings.CodingAgents.projectProbes,
                title: "Project & Branch",
                description: "Looks them up with a short read-only command on the agent's computer.",
                icon: "arrow.triangle.branch"
            ) { enabled in
                AgentAttentionCenter.shared.setProjectProbesEnabled(enabled)
            }
            .disabled(!detectionEnabled)
            .themedRow()

            SettingDescribedToggle(
                Settings.CodingAgents.usageTracking,
                title: "Subscription Usage",
                description: "Shows how much of your plan is used, using the agent's own sign-in.",
                icon: "gauge.with.needle"
            ) { enabled in
                AgentUsageCenter.shared.setEnabled(enabled)
            }
            .disabled(!detectionEnabled)
            .themedRow()

            // The Images toolbar key works without detection, so this stays on offer.
            SettingDescribedToggle(
                Settings.CodingAgents.imagePreviews,
                title: "Image Previews",
                description: detectionEnabled
                    ? "Pops up images an agent views or creates. Tap for the gallery."
                    : "The Images toolbar key opens a session's images. Pop-ups need agent detection.",
                icon: "photo.on.rectangle"
            )
            .themedRow()
        } header: {
            SettingGroupHeader("In Your Tabs", group: .codingAgents)
        }
    }

    private var attentionSection: some View {
        Section {
            NotificationPolicyLink(Settings.Notifications.agentPolicy, title: "Notifications",
                                   icon: "bell.and.waves.left.and.right") {
                AgentNotificationPolicyPickerView()
            }
            .disabled(!detectionEnabled)

            #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
            NavigationLink(value: SettingsSearchDestination.liveActivity) {
                SettingsHubLabel(icon: "record.circle", title: Text("Live Activity"),
                                 pin: SettingPinTag(Settings.LiveActivity.agents.erased), value: liveActivitySummary)
            }
            .themedRow()
            .settingContextMenu(Settings.LiveActivity.agents)
            #endif
        } header: {
            Text("When an Agent Needs You")
        } footer: {
            Text("Push notifications from paired computers always show.")
        }
    }

    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
    /// "On" only when the Live Activity shows agents.
    private var liveActivitySummary: String {
        let manager = LiveActivityManager.shared
        guard manager.isEnabled, !manager.isAgentInfoEnabled else { return .settingsOnOff(manager.isEnabled) }
        return String(localized: "Agents Hidden", comment: "Live Activity is on but does not show coding agents")
    }
    #endif
}

/// The logos of every agent detection knows.
private struct DetectedAgentMarks: View {
    /// The manifest also names editors, which the program catalog owns.
    private static let agents = AgentDetectionManifest.bundled.agents.filter {
        $0.kind == .agent && ProgramCatalog.entry(forID: $0.id) == nil && AgentBrandMark.assetName(for: $0.id) != nil
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Self.agents, id: \.id) { agent in
                AgentBrandMark(agentID: agent.id, size: 20)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement()
        .accessibilityLabel(Text("Recognizes \(Self.agents.map(\.displayName).formatted(.list(type: .and)))",
                                 comment: "Accessibility: the coding agents detection knows"))
    }
}

// MARK: - Agent Notification Policy Picker (id=agent-attention)

struct AgentNotificationPolicyPickerView: View {
    var body: some View {
        NotificationPolicyList(
            Settings.Notifications.agentPolicy,
            title: "Agent Notifications",
            footer: "Notifications fire once per confirmed agent event, only for tabs you aren't looking at. Each tab keeps a single notification: a newer status replaces the older one, and opening the tab clears it. Bells never notify and never mark a tab.",
            quoteTitle: "Include the Question",
            quoteFooter: "Quotes what the agent is asking (\"Do you want to make this edit to …?\") in the notification. Turn this off to keep terminal text off the Lock Screen; notifications then show the project, branch, and how long the run took."
        ) { policy in
            Section {
                AgentNotificationSample(policy: policy)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }
}
