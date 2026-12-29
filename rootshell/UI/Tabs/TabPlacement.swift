//
//  TabPlacement.swift
//  rootshell
//
//  Which app window and position a multiplexer server's tabs take. Shared by
//  tmux control mode, Rex, herdr and herdr-core.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit
import os

/// A connection that shows a server's windows as tabs, in one app window or
/// several. Its gateway's window is home.
@MainActor
protocol TabProjecting: AnyObject {
    var projectionOwnerID: UUID { get }
    /// In the server's order.
    var projectedTabs: [TabModel] { get }
    /// The same tabs in no order, for lookups.
    var openTabs: [TabModel] { get }
    var homeModel: TabsModel? { get }
    /// False when only one tab at a time gets live content.
    var spansWindows: Bool { get }
    func gatewayDidMove(toWindow windowId: String, model: TabsModel)
    /// Puts the tabs in the server's order, in the places they hold.
    func applyServerOrder()
    /// The user moved these tabs of `model`'s window, listed in its order.
    func commitOrder(of moved: [TabModel], in model: TabsModel)
    /// Home is closing: take the projected tabs down while it still can.
    func homeWindowWillClose()
}

extension TabProjecting {
    var spansWindows: Bool { true }

    var gatewayTab: TabModel? {
        homeModel?.tabs.first { $0.splitTree.contains { $0.uuid == projectionOwnerID } }
    }

    /// The windows `tabs` are in, each once.
    func hostModels(of tabs: [TabModel]) -> [TabsModel] {
        tabs.reduce(into: []) { models, tab in
            if let model = tab.hostModel, !models.contains(where: { $0 === model }) { models.append(model) }
        }
    }

    /// Whether `model`'s window shows the gateway or any projected tab.
    func isHosted(by model: TabsModel) -> Bool {
        homeModel === model || openTabs.contains { $0.hostModel === model }
    }

    /// The projected tab in the window the user is working in. Nil when that
    /// window shows something else, whatever other windows show.
    var keyTab: TabModel? {
        openTabs.first { $0.isSelectedInWindow && TabPlacement.isKeyWindow($0.windowId) }
    }

    /// The projected tab that stands for this connection: the key window's,
    /// else home's, else any showing. Not a target for the user's actions.
    var frontTab: TabModel? {
        let shown = openTabs.filter(\.isSelectedInWindow)
        guard shown.count > 1 else { return shown.first }
        return shown.first { TabPlacement.isKeyWindow($0.windowId) }
            ?? shown.first { $0.hostModel === homeModel } ?? shown[0]
    }
}

extension TabModel {
    /// The window this tab is in, or nil while it is in none.
    var hostModel: TabsModel? {
        tabsModel.flatMap { $0.tab(withID: id) === self ? $0 : nil }
    }

    var slot: TabSlot { placementKey.map(TabSlot.remote) ?? .local(id) }

    func selectInWindow() {
        guard let model = hostModel else { return }
        model.selectedTabID = id
        model.pendingScrollToTabID = id
    }

    /// Selects the tab and brings its window forward.
    func show() {
        selectInWindow()
        if hostModel != nil { TabPlacement.activateWindow(windowId) }
    }
}

