import SwiftUI

/// Picking a row opens the saved profile. Tab still fills the editable form,
/// and an unmodified Return submits the form until an arrow selects a row.
struct QuickConnectPicker: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let suggestionProvider: QuickConnectSuggestionProvider
    let onCommit: () -> Void
    let onOpenProfile: (ConnectionProfile) -> Void
    let onSwitchSession: (UUID) -> Void
    let onSuggestionAccepted: (AnyQuickConnectSuggestion) -> Void

    @Environment(\.sheetThemeColors) private var colors
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 56
    @State private var highlightedID: UUID?
    @State private var collapsed = false

    var body: some View {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = isFocused ? suggestionProvider.matchingProfiles(query) : []
        let expanded = !collapsed && !matches.isEmpty

        VStack(spacing: 4) {
            HStack(spacing: 0) {
                QuickConnectField(
                    text: Binding(get: { text }, set: {
                        collapsed = false
                        highlightedID = nil
                        text = $0
                    }),
                    isFocused: $isFocused,
                    placeholder: String(localized: "user@host, profile, or ssh command"),
                    suggestionProvider: suggestionProvider,
                    onCommit: {
                        if expanded, let highlightedID {
                            if let selected = matches.first(where: { $0.id == highlightedID }) {
                                onOpenProfile(selected)
                            }
                        } else {
                            onCommit()
                        }
                    },
                    onMove: expanded ? { move($0, in: matches) } : nil,
                    highlightedProfileID: expanded ? highlightedID : nil,
                    onSuggestionAccepted: { suggestion in
                        collapsed = true
                        highlightedID = nil
                        onSuggestionAccepted(suggestion)
                    },
                    containerBackgroundColor: colors.map { UIColor($0.rowBackground) }
                )
                .frame(height: 44)

                if !matches.isEmpty {
                    Button {
                        collapsed.toggle()
                        highlightedID = nil
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(expanded ? "Hide profiles" : "Show profiles")
                }
            }
            if expanded {
                profileList(matches)
            }
        }
        .onChange(of: isFocused) { _, _ in
            highlightedID = nil
            collapsed = false
        }
        .onChange(of: text) { _, _ in
            highlightedID = nil
        }
        .onChange(of: matches.map(\.id)) { _, ids in
            if let highlightedID, !ids.contains(highlightedID) { self.highlightedID = nil }
        }
    }

    private func move(_ direction: Int, in profiles: [ConnectionProfile]) {
        highlightedID = QuickConnectResults.moving(highlightedID, by: direction, in: profiles.map(\.id))
    }

    private func profileList(_ profiles: [ConnectionProfile]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(profiles) { profile in
                        let selected = profile.id == highlightedID
                        HStack(spacing: 6) {
                            Button { onOpenProfile(profile) } label: {
                                row(profile)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            ProfileSessionButton(profileID: profile.id, profileName: profile.displayStringWithFolder,
                                                 onSwitch: onSwitchSession)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: rowHeight)
                        .background(selected ? (colors?.accentColor ?? .accentColor).opacity(0.16) : .clear)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(profile.id)
                    }
                }
            }
            .frame(maxHeight: rowHeight * CGFloat(min(3, profiles.count)))
            .scrollBounceBehavior(.basedOnSize)
            .background(colors?.rowBackground ?? Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
            .onChange(of: highlightedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .onChange(of: text) { _, _ in
                if let first = profiles.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func row(_ profile: ConnectionProfile) -> some View {
        HStack(spacing: 10) {
            ProfileIconView(storageString: profile.iconName, tint: colors?.accentColor ?? .accentColor,
                            host: profile.sshConfig.host)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(profile.displayStringWithFolder)
                        .font(.subheadline.weight(.medium))
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(profile.connectionProtocol.displayName).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(profile.displayString).truncationMode(.middle)
                    if let chain = profile.sshConfig.jumpChainDisplayName {
                        Text("via \(chain)").truncationMode(.middle)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }
}
