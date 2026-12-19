//
//  QuickConnectSuggestion.swift
//  rootshell
//
//  Protocol for unified quick connect autocomplete suggestions
//

import Foundation

/// Matching mode for autocomplete suggestions
enum MatchingMode {
    case prefix      // Match from beginning (default)
    case substring   // Match anywhere in the string (double-tab)
}

/// Source type for suggestions (for grouping/display)
enum SuggestionSourceType: String, CaseIterable {
    case profile = "Profiles"      // Highest priority
    case history = "History"
    case cloudInstance = "Cloud"
    case localNetwork = "Local Network"
}

/// Protocol for any item that can appear in quick connect autocomplete
protocol QuickConnectSuggestion: Identifiable, Hashable {
    /// Unique identifier for deduplication
    var id: UUID { get }

    /// The type of source this suggestion came from
    var sourceType: SuggestionSourceType { get }

    /// The string to display in the autocomplete dropdown (inline preview)
    /// For cloud instances, this is the VM label (e.g., "gpu1")
    /// For history, this is the connection string (e.g., "user@host")
    var displayString: String { get }

    /// The string to insert into the text field when Tab is pressed
    /// For cloud instances, this is "username@ip" (e.g., "root@192.168.1.1")
    /// For history, this matches displayString
    var completionString: String { get }

    /// Detailed description shown below the input field
    /// For cloud instances: "Linode: gpu1 (ID: 12345) - us-east - running - 192.168.1.1"
    var detailText: String? { get }

    /// Priority for sorting (lower = higher priority, within same sourceType)
    var sortPriority: Int { get }

    /// Match against user input
    func matches(_ searchText: String, mode: MatchingMode) -> Bool
}

// Default implementations
extension QuickConnectSuggestion {
    var detailText: String? { nil }
    var sortPriority: Int { 0 }
}

/// Keep keyboard completion and the profile picker in the same order. The
/// shell uses the same sources but can only insert an address.
enum QuickConnectResults {
    enum Context: Equatable {
        case connectionLauncher
        case formCompletion(highlightedProfileID: UUID? = nil)
        case sshDestination

        // Only an explicit picker selection may take Tab out of the SSH form.
        func allowsProfile(id: UUID, isSSHBased: Bool) -> Bool {
            switch self {
            case .connectionLauncher: return true
            case .formCompletion(let highlighted): return isSSHBased || highlighted == id
            case .sshDestination: return isSSHBased
            }
        }
    }

    static func ranked<S: QuickConnectSuggestion>(
        _ suggestions: [S], query: String, context: Context, limit: Int
    ) -> [S] {
        let query = query.lowercased()
        let priority: [SuggestionSourceType: Int] = [
            .profile: 0, .history: 1, .localNetwork: 2, .cloudInstance: 3
        ]
        // Compute the string keys once, not on each sort comparison.
        let candidates = suggestions.indices.map { index in
            let item = suggestions[index]
            let address = item.completionString.lowercased()
            let exact = !query.isEmpty && (address == query || item.displayString.lowercased() == query)
            return (index: index, address: address, exact: exact,
                    source: priority[item.sourceType] ?? 4, rank: item.sortPriority)
        }.sorted { a, b in
            if a.exact != b.exact { return a.exact }
            if a.source != b.source { return a.source < b.source }
            return a.rank < b.rank
        }

        var addresses = Set<String>()
        var profileIDs = Set<UUID>()
        var results: [S] = []
        for candidate in candidates {
            guard results.count < limit else { break }
            let item = suggestions[candidate.index]
            let firstAddress = addresses.insert(candidate.address).inserted
            if context != .sshDestination, item.sourceType == .profile {
                guard profileIDs.insert(item.id).inserted else { continue }
            } else if !firstAddress {
                continue
            }
            results.append(item)
        }
        return results
    }

    static func moving(_ selection: UUID?, by step: Int, in ids: [UUID]) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let selection, let index = ids.firstIndex(of: selection) else {
            return step > 0 ? ids.first : ids.last
        }
        return ids[(index + step + ids.count) % ids.count]
    }
}