@MainActor
enum TabPlacement {
    private nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "TabPlacement")

    // MARK: - Connections

    static var projections: [any TabProjecting] {
        RexController.all + HerdrController.all + HerdrCoreController.all + TmuxController.all
    }

    static func projection(of tab: TabModel) -> (any TabProjecting)? {
        projections.first { projection in
            tab.projectionOwnerID == projection.projectionOwnerID
                || tab.splitTree.contains { $0.uuid == projection.projectionOwnerID }
        }
    }

    /// The connection using each server's saved layout. A second connection to
    /// the same server opens its tabs as if nothing were saved.
    private static var layoutOwners: [String: UUID] = [:]

    /// Every saved tab of `server`, wherever it goes. Empty for a connection
    /// that does not use the saved layout.
    static func rememberedKeys(of server: String, for projection: any TabProjecting) -> Set<RemoteTabKey> {
        guard claim(server, for: projection.projectionOwnerID) else { return [] }
        let layouts = windows.map(\.model.layout) + parked.map(\.layout) + WindowStateManager.shared.pendingLayouts
        return Set(layouts.flatMap(\.remoteKeys).filter { $0.server == server })
    }

    private static func claim(_ server: String, for owner: UUID) -> Bool {
        if let current = layoutOwners[server], current != owner,
           projections.contains(where: { $0.projectionOwnerID == current }) { return false }
        layoutOwners[server] = owner
        return true
    }

    /// Makes `home` the window of `server`'s gateway. If that was another
    /// window last time, the tabs that were with it there move over.
    private static func settle(_ server: String, in home: TabsModel) {
        guard !home.layout.isHome(of: server) else { return }
        var layout = home.layout
        layout.setHome(of: server, true)
        func move(_ old: inout TabLayout) {
            if old.isHome(of: server) { TabLayout.moveHome(of: server, from: &old, to: &layout) }
        }
        editSavedLayouts(move)
        for (_, model) in windows where model !== home { move(&model.layout) }
        home.layout = layout
    }

    // MARK: - Windows

    private static var windows: [(windowId: String, model: TabsModel)] { TmuxWindowRegistry.allWindows() }

    /// iPadOS leaves a covered window's last key state standing, so only those
    /// on screen count, and the only one there is it. Several without a known
    /// key one leave the question open. With none, another app is in front.
    static func isKeyWindow(_ windowId: String) -> Bool {
        guard let id = TerminalWindowRegistry.sceneSessionId(for: windowId) else { return false }
        let key = WindowFocusRegistry.shared.mostRecentKeySceneSessionId()
        let onScreen = Set(UIApplication.shared.connectedScenes.lazy
            .filter { $0.activationState == .foregroundActive && $0.session.role == .windowApplication }.map(\.session.persistentIdentifier))
        guard !onScreen.isEmpty else { return key == id }
        return onScreen.contains(id) && (key == id || onScreen.count == 1)
    }

    /// A window the system has not brought back since the app was launched.
    /// The connection another one waits for can be in it.
    static var unopenedWindow: UISceneSession? {
        guard WindowStateManager.shared.hasPendingRestoration else { return nil }
        return UIApplication.shared.openSessions.first { $0.scene == nil && $0.role == .windowApplication }
    }

    static func open(_ session: UISceneSession) {
        UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil) { error in
            logger.error("Failed to open a window: \(error.localizedDescription)")
        }
    }

    static func activateWindow(_ windowId: String) {
        guard !isKeyWindow(windowId), UIApplication.shared.applicationState == .active,
              let scene = TerminalWindowRegistry.scene(for: windowId) else { return }
        open(scene.session)
    }

    /// The gateway's own window comes last: it may hold a stand-in place for a
    /// tab whose window was closed at the time.
    private static func window(
        remembering key: RemoteTabKey, home: TabsModel, spansWindows: Bool
    ) -> (windowId: String, model: TabsModel)? {
        let matches = windows.filter { $0.model.layout.contains(key) }
        guard spansWindows else { return matches.first { $0.model === home } }
        return matches.first { $0.model !== home } ?? matches.first
    }

    /// The window the user is working in.
    static var frontWindow: (windowId: String, model: TabsModel)? {
        windows.first { isKeyWindow($0.windowId) }
    }

    static func window(showingPane paneID: UUID) -> (windowId: String, model: TabsModel)? {
        windows.first { $0.model.tabs.contains { $0.splitTree.contains { $0.uuid == paneID } } }
    }

    // MARK: - New tabs

    /// Adds a server's tab where the user last had it, else after the last of
    /// `preceding` in the window that asked for it, else at the end.
    static func insert(
        _ tab: TabModel, as key: RemoteTabKey?, for projection: any TabProjecting,
        requestedIn windowId: String? = nil, after preceding: [TabModel] = []
    ) {
        guard let home = projection.homeModel else { return }
        if let key, claim(key.server, for: projection.projectionOwnerID) {
            tab.placementKey = key
            settle(key.server, in: home)
            if let place = window(remembering: key, home: home, spansWindows: projection.spansWindows) {
                tab.windowId = place.windowId
                insertRemembered(tab, in: place.model, isHome: place.model === home)
                return
            }
            if projection.spansWindows { reopenWindow(holding: key) }
        }
        let host = projection.spansWindows ? windowId.flatMap(TmuxWindowRegistry.tabsModel) ?? home : home
        if host !== home, let windowId { tab.windowId = windowId }
        let anchor = preceding.last { $0.hostModel === host }.flatMap { host.index(of: $0.id) }
        host.tabs.insert(tab, at: anchor.map { $0 + 1 } ?? host.tabs.count)
        if host !== home, host.selectedTabID == nil, !tab.isHiddenTmuxWindow { tab.selectInWindow() }
    }

    private static func insertRemembered(_ tab: TabModel, in model: TabsModel, isHome: Bool) {
        guard let key = tab.placementKey else { return }
        // Only a window that has closed is worth opening again for it.
        for index in parked.indices { parked[index].layout.forget([key]) }
        parked.removeAll { $0.layout.remoteKeys.isEmpty }
        // The live tab replaces a placeholder restored for the same window.
        if let placeholder = model.tabs.first(where: { $0 !== tab && $0.awaitingTmuxReconcile && $0.placementKey == key }),
           let index = model.index(of: placeholder.id) {
            let wasSelected = model.selectedTabID == placeholder.id, awaited = model.validAwaitedSelection
            let group = model.tabGroupOverrides.removeValue(forKey: placeholder.id)
            ThemeOverrideManager.shared.moveTabOverride(from: placeholder.id, to: tab.id)
            model.tabs[index] = tab
            restoreGroup(of: tab, in: model, saved: group)
            if let points = placeholder.tmuxFontSizeOverride, tab.tmuxFontSizeOverride == nil,
               let windowId = tab.tmuxWindowId {
                TmuxController.controller(forWindowTab: tab)?.setFontSize(windowId: windowId, points: points)
            }
            if wasSelected { model.select(tab, stillAwaiting: awaited) }
            return
        }
        // Read before the insertion, which can change the selection.
        if model.selectedTabID == nil, model.awaitedSelection == nil { model.awaitSelection(model.layout.selected) }
        model.tabs.insert(tab, at: model.layout.insertionIndex(for: key, among: model.slots) ?? model.tabs.count)
        restoreGroup(of: tab, in: model)
        // Home has its own rules for what to show while it reconnects.
        if !isHome, !tab.isHiddenTmuxWindow { model.selectAwaited(tab) }
    }

    private static func restoreGroup(of tab: TabModel, in model: TabsModel, saved: TabGroupID? = nil) {
        let remembered = tab.placementKey.flatMap { model.layout.groups[$0] }.flatMap(TabGroupID.init(rawValue:))
        if let group = remembered ?? saved { model.tabGroupOverrides[tab.id] = group }
    }

    /// A tab on screen learns which server window it is, and takes the place
    /// saved for that one.
    static func identify(_ tab: TabModel, as key: RemoteTabKey, for projection: any TabProjecting) {
        guard claim(key.server, for: projection.projectionOwnerID), tab.placementKey != key else { return }
        projection.homeModel.map { settle(key.server, in: $0) }
        guard let model = tab.hostModel, let home = projection.homeModel,
              let place = window(remembering: key, home: home, spansWindows: projection.spansWindows) else {
            let model = tab.hostModel
            tab.placementKey = key
            model?.layout.identify(tab.id, as: key)
            if projection.spansWindows { reopenWindow(holding: key) }
            return
        }
        tab.placementKey = key
        if place.model !== model {
            closeEmptied(relocate([tab], to: place.windowId) { _ in
                insertRemembered(tab, in: place.model, isHome: place.model === home)
            }, of: projection)
            return
        }
        var tabs = model.tabs.filter { $0 !== tab }
        let index = model.layout.insertionIndex(for: key, among: tabs.map(\.slot)) ?? tabs.count
        tabs.insert(tab, at: index)
        model.tabs = tabs
        restoreGroup(of: tab, in: model)
    }

    /// Another server answered on this connection, so places saved for the
    /// last one say nothing about its windows.
    static func serverDidChange(from old: String, for projection: any TabProjecting, isGone: Bool) {
        if isGone { forgetServer(old) }
        if layoutOwners[old] == projection.projectionOwnerID { layoutOwners[old] = nil }
        let tabs = projection.projectedTabs.filter { $0.placementKey?.server == old }
        for tab in tabs { tab.placementKey = nil }
        for model in projection.hostModels(of: tabs) { model.layout.absorb(live: model.slots) }
        gather(tabs, for: projection)
    }

    // MARK: - Server order

    /// Puts a server's tabs in its order, in the places they already hold in
    /// each window. True when a drag is under way and it has to run again.
    @discardableResult
    static func arrange(_ ordered: [TabModel], group: TabGroupID? = nil, defersForDrag: Bool = false) -> Bool {
        var deferred = false
        for (_, model) in windows {
            let wanted = ordered.filter { $0.hostModel === model }
            guard !wanted.isEmpty else { continue }
            let ids = Set(wanted.map(\.id))
            let slots = model.tabs.indices.filter { ids.contains(model.tabs[$0].id) }
            guard slots.count == wanted.count else { continue }
            // Hover moves are local until drop.
            if defersForDrag, wanted.contains(where: {
                TabTransferCoordinator.shared.isActiveDrag(sourceWindowId: $0.windowId, tabID: $0.id)
            }) {
                deferred = true
                continue
            }
            if zip(slots, wanted).contains(where: { model.tabs[$0] !== $1 }) {
                // One assignment: each write to `tabs` runs its whole didSet.
                var tabs = model.tabs
                for (slot, tab) in zip(slots, wanted) { tabs[slot] = tab }
                model.tabs = tabs
            }
            // A remembered drag in the grouped tab bar must not mask the
            // server's order, even when `tabs` already follows it.
            if let group { model.synchronizeGroupOrder(wanted.map(\.id), in: group) }
        }
        return deferred
    }

    /// After the user moved `tabs`: their servers take the new order, or put
    /// back the one they insist on.
    static func commitOrder(of tabs: [TabModel], in model: TabsModel) {
        guard !model.isProjectGroupingActive else { return }
        let ids = Set(tabs.map(\.id))
        let moved = model.tabs.filter { ids.contains($0.id) }
        for projection in projections {
            let open = Set(projection.openTabs.map(\.id))
            let own = moved.filter { open.contains($0.id) }
            if !own.isEmpty { projection.commitOrder(of: own, in: model) }
        }
    }

    /// Takes tabs the server closed out of their windows, and picks what each
    /// window shows next. `followed` maps a closed tab to the one its pane
    /// went to.
    static func remove(
        _ stale: [TabModel], of projection: any TabProjecting,
        followed: [UUID: UUID] = [:], landsOnGateway: Bool = false
    ) {
        let removed = Set(stale.map(\.id))
        for model in projection.hostModels(of: stale) {
            let selected = model.selectedTabID
            let successor = selected.flatMap { followed[$0] } ?? model.selectionAfterRemovingTabs(removed)
            model.tabs.removeAll { removed.contains($0.id) }
            guard let selected, removed.contains(selected) else { continue }
            let gateway = model === projection.homeModel ? projection.gatewayTab?.id : nil
            let visible = model.tabs.filter { !$0.isHiddenTmuxWindow }
            model.selectedTabID = (landsOnGateway ? gateway : nil)
                ?? visible.first { $0.id == successor }?.id
                ?? visible.first { $0.projectionOwnerID == projection.projectionOwnerID && $0.id != gateway }?.id
                ?? gateway ?? visible.first?.id
            model.pendingScrollToTabID = model.selectedTabID
        }
    }

    // MARK: - Moving

    /// A tab the user asked for in one window opens there, even if the
    /// server's own news of it came first.
    static func bring(_ tab: TabModel, to windowId: String?, for projection: any TabProjecting) {
        guard let windowId, windowId != tab.windowId, projection.spansWindows,
              tab.hostModel != nil else { return }
        closeEmptied(relocate([tab], to: windowId) { $0.tabs.append(tab) }, of: projection)
        projection.applyServerOrder()
    }

    /// Takes live tabs out of their windows and gives them to another, where
    /// `insert` places them. Returns the windows this left empty.
    static func relocate(
        _ tabs: [TabModel], to windowId: String, isFocused: Bool? = nil, insert: (TabsModel) -> Void
    ) -> [String] {
        guard let destination = TerminalWindowRegistry.tabsModel(for: windowId) else { return [] }
        let isFocused = isFocused ?? isKeyWindow(windowId)
        let moving = tabs.filter { $0.windowId != windowId }
        var emptied: [String] = []
        for sourceId in Set(moving.map(\.windowId)) {
            guard let source = TerminalWindowRegistry.tabsModel(for: sourceId) else { continue }
            let ids = Set(moving.lazy.filter { $0.windowId == sourceId }.map(\.id))
            source.tabs.removeAll { ids.contains($0.id) }
            for id in ids { source.tabGroupOverrides.removeValue(forKey: id) }
            RexController.dropStrandedCopies(in: source, after: moving)
            source.repairSelectionIfNeeded()
            if source.tabs.isEmpty {
                emptied.append(sourceId)
            } else {
                TerminalWindowRegistry.refreshSelectionAfterMutation(in: sourceId, allowFocus: true)
            }
        }
        forget(Set(tabs.compactMap(\.placementKey)), except: destination)
        for tab in moving {
            let sourceId = tab.windowId
            tab.retargetWindow(to: windowId, isWindowFocused: isFocused)
            TerminalWindowRegistry.rebindCallbacks(for: tab, in: windowId)
            MainAlertController.movePrompts(for: tab, from: sourceId, to: windowId)
        }
        insert(destination)
        for projection in projections where moving.contains(where: { tab in
            tab.splitTree.contains { $0.uuid == projection.projectionOwnerID }
        }) {
            projection.gatewayDidMove(toWindow: windowId, model: destination)
            // Tabs that did not come along are now ones put elsewhere.
            for server in layoutOwners.filter({ $0.value == projection.projectionOwnerID }).keys {
                for (_, model) in windows { model.layout.setHome(of: server, model === destination) }
            }
        }
        return emptied
    }

    /// Brings a connection's tabs into its gateway's window, right after the
    /// gateway, leaving that window's selection alone.
    private static func gather(_ tabs: [TabModel], for projection: any TabProjecting) {
        guard let home = projection.homeModel, let homeId = windowId(of: home) else { return }
        let away = tabs.filter { $0.windowId != homeId }
        guard !away.isEmpty else { return }
        closeEmptied(relocate(away, to: homeId) { model in
            let family = [projection.gatewayTab].compactMap { $0 } + projection.projectedTabs
            let last = family.compactMap { $0.hostModel === model ? model.index(of: $0.id) : nil }.max()
            model.tabs.insert(contentsOf: away, at: last.map { $0 + 1 } ?? model.tabs.count)
        }, of: projection)
        projection.applyServerOrder()
        TerminalWindowRegistry.refreshSelectionAfterMutation(in: homeId, allowFocus: false)
    }

    private static func windowId(of model: TabsModel) -> String? {
        windows.first { $0.model === model }?.windowId
    }

    /// `projection`'s own window comes forward for one that was in front:
    /// iPadOS would go to the Home Screen.
    private static func closeEmptied(_ windowIds: [String], of projection: any TabProjecting) {
        for id in windowIds where id != closingWindowId {
            // Closed first: iPadOS refuses it for a window already covered.
            let wasInFront = isKeyWindow(id)
            TabTransferCoordinator.shared.closeEmptiedWindow(id)
            if wasInFront, let home = projection.homeModel.flatMap(windowId(of:)), home != id { activateWindow(home) }
        }
    }

    /// Stock herdr took over: only one tab at a time is live.
    static func gatherHome(_ projection: any TabProjecting) {
        gather(projection.projectedTabs, for: projection)
    }

    // MARK: - Closing windows

    private static var closingWindowId: String?

    /// Before a window's own cleanup: tabs it shows for a gateway elsewhere go
    /// back to that one's window.
    static func returnBorrowedTabs(from model: TabsModel, windowId: String) {
        closingWindowId = windowId
        defer { closingWindowId = nil }
        for projection in projections where projection.homeModel !== model {
            gather(projection.projectedTabs.filter { $0.hostModel === model }, for: projection)
        }
    }

    /// Ends the connections whose gateways are in a closing window.
    static func windowWillClose(_ windowId: String, model: TabsModel) {
        closingWindowId = windowId
        defer { closingWindowId = nil }
        for projection in projections where projection.homeModel === model { projection.homeWindowWillClose() }
    }

    /// What a projected tab shows as its server takes it away. A closing
    /// window cleans up its own local panes: closing them inside scene
    /// teardown can wedge UIKit.
    static func playDeparture(of tab: TabModel) {
        guard tab.windowId != closingWindowId else { return }
        tab.playCloseEffect()
        tab.closeMultiplexerLocalPanes()
    }

    // MARK: - Detached servers

    /// Windows that closed when their last server detached.
    private(set) static var parked: [ParkedWindow] = []
    /// Parked windows to ask the system for, then those asked for that have
    /// not appeared yet.
    private static var reopenQueue: [String] = []
    private static var reopenRequested: [String] = []

    static func restoreParked(_ saved: [ParkedWindow]?) { parked = saved ?? [] }

    /// iPadOS would push a window in front of what the user is doing.
    private static var reopensWindows: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    /// A connection ended and its tabs are gone.
    static func projectionDidEnd(_ projection: any TabProjecting) {
        parkEmptiedWindows(of: projection)
        layoutOwners = layoutOwners.filter { $0.value != projection.projectionOwnerID }
    }

    /// Windows that held nothing but tabs of a detached session or server
    /// close, and are kept for its return.
    static func parkEmptiedWindows(of projection: any TabProjecting) {
        let servers = Set(layoutOwners.filter { $0.value == projection.projectionOwnerID }.keys)
        for (windowId, model) in windows
        where model !== projection.homeModel && model.tabs.isEmpty && windowId != closingWindowId
            && model.layout.remoteKeys.contains(where: { servers.contains($0.server) }) {
            if reopensWindows {
                parked.removeAll { $0.id == windowId }
                parked.append(ParkedWindow(id: windowId, layout: model.layoutForPersistence, frame: frame(of: windowId)))
            } else {
                // iPadOS only closes a window that is on screen. One that
                // stays takes its tabs back when the server returns.
                model.awaitServerTabs()
            }
            closeEmptied([windowId], of: projection)
        }
    }

    private static func frame(of windowId: String) -> [Double]? {
        #if targetEnvironment(macCatalyst)
        guard let frame = TerminalWindowRegistry.scene(for: windowId)?.effectiveGeometry.systemFrame else { return nil }
        return [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        #else
        return nil
        #endif
    }

    private static func reopenWindow(holding key: RemoteTabKey) {
        guard reopensWindows, let window = parked.first(where: { $0.layout.contains(key) }),
              !(reopenQueue + reopenRequested).contains(window.id) else { return }
        reopenQueue.append(window.id)
        guard reopenQueue.count == 1 else { return }
        // After the whole attach, so each window finds all its tabs.
        DispatchQueue.main.async {
            let queued = reopenQueue
            reopenQueue = []
            reopenRequested += queued
            for id in queued {
                UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil) { error in
                    Task { @MainActor in reopenRequested.removeAll { $0 == id } }
                    logger.error("Failed to reopen a window: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Fills a new window with the tabs of one that closed on detach. Its old
    /// frame comes back too, when it is known. Nil when none is waiting.
    static func claimReopenedWindow(_ windowId: String, model: TabsModel) -> ParkedWindow? {
        while let id = reopenRequested.first {
            reopenRequested.removeFirst()
            guard let index = parked.firstIndex(where: { $0.id == id }) else { continue }
            let window = parked.remove(at: index)
            model.restoreLayout(window.layout)
            pull(into: windowId, model: model)
            if !model.tabs.isEmpty { return window }
            // Its server went away again. The next attach asks for it anew.
            model.restoreLayout(TabLayout())
            parked.append(window)
        }
        return nil
    }

    /// A window is back: tabs it remembers that opened elsewhere meanwhile
    /// join it.
    static func pull(into windowId: String, model: TabsModel) {
        let keys = Set(model.layout.remoteKeys)
        guard !keys.isEmpty else { return }
        var moved = false
        for projection in projections where projection.spansWindows && projection.homeModel !== model {
            let tabs = projection.projectedTabs.filter {
                $0.windowId != windowId && $0.placementKey.map(keys.contains) == true
            }
            guard !tabs.isEmpty else { continue }
            moved = true
            closeEmptied(relocate(tabs, to: windowId) { model in
                for tab in tabs { insertRemembered(tab, in: model, isHome: false) }
            }, of: projection)
            projection.applyServerOrder()
        }
        if moved { TerminalWindowRegistry.refreshSelectionAfterMutation(in: windowId, allowFocus: false) }
    }

    // MARK: - Forgetting

    /// The server closed the window, or the user put its tab somewhere else.
    static func forget(_ keys: Set<RemoteTabKey>, except keeper: TabsModel? = nil) {
        guard !keys.isEmpty else { return }
        editSavedLayouts { $0.forget(keys) }
        for (_, model) in windows where model !== keeper { model.layout.forget(keys) }
    }

    private static func forgetServer(_ server: String) {
        func forget(in layout: inout TabLayout) {
            layout.forget(Set((layout.remoteKeys + layout.groups.keys).filter { $0.server == server }))
        }
        editSavedLayouts(forget)
        for (_, model) in windows { forget(in: &model.layout) }
    }

    private static func editSavedLayouts(_ edit: (inout TabLayout) -> Void) {
        for index in parked.indices { edit(&parked[index].layout) }
        parked.removeAll { $0.layout.remoteKeys.isEmpty }
        WindowStateManager.shared.editPendingLayouts(edit)
    }

    // MARK: - Reset

    /// Whether a reset would change anything.
    static func isCustomized(_ tabs: [TabModel], of projection: any TabProjecting) -> Bool {
        guard let home = projection.homeModel, !tabs.isEmpty else { return false }
        return tabs.contains { $0.hostModel !== home || home.tabGroupOverrides[$0.id] != nil }
            || !defaultOrder(of: tabs, in: home, for: projection).elementsEqual(home.tabs, by: ===)
    }

    /// `home`'s tabs with `tabs` in one block, in the server's order. Part of
    /// a server's tabs go beside their siblings, all of them beside the gateway.
    private static func defaultOrder(
        of tabs: [TabModel], in home: TabsModel, for projection: any TabProjecting
    ) -> [TabModel] {
        let ids = Set(tabs.map(\.id))
        var order = home.tabs.filter { !ids.contains($0.id) }
        let siblings = projection.projectedTabs.prefix { !ids.contains($0.id) }
        let anchor = siblings.last { $0.hostModel === home } ?? projection.gatewayTab
        let index = anchor.flatMap { tab in order.firstIndex { $0 === tab } }
        order.insert(contentsOf: tabs.filter { $0.hostModel === home }, at: index.map { $0 + 1 } ?? order.count)
        return order
    }

    /// Undoes the user's arrangement. `session` narrows it to one of the
    /// server's sessions.
    static func reset(_ projection: any TabProjecting, session: String? = nil) {
        guard let home = projection.homeModel else { return }
        let tabs = projection.projectedTabs.filter { session == nil || $0.rexSessionId == session }
        let keys = tabs.compactMap(\.placementKey)
        if session == nil { Set(keys.map(\.server)).forEach(forgetServer) } else { forget(Set(keys)) }
        gather(tabs, for: projection)
        for tab in tabs { home.clearGroupOverride(for: tab.id) }
        home.tabs = defaultOrder(of: tabs, in: home, for: projection)
        logger.info("Reset the layout of \(tabs.count) tabs")
    }
}

/// Undoes the user's own arrangement of a server's tabs. Nothing on the
/// server changes.
struct ResetTabLayoutButton: View {
    let projection: any TabProjecting
    var session: String?

    var body: some View {
        let tabs = projection.projectedTabs.filter { session == nil || $0.rexSessionId == session }
        Button("Reset Tab Layout", systemImage: "arrow.counterclockwise") {
            TabPlacement.reset(projection, session: session)
        }
        .disabled(!TabPlacement.isCustomized(tabs, of: projection))
    }
}

// MARK: - Connections

extension RexController: TabProjecting {
    var projectionOwnerID: UUID { gatewayUUID }
    var homeModel: TabsModel? { tabsModel }
    var projectedTabs: [TabModel] {
        // While a window moves between sessions both views can list it.
        var seen = Set<UUID>()
        return attachedSessionIDs.flatMap { id in
            (views[id]?.windows ?? []).compactMap { tabs[$0.windowId] }
                .filter { $0.rexSessionId == id && seen.insert($0.id).inserted }
        }
    }
    var openTabs: [TabModel] { Array(tabs.values) }
    /// Sessions can be mixed with each other, so each is put in order alone.
    func applyServerOrder() {
        for id in attachedSessionIDs {
            TabPlacement.arrange((views[id]?.windows ?? []).compactMap { tabs[$0.windowId] }.filter { $0.rexSessionId == id })
        }
    }
    func homeWindowWillClose() { stop() }
}

extension HerdrCoreController: TabProjecting {
    var projectionOwnerID: UUID { gatewayUUID }
    var homeModel: TabsModel? { tabsModel }
    var projectedTabs: [TabModel] {
        let listed = outline.addresses.compactMap { tabs[$0] }
        let ids = Set(listed.map(\.id))
        return listed + tabs.sorted { $0.key < $1.key }.map(\.value).filter { !ids.contains($0.id) }
    }
    var openTabs: [TabModel] { Array(tabs.values) }
    func applyServerOrder() { orderTabs() }
    /// Its order cannot be changed from here.
    func commitOrder(of moved: [TabModel], in model: TabsModel) { orderTabs() }
    func homeWindowWillClose() { stop() }
}

extension HerdrController: TabProjecting {
    var projectionOwnerID: UUID { gatewayUUID }
    var homeModel: TabsModel? { weakTabsModel }
    var projectedTabs: [TabModel] { projectedTabOrder().compactMap { tabs[$0] } }
    var openTabs: [TabModel] { Array(tabs.values) }
    /// Stock herdr draws one tab at a time for each client.
    var spansWindows: Bool { mode == .raw }
    func applyServerOrder() { reorderTabs() }
    func homeWindowWillClose() { stop() }
}

extension TmuxController: TabProjecting {
    var projectionOwnerID: UUID { ownerTerminalUUIDForNotifications }
    var homeModel: TabsModel? { TmuxWindowRegistry.tabsModel(for: gatewayWindowId) }
    var projectedTabs: [TabModel] { openTabs.sorted { $0.tmuxWindowIndex < $1.tmuxWindowIndex } }
    func applyServerOrder() { TabPlacement.arrange(projectedTabs) }
    func homeWindowWillClose() { if hasProjectedWindows { hostWindowWillClose() } }
}
