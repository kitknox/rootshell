//
//  TabWindowTransfer.swift
//  rootshell
//
//  Cross-window tab transfer support. A transfer moves the live TabModel and
//  its TerminalView instances; it must not go through close/restore paths.
//

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import os

struct TerminalWindowTransferTarget: Identifiable, Hashable {
    let id: String
    let title: String
    let tabCount: Int
}

extension Notification.Name {
    static let tabTransferEmptiedWindow = Notification.Name("com.rootshell.tabTransferEmptiedWindow")
    static let tabTransferDragStateChanged = Notification.Name("com.rootshell.tabTransferDragStateChanged")
}

@MainActor
enum TerminalWindowRegistry {
    private final class WeakModel {
        weak var model: TabsModel?
        var sceneSessionId: String?
        var refreshSelectionAfterMutation: ((Bool) -> Void)?
        var rebindTabCallbacks: ((TabModel) -> Void)?

        init(
            _ model: TabsModel,
            refreshSelectionAfterMutation: ((Bool) -> Void)?,
            rebindTabCallbacks: ((TabModel) -> Void)?
        ) {
            self.model = model
            self.refreshSelectionAfterMutation = refreshSelectionAfterMutation
            self.rebindTabCallbacks = rebindTabCallbacks
        }
    }

    private static var models: [String: WeakModel] = [:]

    static func register(
        _ tabsModel: TabsModel,
        windowId: String,
        refreshSelectionAfterMutation: ((Bool) -> Void)? = nil,
        rebindTabCallbacks: ((TabModel) -> Void)? = nil
    ) {
        models[windowId] = WeakModel(
            tabsModel,
            refreshSelectionAfterMutation: refreshSelectionAfterMutation,
            rebindTabCallbacks: rebindTabCallbacks
        )
    }

    static func updateSceneSessionId(_ sceneSessionId: String?, for windowId: String) {
        guard let weakModel = models[windowId] else { return }
        weakModel.sceneSessionId = sceneSessionId
    }

    static func unregister(windowId: String) {
        models.removeValue(forKey: windowId)
    }

    static func tabsModel(for windowId: String) -> TabsModel? {
        models[windowId]?.model
    }

    static func allTabsModels() -> [TabsModel] {
        models.values.compactMap(\.model)
    }

    #if DEBUG
    static var registeredWindowIDs: [String] { Array(models.keys) }
    #endif

    static func sceneSessionId(for windowId: String) -> String? {
        models[windowId]?.sceneSessionId
    }

    static func scene(for windowId: String) -> UIWindowScene? {
        guard let id = sceneSessionId(for: windowId) else { return nil }
        return UIApplication.shared.connectedScenes.lazy
            .compactMap { $0 as? UIWindowScene }
            .first { $0.session.persistentIdentifier == id }
    }

    static func refreshSelectionAfterMutation(in windowId: String, allowFocus: Bool) {
        models[windowId]?.refreshSelectionAfterMutation?(allowFocus)
    }

    static func rebindCallbacks(for tab: TabModel, in windowId: String) {
        models[windowId]?.rebindTabCallbacks?(tab)
    }

    static func targets(excluding sourceWindowId: String) -> [TerminalWindowTransferTarget] {
        models
            .compactMap { windowId, weakModel -> TerminalWindowTransferTarget? in
                guard windowId != sourceWindowId,
                      let model = weakModel.model else { return nil }
                let title = model.selectedTab?.title
                    ?? model.tabs.first?.title
                    ?? String(localized: "Window", comment: "Fallback app window title")
                return TerminalWindowTransferTarget(
                    id: windowId,
                    title: title,
                    tabCount: model.tabs.count
                )
            }
            .sorted { lhs, rhs in
                lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
    }
}

@MainActor
final class TabTransferCoordinator {
    static let shared = TabTransferCoordinator()

    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "TabTransfer")
    nonisolated static let dragUTType = UTType(exportedAs: "com.ghostty.rootshell.tab-transfer")
    nonisolated static let activeDragExpiration: Duration = .seconds(30)

    struct DragPayload: Codable, Hashable {
        let sourceWindowId: String
        let tabIDs: [UUID]
        /// A sidebar section, which keeps its group wherever it lands.
        let isSection: Bool
    }

    /// Tabs staged for transfer into a window that does not exist yet. A group
    /// or gateway move stages multiple ids; a single-tab move stages one.
    /// `sourceGroupingEnabled` is snapshotted here (not read at claim time) so
    /// the new window can inherit the source's grouped-mode state even after the
    /// source window has been mutated or destroyed by the move.
    private struct PendingNewWindow: Equatable {
        let sourceWindowId: String
        let tabIDs: [UUID]
        let sourceGroupingEnabled: Bool
    }

    private var pendingNewWindow: PendingNewWindow?
    private var activeDragPayload: DragPayload?

