import UIKit

/// The center swaps the two live panes. Edges insert on that side.
enum PaneDropZone: CaseIterable, Equatable {
    case left, right, top, bottom, swap

    static func calculate(at point: CGPoint, in bounds: CGRect) -> Self? {
        guard bounds.width > 0, bounds.height > 0, bounds.contains(point) else { return nil }
        let x = (point.x - bounds.minX) / bounds.width
        let y = (point.y - bounds.minY) / bounds.height
        let distance = min(x, 1 - x, y, 1 - y)
        if distance >= 0.32 { return .swap }
        if distance == x { return .left }
        if distance == 1 - x { return .right }
        if distance == y { return .top }
        return .bottom
    }

    var symbol: String {
        switch self {
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        case .top: "rectangle.tophalf.filled"
        case .bottom: "rectangle.bottomhalf.filled"
        case .swap: "arrow.left.arrow.right"
        }
    }

    var title: String {
        switch self {
        case .left: String(localized: "Move Left")
        case .right: String(localized: "Move Right")
        case .top: String(localized: "Move Above")
        case .bottom: String(localized: "Move Below")
        case .swap: String(localized: "Swap Panes")
        }
    }

    var direction: SplitTree<SplitPaneView>.NewDirection? {
        switch self {
        case .left: .left
        case .right: .right
        case .top: .up
        case .bottom: .down
        case .swap: nil
        }
    }

    func previewFrame(in bounds: CGRect) -> CGRect {
        switch self {
        case .swap: bounds
        case .left: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width / 2, height: bounds.height)
        case .right: CGRect(x: bounds.midX, y: bounds.minY, width: bounds.width / 2, height: bounds.height)
        case .top: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height / 2)
        case .bottom: CGRect(x: bounds.minX, y: bounds.midY, width: bounds.width, height: bounds.height / 2)
        }
    }

    /// Only integer pane IDs enter the control channel; never pane titles or text.
    func tmuxMoveCommand(source: Int, destination: Int) -> String? {
        guard source >= 0, destination >= 0, source != destination else { return nil }
        let flags: String
        switch self {
        case .swap: return "swap-pane -d -s %\(source) -t %\(destination)"
        case .left: flags = "-h -b"
        case .right: flags = "-h"
        case .top: flags = "-v -b"
        case .bottom: flags = "-v"
        }
        return "move-pane -d \(flags) -s %\(source) -t %\(destination)"
    }

    func tmuxMoveCommand(source: TmuxPaneMoveIdentity, destination: TmuxPaneMoveIdentity) -> String? {
        guard source.canMove(to: destination) else { return nil }
        return tmuxMoveCommand(source: source.paneID, destination: destination.paneID)
    }
}

struct TmuxPaneMoveIdentity {
    let ownerID: UUID
    let windowID: Int
    let paneID: Int

    func canMove(to destination: Self) -> Bool {
        ownerID == destination.ownerID && windowID == destination.windowID
            && windowID >= 0 && paneID >= 0 && destination.paneID >= 0 && paneID != destination.paneID
    }
}

/// herdr refuses a cross-tab swap, and a reconcile can rebind a pane's tab
/// while the drag is live, so the tab is part of the identity.
struct HerdrPaneMoveIdentity {
    let gatewayUUID: UUID
    let tabID: String
    let paneID: String

    func canSwap(with destination: Self) -> Bool {
        gatewayUUID == destination.gatewayUUID && tabID == destination.tabID
            && !paneID.isEmpty && !destination.paneID.isEmpty && paneID != destination.paneID
    }
}

/// Which placements the pane pair supports within a tab.
enum PaneMoveKind: Equatable {
    case insertOrSwap
    case swapOnly
}

/// Shared by drag previews and the commit path. Never move a native leaf into a
/// server-owned tree, or a tmux pane between gateways/windows via a local edit.
@MainActor
enum PaneMoveEligibility {
    static func allows(_ source: SplitPaneView, _ destination: SplitPaneView) -> Bool {
        kind(source, destination) != nil
    }

    /// Resolve each server binding before considering a pair local.
    static func kind(_ source: SplitPaneView, _ destination: SplitPaneView) -> PaneMoveKind? {
        guard source !== destination,
              !source.isDetachedForFullScreen, !destination.isDetachedForFullScreen else { return nil }
        let sourceTerminal = source.asTerminal
        let destinationTerminal = destination.asTerminal
        guard sourceTerminal?.isHerdrCorePane != true, destinationTerminal?.isHerdrCorePane != true else { return nil }
        // A Rex block moves only when its server moves it, and only beside
        // a block of its own session.
        switch (sourceTerminal?.rexPaneBinding, destinationTerminal?.rexPaneBinding) {
        case let (from?, to?):
            guard from.gatewayUUID == to.gatewayUUID, from.sessionID == to.sessionID, from.blockID != to.blockID,
                  RexController.controller(forGateway: from.gatewayUUID)?.isActive == true else { return nil }
            return .insertOrSwap
        case (nil, nil):
            break
        default:
            return nil
        }
        switch (sourceTerminal?.herdrPaneBinding, destinationTerminal?.herdrPaneBinding) {
        case let (from?, to?):
            return allowsHerdrSwap(from, to) ? .swapOnly : nil
        case (nil, nil):
            break
        // A herdr pane and a native or tmux pane never share a tree edit.
        default:
            return nil
        }
        switch (sourceTerminal?.tmuxPaneBinding, destinationTerminal?.tmuxPaneBinding) {
        case (nil, nil): return .insertOrSwap
        case let (from?, to?): return allowsTmuxMove(from, to) ? .insertOrSwap : nil
        default: return nil
        }
    }

    private static func allowsTmuxMove(
        _ source: Ghostty.TerminalView.TmuxPaneBinding,
        _ destination: Ghostty.TerminalView.TmuxPaneBinding
    ) -> Bool {
        let sourceID = TmuxPaneMoveIdentity(ownerID: source.parentUUID, windowID: source.windowId, paneID: source.paneId)
        let destinationID = TmuxPaneMoveIdentity(ownerID: destination.parentUUID, windowID: destination.windowId, paneID: destination.paneId)
        guard sourceID.canMove(to: destinationID),
              source.parentSurface == destination.parentSurface,
              let controller = TmuxController.controller(forOwnerSurface: source.parentSurface),
              controller.ownerTerminalUUIDForNotifications == source.parentUUID,
              controller.isActive else { return false }
        return true
    }

    private static func allowsHerdrSwap(
        _ source: Ghostty.TerminalView.HerdrPaneBinding,
        _ destination: Ghostty.TerminalView.HerdrPaneBinding
    ) -> Bool {
        let sourceID = HerdrPaneMoveIdentity(gatewayUUID: source.gatewayUUID, tabID: source.tabId, paneID: source.paneId)
        let destinationID = HerdrPaneMoveIdentity(gatewayUUID: destination.gatewayUUID, tabID: destination.tabId, paneID: destination.paneId)
        guard sourceID.canSwap(with: destinationID),
              let controller = HerdrController.controller(forGateway: source.gatewayUUID),
              controller.isActive, !controller.didEnd else { return false }
        return true
    }
}
