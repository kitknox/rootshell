import UIKit

/// Which tab surface a hover came from; each mounts its own anchor per tab.
enum TabHoverPreviewSource: Hashable {
    case topBar
    case sidebar
    case sidebarPane(UUID)

    var acceptsPaneDrops: Bool {
        if case .sidebarPane = self { return false }
        return true
    }
}

enum TabHoverPreviewActivation: String, CaseIterable, Sendable {
    case always
    case shift
    case command
    case option
    case control

    func isSatisfied(by physicalFlags: UIKeyModifierFlags) -> Bool {
        // Ignore toggle state (Caps Lock) but require the exact chord.
        let flags = physicalFlags.intersection([.shift, .command, .alternate, .control])
        switch self {
        case .always: return true
        case .shift: return flags == .shift
        case .command: return flags == .command
        case .option: return flags == .alternate
        case .control: return flags == .control
        }
    }
}

/// A late exit from a sibling must not cancel the current row's preview.
struct TabHoverInput {
    let tabID: UUID
    let source: TabHoverPreviewSource
    let beganAt: CFTimeInterval

    /// Modifier changes don't restart the dwell. A visible card slides immediately.
    func showDelay(at now: CFTimeInterval, isShowing: Bool) -> TimeInterval {
        isShowing ? 0 : max(0, 0.380 - max(0, now - beganAt))
    }

    func matches(_ id: UUID, _ origin: TabHoverPreviewSource) -> Bool {
        tabID == id && source == origin
    }
}
