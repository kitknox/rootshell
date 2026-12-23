//
//  BrowserSettingsViews.swift
//  rootshell
//
//  Settings › Browser, content blocking, and the browser sections of the
//  profile editor and connect form.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct BrowserSettingsView: View {
    @Setting(Settings.Browser.appearanceMode) private var appearanceMode
    @Setting(Settings.Browser.homepage) private var homepage
    @Setting(Settings.Browser.searchTemplate) private var searchTemplate
    @Setting(Settings.Browser.userAgent) private var userAgent
    @Setting(Settings.Browser.defaultRoute) private var defaultRouteData
    @State private var history = BrowserHistory.shared
    @State private var showsClearHistoryConfirm = false
    @State private var showsClearDataConfirm = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "house")
                    TextField(String(localized: "Home Page", comment: "Browser setting"), text: $homepage)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .settingContextMenu(Settings.Browser.homepage)
                .themedRow()
            } footer: {
                Text(String(localized: "New pages open here. Leave empty to show bookmarks and recent pages.", comment: "Browser home page footer"))
            }
            Section {
                AppearanceModePickerCard(
                    setting: Settings.Browser.appearanceMode,
                    selection: $appearanceMode,
                    modes: [.light, .dark, .system, .theme]
                )
                .themedRow()
            } header: {
                Text("Appearance")
            } footer: {
                Text("Websites that support light and dark modes use the browser’s appearance.")
            }
            Section {
                Picker(selection: $searchTemplate) {
                    ForEach(BrowserSearchProvider.allCases, id: \.self) { provider in
                        Text(verbatim: provider.name).tag(provider.rawValue)
                    }
                    if BrowserSearchProvider(rawValue: searchTemplate) == nil {
                        Text(String(localized: "Custom", comment: "Browser search provider")).tag(searchTemplate)
                    }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "magnifyingglass")
                        Text(String(localized: "Search Engine", comment: "Browser setting"))
                    }
                    .settingRow(Settings.Browser.searchTemplate)
                }
                .themedRow()
                SettingToggle(Settings.Browser.searchSuggestions, title: "Online Search Suggestions", icon: "text.magnifyingglass")
                    .themedRow()
            } footer: {
                Text(String(localized: "Start a search with @google, @duckduckgo, @chatgpt or @claude to use that provider once. Online suggestions send partial text to the selected search engine as you type. They work with Google, DuckDuckGo, Bing, Kagi and Startpage outside private tabs.", comment: "Browser search settings footer"))
            }
            Section {
                NavigationLink {
                    Form {
                        BrowserRoutePicker(route: defaultRoute, allowsLiveSessions: false)
                    }
                    .themedList()
                    .navigationTitle(String(localized: "Default Route", comment: "Browser setting"))
                    .settingsCloseItem()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "point.3.connected.trianglepath.dotted")
                        Text(String(localized: "Default Route", comment: "Browser setting"))
                            .settingRow(Settings.Browser.defaultRoute)
                        Spacer()
                        Text(BrowserSession.label(for: defaultRoute.wrappedValue))
                            .foregroundStyle(.secondary)
                    }
                }
                .themedRow()
                BrowserUserAgentPicker(agent: Binding(
                    get: { BrowserUserAgent(storageValue: userAgent) },
                    set: { userAgent = $0.storageValue }), icon: "person.text.rectangle")
            } footer: {
                Text(String(localized: "Pages opened without a profile use these. A profile can set its own.", comment: "Browser settings footer"))
            }
            Section {
                NavigationLink { BrowserClientCertificateView().settingsCloseItem() } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "lock.shield")
                        Text(String(localized: "Client Certificates", comment: "Browser setting"))
                    }
                }
                .themedRow()
                NavigationLink { BrowserBlockingSettingsView().settingsCloseItem() } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "shield.lefthalf.filled")
                        Text(String(localized: "Content Blocking", comment: "Browser setting"))
                    }
                }
                .themedRow()
                SettingToggle(Settings.Browser.blocksWebRTC, title: "Block WebRTC on Routed Pages", icon: "video.slash")
                    .themedRow()
            } footer: {
                Text(String(localized: "WebRTC can send traffic outside the chosen route and reveal your real network.", comment: "Browser settings footer"))
            }
            Section {
                SettingToggle(Settings.Browser.terminalLinksOpenInBrowser, title: "Open Terminal Links in rootshell Browser", icon: "link")
                    .themedRow()
            } footer: {
                Text(String(localized: "Links in SSH and tssh terminals open in a browser pane that rides the same connection.", comment: "Browser settings footer"))
            }
            Section {
                Button(String(localized: "Clear History…", comment: "Browser button"), role: .destructive) { showsClearHistoryConfirm = true }
                    .disabled(history.entries.isEmpty)
                    .themedRow()
                Button(String(localized: "Clear Website Data…", comment: "Browser menu"), role: .destructive) { showsClearDataConfirm = true }
                    .themedRow()
            } footer: {
                Text(String(localized: "Website data covers pages opened without a profile. Profiles keep their own, which you can clear from a page's menu.", comment: "Browser clear data footer"))
            }
        }
        .themedList()
        .navigationTitle(String(localized: "Browser", comment: "Settings page title"))
        .confirmationDialog(String(localized: "Clear browser history?", comment: "Browser confirm"), isPresented: $showsClearHistoryConfirm, titleVisibility: .visible) {
            Button(String(localized: "Clear History", comment: "Browser button"), role: .destructive) { history.clearHistory() }
        } message: {
            Text(String(localized: "Bookmarks are kept.", comment: "Browser clear history confirmation detail"))
        }
        .confirmationDialog(String(localized: "Clear Website Data?", comment: "Browser alert title"), isPresented: $showsClearDataConfirm, titleVisibility: .visible) {
            Button(String(localized: "Clear Website Data", comment: "Browser button"), role: .destructive) {
                Task { await BrowserSessions.clearData(forJar: BrowserSessionKey.standardStoreIdentifier) }
            }
        } message: {
            Text(String(localized: "Removes cookies, site storage and cached files for pages opened without a profile. You'll be signed out of those sites.", comment: "Browser settings clear website data confirmation"))
        }
    }

    private var defaultRoute: Binding<BrowserRoute> {
        Binding(
            get: { defaultRouteData.flatMap { try? JSONDecoder().decode(BrowserRoute.self, from: $0) } ?? .automatic },
            set: { defaultRouteData = try? JSONEncoder().encode($0) })
    }

    static func savedDefaultRoute() -> BrowserRoute {
        SettingsStore.shared.value(Settings.Browser.defaultRoute)
            .flatMap { try? JSONDecoder().decode(BrowserRoute.self, from: $0) } ?? .automatic
    }
}

