import SwiftUI

/// Keep only identities while a picker is open. A pane can move to another
/// tab or window between showing the list and choosing a session.
struct ProfileSession: Identifiable {
    let id: UUID
    let profileID: UUID
    let title: String
    let target: PushNotificationRouter.Resolved

    /// Resolve on demand, never while typing in either search field.
    static func open(for profileID: UUID) -> [ProfileSession] {
        let windows = TmuxWindowRegistry.allWindows()
        var sessions: [ProfileSession] = []
        var seen: Set<UUID> = []
        for (windowIndex, window) in windows.enumerated() {
            let model = window.model
            for tab in model.tabs {
                for owner in tab.splitTree where WindowSessionCensus.profileID(for: owner) == profileID {
                    guard seen.insert(owner.uuid).inserted else { continue }
                    var destination = tab
                    var pane = owner
                    if tab.isHiddenTmuxWindow {
                        // A hidden gateway owns the profile. Focus a visible
                        // projected tab without opening another mux client.
                        guard let visible = model.visibleTabs.first(where: {
                            $0.owningGatewayTerminalUUID == owner.uuid || $0.rexGatewayUUID == owner.uuid
                        }), let child = visible.focusedPane ?? visible.splitTree.first else { continue }
                        destination = visible
                        pane = child
                    }
                    guard let tabIndex = model.visibleIndex(of: destination.id) else { continue }
                    var parts = [String]()
                    if windows.count > 1 {
                        parts.append(String(localized: "Window \(windowIndex + 1)"))
                    }
                    parts.append(String(localized: "Tab \(tabIndex + 1)"))
                    let panes = Array(destination.splitTree)
                    if panes.count > 1, let index = panes.firstIndex(where: { $0.uuid == pane.uuid }) {
                        parts.append(String(localized: "Pane \(index + 1)"))
                    }
                    parts.append(destination.menuTitleSnapshot)
                    sessions.append(ProfileSession(
                        id: owner.uuid, profileID: profileID, title: parts.joined(separator: " · "),
                        target: .init(windowId: window.windowId, tabID: destination.id, surfaceID: pane.uuid)
                    ))
                }
            }
        }
        return sessions
    }
}

/// A sibling of the row's Connect button, so switching never also connects.
struct ProfileSessionButton: View {
    let profileID: UUID
    let profileName: String
    let onSwitch: ((UUID) -> Void)?
    @ObservedObject private var tracker = SessionTracker.shared

    var body: some View {
        let count = tracker.openPaneCount(for: profileID)
        if let onSwitch, count > 0 {
            Button {
                onSwitch(profileID)
            } label: {
                Label("\(count) open", systemImage: "rectangle.on.rectangle")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.tint.opacity(0.12), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(count == 1 ? "Switch to open session" : "Choose an open session")
            .accessibilityValue(Text("\(count) open for \(profileName)"))
            .help("Switch to an open session")
        } else if let total = tracker.profileSessionCounts[profileID], total > 0 {
            // The tunnel settings picker selects a profile, never a tab.
            Text("\(total)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
