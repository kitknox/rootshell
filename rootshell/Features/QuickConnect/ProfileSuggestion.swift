//
//  ProfileSuggestion.swift
//  rootshell
//
//  Adapter that makes ConnectionProfile conform to QuickConnectSuggestion
//

import Foundation

/// Wrapper that makes ConnectionProfile conform to QuickConnectSuggestion
struct ProfileSuggestion: QuickConnectSuggestion {
    let profile: ConnectionProfile

    var id: UUID { profile.id }
    var sourceType: SuggestionSourceType { .profile }

    /// Display the profile name
    var displayString: String { profile.name }

    /// Complete with the connection string (vnc:// URL for Screen Sharing)
    var completionString: String {
        if profile.connectionProtocol == .local || profile.connectionProtocol == .kvm || profile.connectionProtocol == .browser {
            return profile.name
        }
        if profile.connectionProtocol == .vnc {
            let config = profile.vncConfig
            let host = config?.host ?? profile.sshConfig.host
            let port = config?.port ?? 5900
            return "vnc://\(host):\(port)"
        }
        return profile.displayString
    }

    var detailText: String? {
        var parts = [profile.name, profile.connectionProtocol.displayName]

        // Show folder path if not root
        if !profile.folderPath.isEmpty {
            parts.append(profile.folderPath)
        }

        // Show tags if any
        if !profile.tags.isEmpty {
            let tagList = profile.tags.sorted().prefix(3).joined(separator: ", ")
            if profile.tags.count > 3 {
                parts.append("Tags: \(tagList)...")
            } else {
                parts.append("Tags: \(tagList)")
            }
        }

        // Show jump host indicator
        if let chain = profile.sshConfig.jumpChainDisplayName {
            parts.append(String(localized: "via \(chain)"))
        }

        return parts.joined(separator: " · ")
    }

    var sortPriority: Int {
        // A newly created profile should never displace a recently used one.
        guard let lastUsed = profile.lastUsedAt else { return .max }
        return Int(exactly: (-lastUsed.timeIntervalSince1970 * 1000).rounded()) ?? .max
    }

    func matches(_ searchText: String, mode: MatchingMode) -> Bool {
        searchText.isEmpty || profile.matches(searchText)
            || (profile.connectionProtocol == .vnc && completionString.localizedCaseInsensitiveContains(searchText))
    }

    // Hashable conformance
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: ProfileSuggestion, rhs: ProfileSuggestion) -> Bool {
        lhs.id == rhs.id
    }
}
