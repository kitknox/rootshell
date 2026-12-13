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
                BrowserSuggestions(pane: pane)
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
                    // A long host doesn't fit beside Go Back on a phone; stack them.
                    ViewThatFits(in: .horizontal) {
                        HStack { certificateActions(host: host, port: port) }
                        VStack(spacing: 10) { certificateActions(host: host, port: port) }
                    }
                }
            case nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func certificateActions(host: String, port: Int) -> some View {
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
    private let pane: BrowserPaneView?
    private let draft: String?
    private let isPrivate: Bool
    private let onSelect: (URL) -> Void

    init(pane: BrowserPaneView) {
        self.pane = pane
        self.draft = pane.model.address.draft
        self.isPrivate = pane.session.key.isEphemeral
        self.onSelect = pane.navigateFromAddressBar
    }

    init(draft: String, isPrivate: Bool, onSelect: @escaping (URL) -> Void) {
        self.pane = nil
        self.draft = draft
        self.isPrivate = isPrivate
        self.onSelect = onSelect
    }

    @State private var history = BrowserHistory.shared
    @Setting(Settings.Browser.searchTemplate) private var searchTemplate
    @Setting(Settings.Browser.searchSuggestions) private var onlineSuggestions
    @State private var remote: (request: Request, values: BrowserSearch.Suggestions)?

    private typealias Request = BrowserSearch.Request
    private typealias Item = BrowserSuggestion

    var body: some View {
        let destination = BrowserAddressInput.resolve(draft ?? "", searchTemplate: searchTemplate)
        let search = destination?.search
        let typed = destination.map { typedItem(url: $0.url, search: $0.search) }
        let items = suggestions(for: search)
        let hosts = hostSuggestions
        if let pane {
            suggestionList(pane: pane, typed: typed, search: search, items: items, hosts: hosts)
        } else {
            if let typed { typedRow(typed, search: search) }
            ForEach(items) { row($0) }
            ForEach(hosts) { row($0) }
        }
    }

    private func suggestionList(pane: BrowserPaneView, typed: Item?, search: BrowserSearch?,
                                items: [Item], hosts: [Item]) -> some View {
        let session = pane.session
        let completion = BrowserAddressBar.completion(for: trimmedQuery, candidates: (items + hosts).map(\.url))
        let lookup = search ?? BrowserSearch(query, defaultTemplate: searchTemplate)
        let eligible = lookup.canRequestSuggestions(enabled: onlineSuggestions, isPrivate: isPrivate,
                                                    hasLocalMatch: completion != nil || !hosts.isEmpty)
        let request = eligible ? Request(session: ObjectIdentifier(session), search: lookup) : nil
        let results = remote?.request == request ? remote?.values : nil
        let site = lookup.query == trimmedQuery ? results?.site : nil
        let completions = typed == nil ? [] : remoteItems(for: search, site: site, phrases: results?.phrases ?? [], excluding: items)
        let rows = [typed].compactMap { $0 } + completions + items + hosts
        let selected = pane.model.suggestions.selected
        return ScrollViewReader { proxy in
            List {
                if let typed {
                    Section {
                        typedRow(typed, search: search).id(typed.id)
                        ForEach(completions) { row($0) }
                    }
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
            .listStyle(.insetGrouped)
            .themedList()
            #if !os(visionOS)
            .scrollDismissesKeyboard(.never)
            #endif
            .onChange(of: draft == nil ? [] : rows, initial: true) { _, rows in
                pane.model.suggestions.update(rows)
            }
            .onChange(of: selected) { _, selection in
                if let selection { proxy.scrollTo(selection.id) }
            }
            .onChange(of: query, initial: true) { _, prefix in
                if let typed { proxy.scrollTo(typed.id, anchor: .top) }
                if let completion, prefix == trimmedQuery {
                    pane.completeAddress(prefix: prefix, completion: completion.text, site: completion.site)
                }
            }
            .onChange(of: site) { _, url in
                if let url, let text = BrowserAddressBar.siteCompletion(for: query, site: url) {
                    pane.completeAddress(prefix: query, completion: text, site: url)
                }
            }
            .task(id: request) {
                guard let request else { remote = nil; return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                var values = await session.searchSuggestions(for: request.search)
                guard !Task.isCancelled else { return }
                remote = (request, values)
                // A trailing space keeps the phrase results but ends host completion.
                if let domain = values.domainLookup, request.search.query == pane.model.address.draft {
                    values.site = await session.searchSuggestions(for: domain).site
                    if !Task.isCancelled { remote = (request, values) }
                }
            }
        }
    }

    private func typedItem(url: URL, search: BrowserSearch?) -> Item {
        if let search {
            return Item(id: "typed", title: search.query, subtitle: searchLabel(search),
                        symbol: "magnifyingglass", url: url)
        }
        return Item(id: "typed", title: url.absoluteString,
                    subtitle: String(localized: "Open", comment: "Browser suggestion kind"),
                    symbol: "arrow.up.right", url: url)
    }

    private func searchLabel(_ search: BrowserSearch) -> String {
        let name = search.provider?.name ?? search.url?.host() ?? ""
        return String(localized: "Search with \(name)", comment: "Browser search suggestion with provider")
    }

    private func typedRow(_ item: Item, search: BrowserSearch?) -> some View {
        HStack {
            rowButton(item)
            if let search {
                Menu {
                    ForEach(BrowserSearchProvider.allCases, id: \.self) { provider in
                        if let url = BrowserSearch.url(for: search.query, template: provider.rawValue) {
                            Button(provider.name) { onSelect(url) }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down.circle").frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "Search once with another provider", comment: "Browser provider menu"))
            }
        }
        .themedRow()
    }

    private func remoteItems(for search: BrowserSearch?, site: URL?, phrases: [String], excluding local: [Item]) -> [Item] {
        var items: [Item] = []
        if let site, let host = site.host(), !local.contains(where: { BrowserAddressBar.isRootPage($0.url, of: site) }) {
            items.append(Item(id: "site-\(host)", title: host, subtitle: site.absoluteString, symbol: "globe", url: site))
        }
        guard let search else { return items }
        let titles = Set(local.map { $0.title.lowercased() })
        for value in phrases {
            guard !titles.contains(value.lowercased()),
                  let url = BrowserSearch.url(for: value, template: search.template) else { continue }
            items.append(Item(id: "search-\(value)", title: value, subtitle: searchLabel(search),
                              symbol: "magnifyingglass", url: url))
        }
        return items
    }

    private func row(_ item: Item) -> some View {
        rowButton(item).themedRow()
    }

    private func rowButton(_ item: Item) -> some View {
        let selected = pane?.model.suggestions.selected == item
        return Button {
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
        .background(selected ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var query: String {
        guard let draft, draft != pane?.model.url?.absoluteString else { return "" }
        return draft
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func suggestions(for search: BrowserSearch?) -> [Item] {
        let entries = history.suggestions(for: search?.query ?? query, limit: draft != nil ? 8 : 12,
                                          includeHistory: !isPrivate)
        var seen = Set([search?.query.lowercased() ?? ""])
        return entries.compactMap { entry in
            if !entry.isBookmark, let search, let text = search.previousQuery(in: entry.url),
               let url = BrowserSearch.url(for: text, template: search.template) {
                guard seen.insert(text.lowercased()).inserted else { return nil }
                return Item(id: entry.url.absoluteString, title: text, subtitle: searchLabel(search), symbol: "clock", url: url)
            }
            return Item(id: entry.url.absoluteString, title: entry.title.isEmpty ? (entry.url.host() ?? entry.url.absoluteString) : entry.title,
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
        let q = trimmedQuery.lowercased()
        return names.sorted()
            .filter { q.isEmpty || $0.lowercased().contains(q) }
            .prefix(draft != nil ? 5 : 12)
            .compactMap { host in
                // Single-label SSH and tailnet names are known hosts too.
                // Keep their prefixes local when requesting online suggestions.
                let isLabel = !host.isEmpty && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
                guard let url = BrowserAddressInput.url(from: isLabel ? "http://\(host)" : host) else { return nil }
                return Item(id: "host-\(host)", title: host, subtitle: url.absoluteString, symbol: "server.rack", url: url)
            }
    }
}