    private init() {}

    // MainActor-isolated (inherited from the type): reads the @MainActor
    // `UIDevice.current`. All call sites are MainActor UI code, so keeping this
    // isolated preserves compile-time enforcement rather than a runtime assume.
    static var canOfferWindowTransfers: Bool {
        #if targetEnvironment(macCatalyst) || os(visionOS)
        return true
        #else
        return UIDevice.current.userInterfaceIdiom != .phone
        #endif
    }

    func beginDrag(sourceWindowId: String, tabIDs: [UUID], isSection: Bool = false) -> NSItemProvider {
        let payload = DragPayload(sourceWindowId: sourceWindowId, tabIDs: tabIDs, isSection: isSection)
        activeDragPayload = payload
        notifyDragStateChanged()
        scheduleDragExpiration(for: payload)
        let provider = NSItemProvider()
        if let data = try? JSONEncoder().encode(payload) {
            provider.registerDataRepresentation(
                forTypeIdentifier: Self.dragUTType.identifier,
                visibility: .all
            ) { completion in
                completion(data, nil)
                return nil
            }
        }
        provider.suggestedName = tabIDs.first?.uuidString
        return provider
    }

    func clearDrag() {
        guard activeDragPayload != nil else { return }
        activeDragPayload = nil
        notifyDragStateChanged()
    }

    func isActiveDrag(sourceWindowId: String, tabID: UUID) -> Bool {
        #if targetEnvironment(macCatalyst)
        let titlebar = TabDragState.shared
        if titlebar.isDragging(windowId: sourceWindowId), titlebar.draggedTabID == tabID { return true }
        #endif
        return draggedTabIDs(from: sourceWindowId).contains(tabID)
    }

    func draggedTabIDs(from sourceWindowId: String) -> [UUID] {
        activeDragPayload?.sourceWindowId == sourceWindowId ? activeDragPayload?.tabIDs ?? [] : []
    }

    func isDragFromAnotherWindow(than windowId: String) -> Bool {
        activeDragPayload.map { $0.sourceWindowId != windowId } ?? false
    }

    /// Tabs that closed during the drag are left out.
    private func openTabIDs(of payload: DragPayload) -> [UUID] {
        let model = TerminalWindowRegistry.tabsModel(for: payload.sourceWindowId)
        return payload.tabIDs.filter { model?.tab(withID: $0) != nil }
    }

    func canAcceptActiveDrag(in destinationWindowId: String) -> Bool {
        guard let activeDragPayload,
              activeDragPayload.sourceWindowId != destinationWindowId else { return false }
        return canTransferEntireBatch(openTabIDs(of: activeDragPayload), in: activeDragPayload.sourceWindowId)
    }

    @discardableResult
    func receiveActiveDrag(
        in destinationWindowId: String,
        insertionIndex: Int? = nil,
        groupOverride: TabGroupID? = nil,
        isDestinationWindowFocused: Bool
    ) -> Bool {
        guard let payload = activeDragPayload,
              payload.sourceWindowId != destinationWindowId else { return false }
        defer { clearDrag() }
        return moveTabs(
            openTabIDs(of: payload),
            from: payload.sourceWindowId,
            to: destinationWindowId,
            insertionIndex: insertionIndex,
            group: payload.isSection ? .keep : groupOverride.map(GroupChoice.join) ?? .automatic,
            isDestinationWindowFocused: isDestinationWindowFocused
        )
    }

    /// Stage a group / gateway (multiple tabs) for a move into a window that
    /// will be created momentarily; `claimPendingTransfer` completes it once
    /// the destination scene comes up.
    func prepareMoveTabsToNewWindow(_ tabIDs: [UUID], from sourceWindowId: String) {
        guard Self.canOfferWindowTransfers,
              let sourceModel = TerminalWindowRegistry.tabsModel(for: sourceWindowId),
              !tabIDs.isEmpty else { return }
        let pending = PendingNewWindow(
            sourceWindowId: sourceWindowId,
            tabIDs: tabIDs,
            sourceGroupingEnabled: sourceModel.isGroupedModeEnabled
        )
        pendingNewWindow = pending
        schedulePendingNewWindowExpiration(for: pending)
    }

    func cancelPendingMoveTabsToNewWindow(_ tabIDs: [UUID], from sourceWindowId: String) {
        if let pending = pendingNewWindow,
           pending.sourceWindowId == sourceWindowId,
           pending.tabIDs == tabIDs {
            pendingNewWindow = nil
        }
    }

