#if targetEnvironment(macCatalyst)
import UIKit

/// Process-wide so closing the last pane of a window is also reversible.
/// Keep only values, never a view, PTY, or an executable startup command.
@MainActor
final class ClosedLocalTabs {
    static let shared = ClosedLocalTabs()

    struct Entry {
        let tab: SerializableTab
        let scrollback: [UUID: Data]
        let theme: String?
        let group: TabGroupID?

        var byteCount: Int { scrollback.values.reduce(0) { $0 + $1.count } }
    }

    private var entries: [Entry] = []
    private var bytes = 0
    private var windowRequest: UUID? {
        didSet {
            if !entries.isEmpty { UIMenuSystem.main.setNeedsRebuild() }
        }
    }
    var canReopen: Bool { !entries.isEmpty && windowRequest == nil }
    var last: Entry? { entries.last }

    func requestWindow() -> UUID {
        let request = UUID()
        windowRequest = request
        return request
    }

    func cancelWindowRequest(_ request: UUID) {
        if windowRequest == request { windowRequest = nil }
    }

    /// An arriving window consumes the request even if it has other content
    /// or rebuilding the tab fails. Only a successful restore pops the entry.
    func consumeWindowRequest() -> Bool {
        guard windowRequest != nil else { return false }
        windowRequest = nil
        return true
    }

    func push(_ entry: Entry) {
        entries.append(entry)
        if entries.count == 1 { UIMenuSystem.main.setNeedsRebuild() }
        bytes += entry.byteCount
        // Keep at least the newest tab, even with many large splits.
        while entries.count > 20 || (entries.count > 1 && bytes > 64 * 1024 * 1024) {
            let oldest = entries.removeFirst()
            bytes -= oldest.byteCount
            for id in oldest.tab.splitTree.allTerminalIds {
                LocalShellHistory.remove(id)
            }
        }
    }

    func didReopen() {
        guard let entry = entries.popLast() else { return }
        bytes -= entry.byteCount
        if entries.isEmpty { UIMenuSystem.main.setNeedsRebuild() }
    }
}
#endif
