//
//  TmuxController+HiddenWindows.swift
//  rootshell
//
//  Hide a tmux window without killing it. Hidden state is UI-level: the
//  window stays alive on the server and the reconcile keeps updating its tab
//  (title, layout, panes at opacity 0 — the cost of an unselected tab); the
//  tab strip, sidebar, and tab navigation just skip it. The set persists in
//  the session's `@hidden` user option (see TmuxHiddenWindowsCodec for the
//  cross-client wire format) and is reloaded on every attach/session switch.
//
//  Note tmux emits NO notification when a user option changes, so a second
//  control-mode client of the same session sees a hidden-set change only at
//  its next attach. (id=tmux-hidden-windows)
//

import Foundation

extension Notification.Name {
    /// Posted (object: the gateway's owner terminal UUID) when this gateway's
    /// hidden-window set changed (hide/show action or an attach reload). The
    /// session dashboard refreshes on it; the sidebar follows the per-tab
    /// observable flag directly.
    static let tmuxHiddenWindowsDidChange = Notification.Name("tmuxHiddenWindowsDidChange")
}

extension TmuxController {
    func isWindowHidden(_ windowId: Int) -> Bool {
        hiddenWindowIds.contains(windowId)
    }

    /// Hide a projected window: flag its tab, move selection to the nearest
    /// visible neighbor if it was the selected one, and persist. The window
    /// keeps running on the server. Returns true when it actually hid the
    /// window; false on a no-op (controller inactive/ended, no such window, or
    /// already hidden) so callers can choose a real fallback rather than treat
    /// a silent no-op as a completed action. (id=tmux-tab-close-action)
    @discardableResult
    func hideWindow(windowId: Int) -> Bool {
        guard isActive, !didEnd,
              let tab = windowTab(forWindowId: windowId),
              !hiddenWindowIds.contains(windowId) else { return false }
        hiddenWindowIds.insert(windowId)
        tab.isHiddenTmuxWindow = true
        TmuxDebugLogger.shared.event("HIDDEN", "hide win=\(windowId) total=\(hiddenWindowIds.count)")
        moveSelectionOffTab(tab.id)
        // Hiding the last visible window while the gateway tab is hidden too:
        // moveSelectionOffTab only recovers when this tab was the SELECTED
        // one (its selectGatewayTab fallback auto-unhides); enforce the
        // invariant for the unselected case. (id=tmux-hidden-gateway)
        enforceGatewayVisibleWhenGroupHidden()
        saveHiddenChange(windowId: windowId, isHidden: true)
        postHiddenWindowsDidChange()
        return true
    }

    /// Restore a hidden window: clear the flag, re-arm its size pushes (they
    /// were suppressed while hidden and other clients may have resized the
    /// server window meanwhile), optionally select it, and persist.
    func showWindow(windowId: Int, andSelect: Bool = true) {
        guard hiddenWindowIds.remove(windowId) != nil else { return }
        windowTab(forWindowId: windowId)?.isHiddenTmuxWindow = false
        TmuxDebugLogger.shared.event("HIDDEN", "show win=\(windowId) total=\(hiddenWindowIds.count)")
        reArmWindowSize(windowId: windowId)
        resyncPaneSizes(windowId: windowId)
        if andSelect {
            selectWindowTab(windowId: windowId)
        }
        saveHiddenChange(windowId: windowId, isHidden: false)
        postHiddenWindowsDidChange()
    }

    /// The whole set goes to the server, so wait until it is known to be this
    /// server's.
    private func saveHiddenChange(windowId: Int, isHidden: Bool) {
        guard hiddenWindowsUnconfirmed else {
            persistHiddenWindowsToServer()
            saveHiddenMirror()
            return
        }
        if showsLastClient {
            // Unknown server: the edit can't be matched, so it won't last.
            unconfirmedHiddenEdits[windowId] = (isHidden, pushRouteServerIdentity ?? "")
            return
        }
        unconfirmedHiddenEdits[windowId] = (isHidden, nil)
        // The last query may have failed.
        if hiddenWindowsQuery == nil, let currentSessionId {
            confirmHiddenWindows(forSessionId: currentSessionId)
        }
    }

