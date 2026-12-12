import Foundation

/// Shared by the app and its standalone test target.
nonisolated enum PaneCloseConfirmationPolicy {
    /// A nil ID identifies a non-interactive display. Only return the owning
    /// window, and only when another application window can take over.
    static func windowToClose<Window>(
        ownerID: String?, windows: [Window], applicationID: (Window) -> String?
    ) -> Window? {
        guard let ownerID else { return nil }
        let interactive = windows.filter { applicationID($0) != nil }
        guard interactive.count > 1 else { return nil }
        return interactive.first { applicationID($0) == ownerID }
    }

    static func shouldConfirm(isEnabled: Bool, paneCount: Int) -> Bool {
        isEnabled && paneCount > 1
    }

    /// Multiplexer tabs follow their close action, whose "Ask Each Time" is
    /// their confirmation.
    static func closeTabNeedsConfirm(isEnabled: Bool, closesViaMultiplexer: Bool) -> Bool {
        isEnabled && !closesViaMultiplexer
    }

    static func targetExists(pendingID: UUID?, livePaneIDs: [UUID]) -> Bool {
        guard let pendingID else { return false }
        return livePaneIDs.contains(pendingID)
    }
}

/// A tab close awaiting confirmation. `lastPaneID` is set when ⌘W on the
/// tab's only pane started it.
nonisolated struct PendingTabClose: Equatable, Sendable {
    let tabID: UUID
    let lastPaneID: UUID?
}