struct BrowserUserAgentPicker: View {
    @Binding var agent: BrowserUserAgent
    /// Settings rows carry a glyph; the profile editor's don't.
    var icon: String? = nil
    @State private var customText = ""

    var body: some View {
        Picker(selection: Binding(
            get: { if case .custom = agent { return "custom" }; return agent.storageValue },
            set: { value in agent = value == "custom" ? .custom(customText) : BrowserUserAgent(storageValue: value) })) {
            ForEach(BrowserUserAgent.presets) { Text($0.displayName).tag($0.storageValue) }
            Text(String(localized: "Custom", comment: "Browser user agent preset")).tag("custom")
        } label: {
            HStack(spacing: 12) {
                if let icon { SettingsIcon(systemName: icon) }
                Text(String(localized: "User Agent", comment: "Browser setting"))
            }
        }
        .themedRow()
        if case .custom(let value) = agent {
            TextField("Mozilla/5.0 …", text: Binding(get: { value }, set: { agent = .custom($0); customText = $0 }), axis: .vertical)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .themedRow()
        }
    }
}

struct BrowserBlockingSettingsView: View {
    @State private var catalog = BlocklistCatalog.shared
    @Setting(Settings.Browser.blocksContent) private var blocksContent
    @Setting(Settings.Browser.blockRules) private var blockRules
    @Setting(Settings.Browser.allowRules) private var allowRules
    @Setting(Settings.Browser.enabledBlocklists) private var enabled