    /// Another client takes over, maybe of another server. The set on the server
    /// has to be asked for again, and edits not applied yet are tied to the
    /// server they were made on.
    func holdHiddenEdits() {
        hiddenWindowsUnconfirmed = true
        hiddenWindowsQuery?.cancel()
        hiddenWindowsQuery = nil
        for (windowId, edit) in unconfirmedHiddenEdits where edit.server == nil {
            unconfirmedHiddenEdits[windowId] = (edit.isHidden, pushRouteServerIdentity ?? "")
        }
    }

    /// Load the attached session's hidden set: the local mirror applies
    /// synchronously (no flash for locally-known hidden windows while the
    /// authoritative reply is in flight), then `show ... @hidden` converges.
    /// Called when the attached session's identity changes (attach/switch).
    func reloadHiddenWindows(forSessionId sessionId: Int) {
        if let connectionKey {
            let mirrored = TmuxHiddenWindowsStore.load(
                connectionKey: connectionKey, sessionId: sessionId)
            applyHiddenSet(mirrored)
        } else if !hiddenWindowIds.isEmpty {
            // No mirror identity (local gateway): clear the previous
            // session's set until the server answers.
            applyHiddenSet([])
        }
        unconfirmedHiddenEdits = [:]
        confirmHiddenWindows(forSessionId: sessionId)
    }

