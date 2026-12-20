import SwiftUI

/// Picking a row opens the saved profile. Tab still fills the editable form,
/// and an unmodified Return submits the form until an arrow selects a row.
/// Matches drop down over `content`, so they get all the space above the
/// keyboard and typing never resizes the form. With no room for a row, as on
/// a landscape phone, the field keeps its inline completion instead.
struct QuickConnectPicker<Header: View, Content: View>: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let suggestionProvider: QuickConnectSuggestionProvider
    let onCommit: () -> Void
    let onOpenProfile: (ConnectionProfile) -> Void
    let onSwitchSession: (UUID) -> Void
    let onSuggestionAccepted: (AnyQuickConnectSuggestion) -> Void
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    @Environment(\.sheetThemeColors) private var colors
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 56
    @State private var highlightedID: UUID?
    @State private var collapsed = false
    /// Height of `content`, which ends at the keyboard.
    @State private var room: CGFloat = 0

    private static var listMargin: CGFloat { 4 }

    var body: some View {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let fits = room >= rowHeight + 2 * Self.listMargin
        let matches = isFocused && fits ? suggestionProvider.matchingProfiles(query) : []
        let expanded = !collapsed && !matches.isEmpty

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                header
                fieldRow(matches: matches, expanded: expanded)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                Divider()
            }
            .background(colors?.background ?? Color(.systemGroupedBackground))

            // Fixed content can't shrink. Measure the space it was offered.
            content
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        if expanded {
                            profileList(matches)
                                .padding(.horizontal, 16)
                                .padding(.vertical, Self.listMargin)
                                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                        }
                    }
                    .animation(.snappy(duration: 0.25), value: expanded)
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

    private static var toggleWidth: CGFloat { 36 }

    /// The toggle sits inside the field's trailing edge, so the field keeps
    /// the row's full width and lines up with the list below it.
    private func fieldRow(matches: [ConnectionProfile], expanded: Bool) -> some View {
        QuickConnectField(
            text: text,
            onEdit: {
                collapsed = false
                highlightedID = nil
                text = $0
            },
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
            containerBackgroundColor: colors.map { UIColor($0.rowBackground) },
            trailingAccessoryWidth: matches.isEmpty ? 0 : Self.toggleWidth
        )
        .frame(height: 44)
        .overlay(alignment: .trailing) {
            if !matches.isEmpty {
                Button {
                    collapsed.toggle()
                    highlightedID = nil
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .themedForeground(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .frame(width: Self.toggleWidth, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Hide profiles" : "Show profiles")
                .transition(.opacity.combined(with: .scale(scale: 0.5)))
            }
        }
        .animation(.snappy(duration: 0.25), value: matches.isEmpty)
        .animation(.snappy(duration: 0.25), value: expanded)
    }

    private func move(_ direction: Int, in profiles: [ConnectionProfile]) {
        highlightedID = QuickConnectResults.moving(highlightedID, by: direction, in: profiles.map(\.id))
    }

    private func profileList(_ profiles: [ConnectionProfile]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let accent = colors?.rowAccent ?? .accentColor
        return ScrollViewReader { proxy in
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
                        .themedSurface(selected ? accent.opacity(0.16) : .clear)
                        .background(selected ? accent.opacity(0.16) : .clear)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(profile.id)
                    }
                }
            }
            // The overlay proposes the space above the keyboard, so a short
            // screen scrolls the rows instead of squeezing them out.
            .frame(maxHeight: rowHeight * CGFloat(min(3, profiles.count)))
            .scrollBounceBehavior(.basedOnSize)
            // Not in a list, but the rows sit on the same fill as list rows.
            .themedRow()
            .background(colors?.rowBackground ?? Color(.secondarySystemGroupedBackground))
            // A themed row fill can be translucent. Keep the form from showing through.
            .background(colors?.background ?? Color(.systemGroupedBackground))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color(.separator)))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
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
            ProfileIconView(storageString: profile.iconName, tint: colors?.rowAccent ?? .accentColor,
                            host: profile.sshConfig.host)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(profile.displayStringWithFolder)
                        .font(.subheadline.weight(.medium))
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(profile.connectionProtocol.displayName).font(.caption).themedDetail()
                }
                HStack(spacing: 6) {
                    Text(profile.displayString).truncationMode(.middle)
                    if let chain = profile.sshConfig.jumpChainDisplayName {
                        Text("via \(chain)").truncationMode(.middle)
                    }
                }
                .font(.caption)
                .themedDetail()
            }
        }
        .lineLimit(1)
    }
}
