//
//  NotificationPolicyViews.swift
//  rootshell
//
//  The row that opens a notification policy, and the page behind it. Agents
//  and commands keep separate policies but choose them the same way.
//

import SwiftUI

/// A policy the shared row and page can offer.
protocol NotificationPolicyOption: SettingValue, CaseIterable, Hashable where AllCases == [Self] {
    static var off: Self { get }
    var displayName: String { get }
    var detail: String { get }
    var iconName: String { get }
}

extension AgentNotificationPolicy: NotificationPolicyOption {}
extension TaskNotificationPolicy: NotificationPolicyOption {}

/// Opens a policy page, with the current policy at the trailing edge.
struct NotificationPolicyLink<Policy: NotificationPolicyOption, Destination: View>: View {
    private let key: SettingKey<Policy>
    private let title: LocalizedStringKey
    private let icon: String
    private let destination: Destination
    @Setting private var policy: Policy

    init(_ key: SettingKey<Policy>, title: LocalizedStringKey, icon: String,
         @ViewBuilder destination: () -> Destination) {
        self.key = key
        self.title = title
        self.icon = icon
        self.destination = destination()
        _policy = Setting(key)
    }

    var body: some View {
        NavigationLink {
            destination
                .settingsCloseItem()
        } label: {
            SettingsHubLabel(icon: icon, title: Text(title), pin: SettingPinTag(key.erased), value: policy.displayName)
        }
        .themedRow()
        .settingContextMenu(key)
    }
}

/// The policy choices, then whether notifications quote the terminal.
struct NotificationPolicyList<Policy: NotificationPolicyOption, Header: View>: View {
    private let title: LocalizedStringKey
    private let footer: LocalizedStringKey
    private let quoteTitle: LocalizedStringKey
    private let quoteFooter: LocalizedStringKey
    private let header: (Policy) -> Header
    @Setting private var policy: Policy

    init(_ key: SettingKey<Policy>, title: LocalizedStringKey, footer: LocalizedStringKey,
         quoteTitle: LocalizedStringKey, quoteFooter: LocalizedStringKey,
         @ViewBuilder header: @escaping (Policy) -> Header) {
        self.title = title
        self.footer = footer
        self.quoteTitle = quoteTitle
        self.quoteFooter = quoteFooter
        self.header = header
        _policy = Setting(key)
    }

    var body: some View {
        List {
            header(policy)

            Section {
                ForEach(Policy.allCases, id: \.self) { option in
                    SettingsOptionRow(icon: option.iconName, title: option.displayName, detail: option.detail,
                                      isSelected: policy == option) {
                        policy = option
                        // Selecting a live policy is the consent moment;
                        // without authorization nothing would ever fire.
                        if option != .off {
                            Task { _ = await NotificationManager.shared.requestPermissions() }
                        }
                    }
                }
            } footer: {
                Text(footer)
            }

            Section {
                SettingToggle(Settings.Notifications.agentIncludePrompt, title: quoteTitle, icon: "text.bubble")
                    .disabled(policy == .off)
                    .themedRow()
            } header: {
                SettingGroupHeader("Detail", group: .notifications)
            } footer: {
                Text(quoteFooter)
            }
        }
        .themedList()
        .navigationTitle(Text(title))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { SettingsScreenPinMenu(groups: [.notifications]) }
    }
}