    var body: some View {
        Form {
            Section {
                SettingToggle(Settings.Browser.blocksContent,
                              isOn: Binding(get: { blocksContent }, set: { catalog.setBlockingEnabled($0) }),
                              title: "Block Ads and Trackers", icon: "shield.lefthalf.filled")
                    .themedRow()
            } footer: {
                Text(String(localized: "Blocked hosts are refused before any connection is made, on every route. \(catalog.totalDomains) domains listed.",
                            comment: "Browser blocking footer"))
            }
            Section {
                ForEach(BlocklistCatalog.sources) { source in
                    let state = catalog.states[source.id] ?? BlocklistCatalog.ListState()
                    Toggle(isOn: Binding(get: { enabled.contains(source.id) }, set: { catalog.setEnabled(source.id, $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name)
                            Text(source.summary).font(.caption).foregroundStyle(.secondary)
                            Text(status(state)).font(.caption2).foregroundStyle(state.error == nil ? Color.secondary : Color.red)
                        }
                    }
                    .themedRow()
                }
                let updating = catalog.states.values.contains(where: \.isUpdating)
                Button {
                    Task { await catalog.updateNow() }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.clockwise.circle")
                        Text(String(localized: "Update Lists Now", comment: "Browser button"))
                        if updating {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(updating)
                .themedRow()
            } header: {
                Text(String(localized: "Blocklists", comment: "Browser blocking section"))
            } footer: {
                Text(String(localized: "Lists download from their publishers and refresh weekly.", comment: "Browser blocking footer"))
            }
            BrowserBlockRulesSection(allow: false, rules: blockRules, otherRules: allowRules)
            BrowserBlockRulesSection(allow: true, rules: allowRules, otherRules: blockRules)
            BrowserBlockRuleTester()
        }
        .themedList()
        .navigationTitle(String(localized: "Content Blocking", comment: "Browser shield title"))
        .onAppear { catalog.start() }
    }

    private func status(_ state: BlocklistCatalog.ListState) -> String {
        if state.isUpdating { return String(localized: "Updating…", comment: "Blocklist status") }
        if let error = state.error { return error }
        guard let updated = state.updatedAt else { return String(localized: "Not downloaded", comment: "Blocklist status") }
        return String(localized: "\(state.domainCount) domains, updated \(updated.formatted(.relative(presentation: .named)))", comment: "Blocklist status")
    }
}

/// Always Block or Never Block: one rule per row, an add field, swipe to remove.
private struct BrowserBlockRulesSection: View {
    let allow: Bool
    let rules: [String]
    let otherRules: [String]
    @State private var draft = ""
    @FocusState private var focused: Bool
    private var catalog: BlocklistCatalog { .shared }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "plus.circle")
                TextField(String(localized: "Add a host or pattern", comment: "Browser blocking rule placeholder"), text: $draft)
                    .font(draft.isEmpty ? .body : .callout.monospaced())
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($focused)
                    .onSubmit(add)
                if !Self.normalized(draft).isEmpty {
                    Button(String(localized: "Add", comment: "Add button"), action: add)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                }
            }
            .themedRow()
            ForEach(rules, id: \.self) { rule in
                HStack(spacing: 12) {
                    SettingsIcon(systemName: allow ? "checkmark.shield" : "hand.raised")
                    Text(rule).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                }
                .swipeActions {
                    Button(role: .destructive) { remove(rule) } label: {
                        Label(String(localized: "Remove", comment: "Button"), systemImage: "trash")
                    }
                }
                .contextMenuWithIcons {
                    Button(moveTitle, systemImage: allow ? "hand.raised" : "checkmark.shield") { catalog.addRule(rule, allow: !allow) }
                    Button(String(localized: "Copy", comment: "Button"), systemImage: "doc.on.doc") { UIPasteboard.general.string = rule }
                    Button(String(localized: "Remove", comment: "Button"), systemImage: "trash", role: .destructive) { remove(rule) }
                }
                .themedRow()
            }
        } header: {
            Text(allow ? String(localized: "Never Block", comment: "Browser blocking section")
                       : String(localized: "Always Block", comment: "Browser blocking section"))
        } footer: {
            Text(allow
                 ? String(localized: "These hosts load even when a list or an Always Block rule covers them.", comment: "Browser never-block footer")
                 : String(localized: "A name covers its subdomains. * and ? match any text or one character, and a range like 10.0.0.0/8 covers its addresses.", comment: "Browser blocking footer"))
        }
    }

    private var moveTitle: String {
        allow ? String(localized: "Move to Always Block", comment: "Browser blocking rule action")
              : String(localized: "Move to Never Block", comment: "Browser blocking rule action")
    }

    private func add() {
        let rule = Self.normalized(draft)
        guard !rule.isEmpty else { return }
        // Moves the rule out of the other list, so one host never sits in both.
        catalog.addRule(rule, allow: allow)
        draft = ""
        focused = true
    }

    private func remove(_ rule: String) {
        let kept = rules.filter { $0 != rule }
        if allow { catalog.setRules(block: otherRules, allow: kept) } else { catalog.setRules(block: kept, allow: otherRules) }
    }

    /// A pasted address becomes its host: "https://ads.example.com/x" is "ads.example.com".
    static func normalized(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.contains("://"), let host = URL(string: value)?.host() { value = host }
        if let slash = value.firstIndex(of: "/"), !value[value.index(after: slash)...].allSatisfy(\.isNumber) {
            value = String(value[..<slash])
        }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}

