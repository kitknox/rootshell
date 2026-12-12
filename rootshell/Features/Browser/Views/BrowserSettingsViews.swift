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
    @Setting(Settings.Browser.searchSuggestions) private var searchSuggestions
    @Setting(Settings.Browser.blocksWebRTC) private var blocksWebRTC
    @Setting(Settings.Browser.userAgent) private var userAgent
    @Setting(Settings.Browser.terminalLinksOpenInBrowser) private var terminalLinks
    @Setting(Settings.Browser.defaultRoute) private var defaultRouteData
    @State private var history = BrowserHistory.shared
    @State private var showsClearConfirm = false

    var body: some View {
        Form {
            Section {
                TextField(String(localized: "Home Page", comment: "Browser setting"), text: $homepage)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .themedRow()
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
                Picker(String(localized: "Search Engine", comment: "Browser setting"), selection: $searchTemplate) {
                    ForEach(BrowserSearchProvider.allCases, id: \.self) { provider in
                        Text(verbatim: provider.name).tag(provider.rawValue)
                    }
                    if BrowserSearchProvider(rawValue: searchTemplate) == nil {
                        Text(String(localized: "Custom", comment: "Browser search provider")).tag(searchTemplate)
                    }
                }
                .themedRow()
                Toggle(String(localized: "Online Search Suggestions", comment: "Browser setting"), isOn: $searchSuggestions)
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
                } label: {
                    LabeledContent(String(localized: "Default Route", comment: "Browser setting"), value: BrowserSession.label(for: defaultRoute.wrappedValue))
                }
                .themedRow()
                BrowserUserAgentPicker(agent: Binding(
                    get: { BrowserUserAgent(storageValue: userAgent) },
                    set: { userAgent = $0.storageValue }))
            } footer: {
                Text(String(localized: "Pages opened without a profile use these. A profile can set its own.", comment: "Browser settings footer"))
            }
            Section {
                NavigationLink(String(localized: "Client Certificates", comment: "Browser setting")) { BrowserClientCertificateView() }
                    .themedRow()
                NavigationLink(String(localized: "Content Blocking", comment: "Browser setting")) { BrowserBlockingSettingsView() }
                    .themedRow()
                Toggle(String(localized: "Block WebRTC on Routed Pages", comment: "Browser setting"), isOn: $blocksWebRTC)
                    .themedRow()
            } footer: {
                Text(String(localized: "WebRTC can send traffic outside the chosen route and reveal your real network.", comment: "Browser settings footer"))
            }
            Section {
                Toggle(String(localized: "Open Terminal Links in rootshell Browser", comment: "Browser setting"), isOn: $terminalLinks)
                    .themedRow()
            } footer: {
                Text(String(localized: "Links in SSH and tssh terminals open in a browser pane that rides the same connection.", comment: "Browser settings footer"))
            }
            Section {
                Button(String(localized: "Clear History", comment: "Browser button"), role: .destructive) { showsClearConfirm = true }
                    .themedRow()
                Button(String(localized: "Clear Website Data", comment: "Browser button"), role: .destructive) {
                    Task { await BrowserSessions.clearData(forJar: BrowserSessionKey.standardStoreIdentifier) }
                }
                .themedRow()
            }
        }
        .themedList()
        .navigationTitle(String(localized: "Browser", comment: "Settings page title"))
        .confirmationDialog(String(localized: "Clear browser history?", comment: "Browser confirm"), isPresented: $showsClearConfirm) {
            Button(String(localized: "Clear History", comment: "Browser button"), role: .destructive) { history.clearHistory() }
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
    @State private var customText = ""

    var body: some View {
        Picker(String(localized: "User Agent", comment: "Browser setting"), selection: Binding(
            get: { if case .custom = agent { return "custom" }; return agent.storageValue },
            set: { value in agent = value == "custom" ? .custom(customText) : BrowserUserAgent(storageValue: value) })) {
            ForEach(BrowserUserAgent.presets) { Text($0.displayName).tag($0.storageValue) }
            Text(String(localized: "Custom", comment: "Browser user agent preset")).tag("custom")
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
                Toggle(String(localized: "Block Ads and Trackers", comment: "Browser setting"), isOn: Binding(
                    get: { blocksContent }, set: { catalog.setBlockingEnabled($0) }))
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
                Button(String(localized: "Update Lists Now", comment: "Browser button")) {
                    Task { await catalog.updateNow() }
                }
                .themedRow()
            } header: {
                Text(String(localized: "Blocklists", comment: "Browser blocking section"))
            } footer: {
                Text(String(localized: "Lists download from their publishers and refresh weekly.", comment: "Browser blocking footer"))
            }
            Section {
                TextEditor(text: Binding(get: { blockRules.joined(separator: "\n") },
                                         set: { catalog.setRules(block: $0.components(separatedBy: .newlines), allow: allowRules) }))
                    .font(.callout.monospaced())
                    .frame(minHeight: 80)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .themedRow()
            } header: {
                Text(String(localized: "Always Block", comment: "Browser blocking section"))
            } footer: {
                Text(String(localized: "One per line: example.com (and its subdomains), *.ads.*, or 10.0.0.0/8.", comment: "Browser blocking footer"))
            }
            Section {
                TextEditor(text: Binding(get: { allowRules.joined(separator: "\n") },
                                         set: { catalog.setRules(block: blockRules, allow: $0.components(separatedBy: .newlines)) }))
                    .font(.callout.monospaced())
                    .frame(minHeight: 80)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .themedRow()
            } header: {
                Text(String(localized: "Never Block", comment: "Browser blocking section"))
            }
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
