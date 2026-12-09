//
//  BrowserOverlayView.swift
//  rootshell
//
//  What covers the page area: the start page, address suggestions, and the
//  error, private-network and certificate pages.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct BrowserOverlayView: View {
    let pane: BrowserPaneView
    let model: BrowserPageModel
    let session: BrowserSession

    var body: some View {
        BrowserOverlayContent(pane: pane, model: model, session: session)
            .browserThemed(pane)
    }
}

private struct BrowserOverlayContent: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    let session: BrowserSession
    @Environment(\.browserChromeColors) private var colors

    var body: some View {
        ZStack {
            colors.page.ignoresSafeArea()
            switch model.overlay {
            case .start, .suggestions:
                BrowserSuggestionsView(pane: pane, model: model)
            case .error(let title, let message):
                messageCard(symbol: "exclamationmark.triangle", title: title, message: message) {
                    Button(String(localized: "Try Again", comment: "Browser button")) { pane.reload() }
                        .buttonStyle(.borderedProminent)
                }
            case .refused(let host):
                messageCard(
                    symbol: "lock.shield",
                    title: String(localized: "This page isn't on a private network.", comment: "Browser private-network policy title"),
                    message: String(localized: "\(host) is on the public internet. This browser opens pages on your own networks: tailnets, LANs, and hosts you reach through SSH.",
                                    comment: "Browser private-network policy message")) {
                    Button(String(localized: "Go Back", comment: "Browser button")) {
                        // The refused page never loaded; the current one is still there.
                        pane.setOverlay(model.url == nil ? .start : nil)
                    }
                    .buttonStyle(.bordered)
                }
            case .certificate(let host, let port, let summary):
                messageCard(
                    symbol: "exclamationmark.lock",
                    title: String(localized: "This connection's certificate isn't trusted.", comment: "Browser certificate warning title"),
                    message: String(localized: "\(host) sent a certificate that can't be verified. Trust it only if this is your own server.\n\n\(summary)",
                                    comment: "Browser certificate warning message")) {
                    HStack {
                        Button(String(localized: "Go Back", comment: "Browser button")) {
                            pane.setOverlay(nil)
                            if model.canGoBack { pane.goBack() }
                        }
                        .buttonStyle(.bordered)
                        Button(String(localized: "Trust for \(host):\(String(port))", comment: "Browser button")) {
                            pane.trustPendingCertificate()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    }
                }
            case nil:
                EmptyView()
            }
        }
    }

    private func messageCard<Actions: View>(symbol: String, title: String, message: String,
                                             @ViewBuilder actions: () -> Actions) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Label(session.routeLabel, systemImage: session.route.iconName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                actions()
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The start page and, while typing, matching addresses.
struct BrowserSuggestionsView: View {
    let pane: BrowserPaneView
    @Bindable var model: BrowserPageModel
    @State private var history = BrowserHistory.shared

    private struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let url: URL
    }

    var body: some View {
        let items = suggestions
        List {
            if model.isEditingAddress, let typed = typedURL {
                Section {
                    row(Item(id: "typed", title: typed.absoluteString,
                             subtitle: BrowserDestinationPolicy.current.allowsSearch && !BrowserAddressInput.looksLikeAddress(model.addressText)
                                ? String(localized: "Search", comment: "Browser suggestion kind") : String(localized: "Open", comment: "Browser suggestion kind"),
                             symbol: "arrow.up.right", url: typed))
                }
            }
            if !items.isEmpty {
                Section(model.isEditingAddress ? String(localized: "Suggestions", comment: "Browser suggestions header")
                                               : String(localized: "Bookmarks and Recent Pages", comment: "Browser start page header")) {
                    ForEach(items) { row($0) }
                }
            }
            let hosts = hostSuggestions
            if !hosts.isEmpty {
                Section(String(localized: "Your Hosts", comment: "Browser start page header")) {
                    ForEach(hosts) { row($0) }
                }
            }
            if items.isEmpty && hosts.isEmpty && (model.addressText.isEmpty || !model.isEditingAddress) {
                Section {
                    Text(String(localized: "Type an address, such as a tailnet name, a LAN address or localhost:3000.", comment: "Browser start page hint"))
                        .foregroundStyle(.secondary)
                        .themedRow()
                }
            }
        }
        .listStyle(.insetGrouped)
        .themedList()
        .scrollDismissesKeyboard(.immediately)
    }

    private func row(_ item: Item) -> some View {
        Button {
            model.isEditingAddress = false
            model.addressFocusIntent = false
            pane.load(item.url)
            pane.focusWebView()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(1)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .themedRow()
    }

    private var typedURL: URL? {
        BrowserAddressInput.url(from: model.addressText, allowsSearch: BrowserDestinationPolicy.current.allowsSearch,
                                searchTemplate: SettingsStore.shared.value(Settings.Browser.searchTemplate))
    }

    private var query: String {
        model.isEditingAddress && model.addressText != model.url?.absoluteString ? model.addressText : ""
    }

    private var suggestions: [Item] {
        history.suggestions(for: query, limit: model.isEditingAddress ? 8 : 12).map { entry in
            Item(id: entry.url.absoluteString, title: entry.title.isEmpty ? entry.url.absoluteString : entry.title,
                 subtitle: entry.url.absoluteString, symbol: entry.isBookmark ? "bookmark" : "clock", url: entry.url)
        }
    }

    /// Saved profile and tailnet hosts, the user's own servers.
    private var hostSuggestions: [Item] {
        var names = Set<String>()
        for profile in ConnectionProfileManager.shared.profiles where !profile.isDeleted {
            if let url = profile.browserConfig?.homepageURL, let host = url.host() { names.insert(host) }
            if profile.isSSHBased, !profile.sshConfig.host.isEmpty { names.insert(profile.sshConfig.host) }
        }
        #if !CHINA_BUILD
        names.formUnion(TailnetRouting.shared.state.peerNames)
        #endif
        let q = query.lowercased()
        return names.sorted()
            .filter { q.isEmpty || $0.lowercased().contains(q) }
            .prefix(model.isEditingAddress ? 5 : 12)
            .compactMap { host in
                guard let url = BrowserAddressInput.url(from: host, allowsSearch: false) else { return nil }
                return Item(id: "host-\(host)", title: host, subtitle: url.absoluteString, symbol: "server.rack", url: url)
            }
    }
}
