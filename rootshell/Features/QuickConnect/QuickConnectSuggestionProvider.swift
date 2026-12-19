//
//  QuickConnectSuggestionProvider.swift
//  rootshell
//
//  Aggregates suggestions from multiple sources (history, cloud instances)
//

import Foundation
import Combine
import os.log

/// Aggregates suggestions from multiple sources for quick connect
@MainActor
class QuickConnectSuggestionProvider: ObservableObject {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "SuggestionProvider")

    static let shared = QuickConnectSuggestionProvider()

    // MARK: - Dependencies

    private let profileManager: ConnectionProfileManager
    private let historyManager: SSHConnectionHistoryManager
    private let cloudCacheManager: CloudCacheManager
    private let cloudAccountManager: CloudAccountManager
    private let localNetworkManager: LocalNetworkDiscoveryManager

    // MARK: - Configuration

    /// Maximum suggestions to return
    let maxSuggestions = 15

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Initialization

    private init(
        profileManager: ConnectionProfileManager? = nil,
        historyManager: SSHConnectionHistoryManager? = nil,
        cloudCacheManager: CloudCacheManager? = nil,
        cloudAccountManager: CloudAccountManager? = nil,
        localNetworkManager: LocalNetworkDiscoveryManager? = nil
    ) {
        self.profileManager = profileManager ?? .shared
        self.historyManager = historyManager ?? .shared
        self.cloudCacheManager = cloudCacheManager ?? .shared
        self.cloudAccountManager = cloudAccountManager ?? .shared
        self.localNetworkManager = localNetworkManager ?? .shared

        // Observe cloud cache changes to trigger UI updates
        self.cloudCacheManager.cacheDidChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // Observe local network discovery changes
        self.localNetworkManager.cacheDidChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: - Public API

    /// The picker needs only saved profiles. Avoid scanning history, Bonjour
    /// and cloud accounts on every keystroke.
    func matchingProfiles(_ query: String) -> [ConnectionProfile] {
        let profiles = profileSuggestions(matching: query, mode: .prefix, context: .connectionLauncher)
        return QuickConnectResults.ranked(profiles, query: query, context: .connectionLauncher, limit: maxSuggestions)
            .map(\.profile)
    }

    private func profileSuggestions(matching text: String, mode: MatchingMode,
                                    context: QuickConnectResults.Context) -> [ProfileSuggestion] {
        profileManager.profiles.compactMap { profile in
            guard profile.isAvailableOnCurrentPlatform, !profile.isDeleted,
                  context == .connectionLauncher || profile.isSSHBased else { return nil }
            let suggestion = ProfileSuggestion(profile: profile)
            return suggestion.matches(text, mode: mode) ? suggestion : nil
        }
    }

    /// Get unified suggestions matching search text
    func getSuggestions(
        matching searchText: String,
        mode: MatchingMode = .prefix,
        context: QuickConnectResults.Context = .connectionLauncher
    ) -> [AnyQuickConnectSuggestion] {
        var all: [AnyQuickConnectSuggestion] = []

        // Profile suggestions (highest priority)
        let profiles = profileSuggestions(matching: searchText, mode: mode, context: context)
        all.append(contentsOf: profiles.map { AnyQuickConnectSuggestion($0) })

        // History suggestions
        let history = historyManager.entries
            .filter { context == .connectionLauncher || ($0.connectionProtocol != .vnc && $0.connectionProtocol != .kvm && $0.connectionProtocol != .local) }
            .map { HistorySuggestion(entry: $0) }
            .filter { searchText.isEmpty || $0.matches(searchText, mode: mode) }
            .map { AnyQuickConnectSuggestion($0) }
        all.append(contentsOf: history)

        // Local network (mDNS) suggestions
        let localNetwork = makeLocalNetworkSuggestions()
            .filter { context == .connectionLauncher || $0.host.kind == .ssh }
            .filter { searchText.isEmpty || $0.matches(searchText, mode: mode) }
            .map { AnyQuickConnectSuggestion($0) }
        all.append(contentsOf: localNetwork)

        // Cloud instance suggestions
        let cloud = makeCloudSuggestions()
            .filter { searchText.isEmpty || $0.matches(searchText, mode: mode) }
            .map { AnyQuickConnectSuggestion($0) }
        all.append(contentsOf: cloud)

        return QuickConnectResults.ranked(all, query: searchText, context: context, limit: maxSuggestions)
    }

    // MARK: - Private

    private func makeCloudSuggestions() -> [CloudInstanceSuggestion] {
        cloudCacheManager.allInstances.compactMap { instance in
            guard let account = cloudAccountManager.account(for: instance.accountID) else { return nil }
            // Only include instances that can SSH
            guard instance.canSSH else { return nil }
            let name = providerDisplayName(for: account.providerID)
            return CloudInstanceSuggestion(instance: instance, providerDisplayName: name)
        }
    }

    private func makeLocalNetworkSuggestions() -> [LocalNetworkSuggestion] {
        localNetworkManager.discoveredHosts.map { host in
            // Try to find matching history entry by hostname. SSH history is
            // meaningless for Screen Sharing hosts, so only .ssh cross-matches.
            let matchedEntry: SSHConnectionHistoryEntry?
            if host.kind == .ssh {
                matchedEntry = historyManager.entries.first { entry in
                    let entryHost = entry.host.lowercased()
                    let discoveredHost = host.hostname.lowercased()
                    let discoveredWithoutLocal = host.hostname.lowercased()
                        .replacingOccurrences(of: ".local", with: "")

                    return entryHost == discoveredHost ||
                           entryHost == discoveredWithoutLocal
                }
            } else {
                matchedEntry = nil
            }
            return LocalNetworkSuggestion(host: host, matchedHistoryEntry: matchedEntry)
        }
    }

    private func providerDisplayName(for id: String) -> String {
        switch id {
        case "linode": return "Linode"
        case "aws": return "AWS"
        case "gcp": return "GCP"
        case "azure": return "Azure"
        case "digitalocean": return "DigitalOcean"
        case "tailscale": return "Tailscale"
        default: return id.capitalized
        }
    }
}
