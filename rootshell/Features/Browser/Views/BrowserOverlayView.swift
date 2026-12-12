//
//  BrowserOverlayView.swift
//  rootshell
//
//  What covers the page area: the start page, address suggestions, and the
//  error and certificate pages.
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
            switch model.visibleOverlay {
            case .start where model.usesPresenterControls:
                // Bookmarks, recent pages, host suggestions and drafts stay on the device.
                Label(String(localized: "New Page", comment: "Browser page title"), systemImage: "globe")
                    .font(.title)
                    .foregroundStyle(.secondary)
            case .start, .suggestions:
                List {
                    BrowserSuggestions(draft: model.address.draft, currentURL: model.url,
                                       onSelect: pane.navigateFromAddressBar)
                }
                .listStyle(.insetGrouped)
                .themedList()
                #if !os(visionOS)
                .scrollDismissesKeyboard(.never)
                #endif
            case .error(let title, let message):
                messageCard(symbol: "exclamationmark.triangle", title: title, message: message) {
                    Button(String(localized: "Try Again", comment: "Browser button")) { pane.reload() }
                        .buttonStyle(.borderedProminent)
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

/// Shared by the start page, the location bar and the Web connection form.
/// A nil draft shows the start page, an empty one is an active edit.
struct BrowserSuggestions: View {
    let draft: String?
    var currentURL: URL?
    var inline = false
    let onSelect: (URL) -> Void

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
        let hosts = hostSuggestions
        if inline {
            if let typed { row(typed) }
            ForEach(items) { row($0) }
            ForEach(hosts) { row($0) }
        } else {
            if let typed {
                Section { row(typed) }
            }
            if !items.isEmpty {
                let title = draft != nil ? String(localized: "Suggestions", comment: "Browser suggestions header")
                                        : String(localized: "Bookmarks and Recent Pages", comment: "Browser start page header")
                Section(title) {
                    ForEach(items) { row($0) }
                }
            }
            if !hosts.isEmpty {
                Section(String(localized: "Your Hosts", comment: "Browser start page header")) {
                    ForEach(hosts) { row($0) }
                }
            }
            if items.isEmpty, hosts.isEmpty, (draft ?? "").isEmpty {
                Section {
                    Text(String(localized: "Type an address, such as a tailnet name, a LAN address or localhost:3000.", comment: "Browser start page hint"))
                        .foregroundStyle(.secondary)
                        .themedRow()
                }
            }
        }
    }

    private var typed: Item? {
        guard let draft, let url = BrowserAddressInput.url(
            from: draft, searchTemplate: SettingsStore.shared.value(Settings.Browser.searchTemplate)
        ) else { return nil }
        let search = BrowserAddressInput.url(from: draft) == nil
        return Item(id: "typed", title: search ? draft : url.absoluteString,
                    subtitle: search ? String(localized: "Search", comment: "Browser suggestion kind")
                                     : String(localized: "Open", comment: "Browser suggestion kind"),
                    symbol: search ? "magnifyingglass" : "arrow.up.right", url: url)
    }

    private func row(_ item: Item) -> some View {
        Button {
            onSelect(item.url)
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
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .themedRow()
    }

    private var query: String {
        guard let draft, draft != currentURL?.absoluteString else { return "" }
        return draft
    }

    private var suggestions: [Item] {
        history.suggestions(for: query, limit: draft != nil ? 8 : 12).map { entry in
            Item(id: entry.url.absoluteString, title: entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title,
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
            .prefix(draft != nil ? 5 : 12)
            .compactMap { host in
                guard let url = BrowserAddressInput.url(from: host) else { return nil }
                return Item(id: "host-\(host)", title: host, subtitle: url.absoluteString, symbol: "server.rack", url: url)
            }
    }
}