    /// Ask the server for its hidden set, which replaces ours.
    func confirmHiddenWindows(forSessionId sessionId: Int) {
        hiddenWindowsUnconfirmed = true
        hiddenWindowsQuery?.cancel()
        hiddenWindowsQuery = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.hiddenWindowsQuery = nil } }
            let body: String
            do {
                body = try await self.sendCommandWithReply(
                    "show -v -q -t \"$\(sessionId)\" @hidden")
            } catch {
                // Timeout / gateway ended: keep the mirror-seeded set.
                let message = (error as? TmuxCommandError)?.errorDescription ?? "\(error)"
                TmuxDebugLogger.shared.event("HIDDEN", "reload failed: \(message)")
                return
            }
            var server: String?
            if self.unconfirmedHiddenEdits.values.contains(where: { $0.server != nil }) {
                server = try? await self.queryServerIdentity()
                // "" marks an edit whose server is unknown.
                if server?.isEmpty == true { server = nil }
            }
            // The session may have switched again while the query was in
            // flight; a stale reply must not clobber the new session's set.
            guard !Task.isCancelled, self.currentSessionId == sessionId else { return }
            self.hiddenWindowsUnconfirmed = false
            let onServer = TmuxHiddenWindowsCodec.decode(body)
            var hidden = onServer
            let edits = self.unconfirmedHiddenEdits
            self.unconfirmedHiddenEdits = [:]
            for (windowId, edit) in edits
            where self.windowTab(forWindowId: windowId) != nil && (edit.server == nil || edit.server == server) {
                if edit.isHidden { hidden.insert(windowId) } else { hidden.remove(windowId) }
            }
            self.applyHiddenSet(hidden)
            if hidden != onServer { self.persistHiddenWindowsToServer() }
            self.saveHiddenMirror()
        }
    }

    /// Read another session's hidden set (dashboard display). Does not touch
    /// this gateway's own state.
    func fetchHiddenWindows(sessionId: Int) async throws -> Set<Int> {
        let body = try await sendCommandWithReply(
            "show -v -q -t \"$\(sessionId)\" @hidden")
        return TmuxHiddenWindowsCodec.decode(body)
    }

    /// Replace the in-memory hidden set and re-derive every projected tab's
    /// flag. Selection is repaired if it pointed at a now-hidden tab.
    private func applyHiddenSet(_ ids: Set<Int>) {
        let changed = hiddenWindowIds != ids
        hiddenWindowIds = ids
        applyHiddenFlagsToWindowTabs()
        // Another client's @hidden may converge to "all windows hidden" while
        // this client's gateway tab is hidden. (id=tmux-hidden-gateway)
        enforceGatewayVisibleWhenGroupHidden()
        ensureSelectionVisible()
        if changed { postHiddenWindowsDidChange() }
    }

    /// Persist the hidden set as the session's `@hidden` option. Fire and
    /// forget: the write is idempotent latest-wins, and a lost write heals on
    /// the next mutation. Also called by the prune path when another client
    /// kills a hidden window (internal, not private, for that).
    func persistHiddenWindowsToServer() {
        // ownerSurfaceFreed guards the gatewaySurfaceForCommands deref below
        // against the post-teardown UAF that doesn't set didEnd. ROOTSHELL-TMUX
        // (id=tmux-gateway-surface-freed)
        guard !didEnd, !isDetaching, !ownerSurfaceFreed, let sessionId = currentSessionId else { return }
        let value = TmuxHiddenWindowsCodec.encode(hiddenWindowIds)
        let cmd = "set -t \"$\(sessionId)\" @hidden \"\(value)\"\n"
        let data = Data(cmd.utf8)
        TmuxDebugLogger.shared.command(kind: "set @hidden", bytes: data.count)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            ghostty_surface_tmux_command(
                gatewaySurfaceForCommands,
                base.assumingMemoryBound(to: CChar.self),
                UInt(data.count))
        }
    }

    /// Mirror the current set locally for instant apply on the next attach.
    /// Also called by the prune path (internal, not private).
    func saveHiddenMirror() {
        guard let connectionKey, let sessionId = currentSessionId else { return }
        TmuxHiddenWindowsStore.save(
            hiddenWindowIds, connectionKey: connectionKey, sessionId: sessionId)
    }

    func postHiddenWindowsDidChange() {
        NotificationCenter.default.post(
            name: .tmuxHiddenWindowsDidChange,
            object: ownerTerminalUUIDForNotifications)
    }

    // MARK: - Gateway tab (id=tmux-hidden-gateway)
    //
    // The gateway tab can be hidden too, riding the same per-tab flag (so all
    // strip/sidebar/navigation filtering applies unchanged) — but its hidden
    // state is CLIENT-LOCAL: every control-mode client has its own gateway
    // tab, so nothing is written to the server's `@hidden` option (whose
    // window-id wire format must stay interoperable) or the UserDefaults
    // mirror. Persistence rides the window-state JSON instead (see
    // MainViewPersistence and TabModel.pendingHiddenTmuxGatewayRestore).
    // Invariant: a hidden gateway always has ≥1 VISIBLE window tab in its
    // group, so the group can never become fully unreachable.

    /// Whether "Hide Gateway Tab" should be offered right now.
    var canHideGatewayTab: Bool {
        isActive && !didEnd && hasVisibleWindowTabs
            && resolvedGatewayTab()?.isHiddenTmuxWindow == false
    }

    /// Hide this controller's gateway tab: flag it, move selection to the
    /// nearest visible neighbor if it was the selected one. UI-level and
    /// client-local; the control client keeps running.
    func hideGatewayTab() {
        guard isActive, !didEnd,
              let tab = resolvedGatewayTab(),
              !tab.isHiddenTmuxWindow,
              hasVisibleWindowTabs else { return }
        tab.isHiddenTmuxWindow = true
        TmuxDebugLogger.shared.event("HIDDEN", "hide gateway tab")
        moveSelectionOffTab(tab.id)
        postHiddenWindowsDidChange()
    }

    /// Restore a hidden gateway tab, optionally selecting it.
    func showGatewayTab(andSelect: Bool = true) {
        guard let tab = resolvedGatewayTab(), tab.isHiddenTmuxWindow else { return }
        tab.isHiddenTmuxWindow = false
        TmuxDebugLogger.shared.event("HIDDEN", "show gateway tab")
        postHiddenWindowsDidChange()
        if andSelect { selectTab(tab.id) }
    }

    /// Heal the hidden-gateway invariant after a path that may have hidden or
    /// killed the group's last visible window (hideWindow on an unselected
    /// tab, another client's @hidden converging, a prune). Un-hides WITHOUT
    /// selecting — the caller's selection logic stays in charge.
    func enforceGatewayVisibleWhenGroupHidden() {
        guard let tab = resolvedGatewayTab(), tab.isHiddenTmuxWindow,
              !hasVisibleWindowTabs else { return }
        tab.isHiddenTmuxWindow = false
        TmuxDebugLogger.shared.event("HIDDEN", "gateway auto-unhidden (no visible windows)")
        postHiddenWindowsDidChange()
    }
}