/// Shows which rule, if any, would stop a host.
private struct BrowserBlockRuleTester: View {
    @State private var host = ""
    @Setting(Settings.Browser.blocksContent) private var blocksContent
    @Setting(Settings.Browser.blockRules) private var blockRules
    @Setting(Settings.Browser.allowRules) private var allowRules

    var body: some View {
        Section {
            HStack(spacing: 12) {
                SettingsIcon(systemName: "magnifyingglass")
                TextField(String(localized: "Test a host", comment: "Browser blocking rule tester placeholder"), text: $host)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .themedRow()
            let name = BrowserBlockRulesSection.normalized(host)
            if !name.isEmpty {
                let verdict = verdict(for: name)
                Label(verdict.text, systemImage: verdict.blocked ? "hand.raised.fill" : "checkmark.circle")
                    .foregroundStyle(verdict.blocked ? Color.red : Color.secondary)
                    .themedRow()
            }
        } header: {
            Text(String(localized: "Test", comment: "Browser blocking rule tester section"))
        }
    }

    private func verdict(for name: String) -> (blocked: Bool, text: String) {
        guard blocksContent else {
            return (false, String(localized: "Not blocked: blocking is off.", comment: "Browser blocking test result"))
        }
        if let rule = allowRules.first(where: { HostRuleMatcher.matches(pattern: $0, host: name) }) {
            return (false, String(localized: "Allowed by Never Block rule \(rule).", comment: "Browser blocking test result"))
        }
        if let rule = blockRules.first(where: { HostRuleMatcher.matches(pattern: $0, host: name) }) {
            return (true, String(localized: "Blocked by Always Block rule \(rule).", comment: "Browser blocking test result"))
        }
        if let listed = BrowserBlockingRules.current.lists.match(name) {
            return (true, String(localized: "Blocked by a blocklist entry for \(listed).", comment: "Browser blocking test result"))
        }
        return (false, String(localized: "Not blocked.", comment: "Browser blocking test result"))
    }
}

/// A browser profile's settings, for the profile editor.
struct BrowserProfileFormSections: View {
    @Binding var config: BrowserProfileConfig

    var body: some View {
        Section {
            TextField(String(localized: "Home Page", comment: "Browser setting"), text: $config.homepage)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .themedRow()
            NavigationLink {
                Form { BrowserRoutePicker(route: $config.route, allowsLiveSessions: false) }
                    .themedList()
                    .navigationTitle(String(localized: "Route", comment: "Browser route popover title"))
            } label: {
                LabeledContent(String(localized: "Route", comment: "Browser route popover title"), value: BrowserSession.label(for: config.route))
            }
            .themedRow()
            Toggle(String(localized: "Private", comment: "Browser setting"), isOn: $config.isPrivate)
                .themedRow()
        } header: {
            Text(String(localized: "Browser", comment: "Connection protocol: web browser"))
        } footer: {
            Text(config.isPrivate
                 ? String(localized: "Private pages keep no cookies, history or open pages.", comment: "Browser profile footer")
                 : String(localized: "This profile keeps its own cookies and website data.", comment: "Browser profile footer"))
        }
        Section {
            Toggle(String(localized: "Block Ads and Trackers", comment: "Browser setting"), isOn: $config.blocksContent)
                .themedRow()
            Toggle(String(localized: "Block WebRTC on Routed Pages", comment: "Browser setting"), isOn: $config.blocksWebRTC)
                .themedRow()
            Toggle(String(localized: "Request Desktop Site", comment: "Browser menu"), isOn: $config.requestsDesktopSite)
                .themedRow()
            Toggle(String(localized: "JavaScript", comment: "Browser menu"), isOn: $config.javaScriptEnabled)
                .themedRow()
            BrowserUserAgentPicker(agent: $config.userAgent)
        }
        if !config.certificateExceptions.isEmpty {
            Section(String(localized: "Trusted Certificates", comment: "Setting title")) {
                ForEach(config.certificateExceptions.keys.sorted(), id: \.self) { key in
                    Text(key).font(.callout.monospaced())
                        .themedRow()
                }
                .onDelete { offsets in
                    let keys = config.certificateExceptions.keys.sorted()
                    for index in offsets { config.certificateExceptions[keys[index]] = nil }
                }
            }
        }
    }
}