    @discardableResult
    func claimPendingTransfer(
        for destinationWindowId: String,
        isDestinationWindowFocused: Bool
    ) -> Bool {
        guard let pending = pendingNewWindow,
              pending.sourceWindowId != destinationWindowId else { return false }
        pendingNewWindow = nil
        let moved = moveTabs(
            pending.tabIDs,
            from: pending.sourceWindowId,
            to: destinationWindowId,
            insertionIndex: 0,
            isDestinationWindowFocused: isDestinationWindowFocused
        )
        // Inherit the source window's grouped-mode state so the moved group/
        // gateway stays grouped in the new window instead of flattening. Only
        // turn it on (source-off leaves the fresh window's default untouched).
        // moveTabs has already set selection + activeGroupID to the landing
        // tab, so the didSet adopts the correct group.
        if moved, pending.sourceGroupingEnabled,
           let destinationModel = TerminalWindowRegistry.tabsModel(for: destinationWindowId) {
            destinationModel.isGroupedModeEnabled = true
        }
        return moved
    }

    /// The group a moved tab joins at its destination.
    enum GroupChoice {
        /// The one it was in, so a group stays together.
        case keep
        case automatic
        case join(TabGroupID)
    }

    /// Move a set of tabs, such as a whole group or a gateway with its window
    /// tabs, to another window as one unit. It runs synchronously, so no
    /// server update can interleave.
    @discardableResult
    func moveTabs(
        _ tabIDs: [UUID],
        from sourceWindowId: String,
        to destinationWindowId: String,
        insertionIndex: Int? = nil,
        group: GroupChoice = .keep,
        isDestinationWindowFocused: Bool
    ) -> Bool {
        guard sourceWindowId != destinationWindowId,
              let sourceModel = TerminalWindowRegistry.tabsModel(for: sourceWindowId),
              let destinationModel = TerminalWindowRegistry.tabsModel(for: destinationWindowId) else {
            Self.logger.warning("Rejected transfer: missing source/destination")
            return false
        }

        // State can change between building the menu and choosing from it.
        // All or nothing: never move only a part of what was asked for.
        let requested = Set(tabIDs)
        guard !requested.isEmpty, canTransferEntireBatch(tabIDs, in: sourceWindowId) else {
            Self.logger.warning("Rejected transfer: not every tab can move")
            return false
        }
        let moving = sourceModel.tabs.filter { requested.contains($0.id) }
        let sourceGroups = moving.map { sourceModel.effectiveGroupID(for: $0) }

        let emptied = TabPlacement.relocate(
            moving, to: destinationWindowId, isFocused: isDestinationWindowFocused
        ) { model in
            let selected = model.selectedTabID.flatMap(model.index(of:)).map { $0 + 1 }
            let index = max(0, min(insertionIndex ?? selected ?? model.tabs.count, model.tabs.count))
            model.tabs.insert(contentsOf: moving, at: index)
            for (tab, sourceGroup) in zip(moving, sourceGroups) {
                if model.tabGroupOverrides[tab.id] != nil { model.clearGroupOverride(for: tab.id) }
                switch group {
                case .automatic: break
                case .join(let id): model.setGroupOverride(for: tab.id, to: id)
                case .keep:
                    if let sourceGroup, model.effectiveGroupID(for: tab) != sourceGroup {
                        model.setGroupOverride(for: tab.id, to: sourceGroup)
                    }
                }
            }
            // The gateway if it came along; never a hidden tmux window.
            let landing = moving.first { $0.isMultiplexerGateway && !$0.isHiddenTmuxWindow }
                ?? moving.first { !$0.isHiddenTmuxWindow } ?? moving[0]
            landing.selectInWindow()
            model.displayedTabID = landing.id
            if let group = model.effectiveGroupID(for: landing) { model.activeGroupID = group }
        }
        TerminalWindowRegistry.refreshSelectionAfterMutation(
            in: destinationWindowId, allowFocus: isDestinationWindowFocused)
        // A drop at a place of the user's choosing is a reorder. Any other move
        // takes the server's order, which its next update would bring anyway.
        if insertionIndex != nil {
            TabPlacement.commitOrder(of: moving, in: destinationModel)
        } else {
            let owners = Set(moving.compactMap(\.projectionOwnerID))
            for projection in TabPlacement.projections where owners.contains(projection.projectionOwnerID) {
                projection.applyServerOrder()
            }
        }
        emptied.forEach(closeEmptiedWindow)
        Self.logger.info("Moved \(moving.count) tabs from \(sourceWindowId) to \(destinationWindowId)")
        return true
    }

    /// Closes a window that has no tabs left, unless it is the only one.
    func closeEmptiedWindow(_ windowId: String) {
        guard windowId != "visor", let scene = TerminalWindowRegistry.scene(for: windowId),
              UIApplication.shared.connectedScenes.count(where: { $0 is UIWindowScene }) > 1 else { return }
        NotificationCenter.default.post(
            name: .tabTransferEmptiedWindow, object: nil, userInfo: ["windowId": windowId])
        let options = UIWindowSceneDestructionRequestOptions()
        options.windowDismissalAnimation = .standard
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: options) { error in
            Self.logger.error("Failed to close an emptied window: \(error.localizedDescription)")
        }
    }

    func notifyDragStateChanged() {
        NotificationCenter.default.post(name: .tabTransferDragStateChanged, object: nil)
    }

    private func scheduleDragExpiration(for payload: DragPayload) {
        Task { @MainActor in
            try? await Task.sleep(for: Self.activeDragExpiration)
            if activeDragPayload == payload {
                clearDrag()
            }
        }
    }

    func canTransfer(_ tab: TabModel) -> Bool {
        !tab.isHiddenTmuxWindow && !tab.awaitingTmuxReconcile && !tab.isRexStatusCopy
            && TabPlacement.projection(of: tab)?.spansWindows != false
    }

    /// Every tab can move on its own, or belongs to a server whose gateway and
    /// other tabs in this window come too. That lets hidden tmux windows and
    /// stock herdr's tabs travel, which must stay with their gateway.
    func canTransferEntireBatch(_ tabIDs: [UUID], in windowId: String) -> Bool {
        guard !tabIDs.isEmpty,
              let model = TerminalWindowRegistry.tabsModel(for: windowId) else { return false }
        let ids = Set(tabIDs)
        let tabs = model.tabs.filter { ids.contains($0.id) }
        guard tabs.count == ids.count else { return false }
        let families = Set(tabs.lazy.filter { !self.canTransfer($0) }.map(\.projectionOwnerID))
        return families.allSatisfy { owner in
            guard let owner, let gateway = TabPlacement.projections.first(where: { $0.projectionOwnerID == owner })?
                .gatewayTab, ids.contains(gateway.id) else { return false }
            return model.serverFamilyTabIDs(ownerID: owner).allSatisfy(ids.contains)
        }
    }

    private func schedulePendingNewWindowExpiration(for pending: PendingNewWindow) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            if pendingNewWindow == pending {
                pendingNewWindow = nil
            }
        }
    }
}

struct WindowTabTransferDropDelegate: DropDelegate {
    let windowId: String
    let insertionIndex: @MainActor () -> Int?
    let groupOverride: @MainActor () -> TabGroupID?
    let isWindowFocused: @MainActor () -> Bool

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    @MainActor
    func performDrop(info: DropInfo) -> Bool {
        TabTransferCoordinator.shared.receiveActiveDrag(
            in: windowId,
            insertionIndex: insertionIndex(),
            groupOverride: groupOverride(),
            isDestinationWindowFocused: isWindowFocused()
        )
    }
}

/// "Move to Window" for one tab, a group, or a gateway with its tabs. Renders
/// nothing unless all of them can move.
struct MoveToWindowMenu: View {
    let title: LocalizedStringKey
    let tabIDs: [UUID]
    let windowId: String
    var group: TabTransferCoordinator.GroupChoice = .keep
    let onMoveToNewWindow: () -> Void

    var body: some View {
        if TabTransferCoordinator.canOfferWindowTransfers,
           TabTransferCoordinator.shared.canTransferEntireBatch(tabIDs, in: windowId) {
            let targets = TerminalWindowRegistry.targets(excluding: windowId)
            Menu {
                ForEach(targets) { target in
                    Button {
                        TabTransferCoordinator.shared.moveTabs(
                            tabIDs, from: windowId, to: target.id, group: group, isDestinationWindowFocused: false)
                    } label: {
                        Label("\(target.title) (\(target.tabCount))", systemImage: "macwindow")
                    }
                }
                if !targets.isEmpty { Divider() }
                Button(action: onMoveToNewWindow) {
                    Label("New Window", systemImage: "plus.rectangle.on.rectangle")
                }
            } label: {
                Label(title, systemImage: "arrowshape.turn.up.right")
            }
        }
    }
}

/// Where a tab goes. A gateway moves its whole connection, and can undo the
/// user's arrangement of its server's tabs.
struct PlacementMenuItems: View {
    let tab: TabModel
    let tabsModel: TabsModel
    let windowId: String
    let onMoveToNewWindow: ([UUID]) -> Void

    var body: some View {
        if let projection = TabPlacement.projection(of: tab),
           tab.splitTree.contains(where: { $0.uuid == projection.projectionOwnerID }) {
            if projection.homeModel === tabsModel {
                let family = tabsModel.serverFamilyTabIDs(ownerID: projection.projectionOwnerID)
                MoveToWindowMenu(title: "Move Gateway to Window", tabIDs: family, windowId: windowId) {
                    onMoveToNewWindow(family)
                }
            }
            ResetTabLayoutButton(projection: projection)
        } else {
            MoveToWindowMenu(title: "Move to Window", tabIDs: [tab.id], windowId: windowId, group: .automatic) {
                onMoveToNewWindow([tab.id])
            }
        }
    }
}
