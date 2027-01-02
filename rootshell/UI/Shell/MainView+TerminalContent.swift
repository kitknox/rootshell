//
//  MainView+TerminalContent.swift
//  rootshell
//
//  Terminal content area views for MainView.
//  Extracted to help compiler type-checking and build parallelization.
//

import RootshellEffects
import SwiftUI
import GhosttyKit
import os
import UIKit

// MARK: - Terminal Content Views

extension MainView {

    /// A terminal effect is composited once across the whole content area, so
    /// it cannot safely cover a rendered split tree that includes a VNC pane.
    /// A zoomed node is the only node on screen and is therefore evaluated on
    /// its own; an unzoomed mixed tree disables the effect for the whole tab.
    /// Floating cards are on screen over either, so they count too.
    func tabAllowsTerminalEffects(_ tab: TerminalTab) -> Bool {
        let tree = tab.splitTree
        guard let renderedNode = tree.zoomed ?? tree.root else {
            return false
        }
        let shown = renderedNode.leaves() + tree.floating.flatMap { $0.node.leaves() }
        return shown.allSatisfy { $0.asTerminal != nil }
    }

    /// Whether the single window-wide effect layer may be shown for every tab
    /// currently contributing pixels. During a tab swipe both tabs are live;
    /// during Expose the current and neighboring-preview scopes are live. If
    /// any of those app tabs contains visible VNC content, suppress the shared
    /// layer so it never contaminates remote desktop pixels.
    var visibleContentAllowsTerminalEffects: Bool {
        let visibleTabs: [TerminalTab]

        if tabExpose.isActive {
            var ids = Set(tabExpose.tabIDs)
            ids.formUnion(tabExpose.previewTabIDs)
            if let heroTabID = tabExpose.heroTabID {
                ids.insert(heroTabID)
            }
            // Multiplexer page IDs are not app-tab IDs; ignore them while
            // retaining the app hero and any app scope sliding beside it.
            visibleTabs = ids.compactMap { tabsModel.tab(withID: $0) }
        } else if let swipe = appTabSwipeState {
            visibleTabs = [swipe.sourceTabID, swipe.targetTabID]
                .compactMap { tabsModel.tab(withID: $0) }
        } else if let displayedTabID = tabsModel.displayedTabID,
                  let displayedTab = tabsModel.tab(withID: displayedTabID) {
            visibleTabs = [displayedTab]
        } else {
            visibleTabs = []
        }

        return !visibleTabs.isEmpty && visibleTabs.allSatisfy(tabAllowsTerminalEffects)
    }

    /// Returns the reconnection overlay if needed for the current focused terminal.
    @ViewBuilder
    var reconnectionOverlay: some View {
        TerminalReconnectionOverlayHost(
            tabsModel: tabsModel, windowId: windowId, theme: resolvedSheetTheme(),
            bottomClearanceProvider: overlayBottomClearance, onSSHRetry: handleSSHRetry)
    }

    /// Returns the search overlay if the focused terminal has search active.
    @ViewBuilder
    var searchOverlay: some View {
        TerminalSearchOverlayHost(tabsModel: tabsModel)
    }

    /// Returns the theme picker overlay.
    @ViewBuilder
    func themePickerOverlayView(isPresented: Binding<Bool>) -> some View {
        if showThemePickerOverlay {
            let theme = resolvedSheetTheme()
            // Hosted so glass + keyboard dismissal work on macOS (a plain SwiftUI
            // overlay let .onKeyPress steal the X-button click and got preempted by
            // the theme picker menu shortcut). Draggable by its chrome; the pan
            // yields to the theme list's scroll view. Dismissal via host UIKeyCommands.
            // Measure the HUD's actual global frame against the docked keyboard so
            // bottom tabs (which already lift this container above the keyboard)
            // never subtract keyboard height twice. If the remaining height cannot
            // fit even the ultra-compact bar plus one theme row (e.g. tabletop
            // mode with bottom tabs), latch the sheet fallback instead.
            GeometryReader { proxy in
                let _ = effectManager.keyboardStateVersion
                let keyboardClearance: CGFloat = (duoTabletopAvailable && !duoTabletopDisabled)
                    ? 0
                    : keyboardCoverage(of: proxy.frame(in: .global), window: nil)
                let available = CGSize(
                    width: proxy.size.width,
                    height: max(0, proxy.size.height - keyboardClearance)
                )
                let needsSheet = themePickerUsesSheet
                    || (available.height > 0 && available.height < ThemePickerOverlay.minimumHUDHeight)
                ZStack {
                    Color.clear
                        .allowsHitTesting(false)
                        .onChange(of: available.height, initial: true) { _, height in
                            if height > 0, height < ThemePickerOverlay.minimumHUDHeight, !themePickerUsesSheet {
                                themePickerUsesSheet = true
                            }
                        }

                    if !needsSheet, available.height > 0 {
                        DraggableHUDContainer(
                            resizing: .themePicker,
                            dismissShortcuts: [.escape],
                            // Answer the app's toggle_theme_picker menu action while the picker is
                            // focused — that shortcut already honors KeybindManager remaps, and the
                            // terminal (its usual target) isn't reachable from the focused picker.
                            forwardsThemePickerToggle: true,
                            onDismiss: { isPresented.wrappedValue = false }
                        ) {
                            GeometryReader { geometry in
                                ThemePickerOverlay(
                                    style: .hud,
                                    isPresented: isPresented,
                                    windowId: windowId,
                                    currentTabId: terminals.indices.contains(selectedTabIndex) ? terminals[selectedTabIndex].id : nil,
                                    panelSize: geometry.size,
                                    onThemeSelected: handleThemePickerSelection
                                )
                                .fileManagerTheme(theme)
                            }
                        }
                        .padding(.bottom, keyboardClearance)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Returns the clipboard manager overlay (regular width: draggable glass HUD).
    /// On iPhone the manager is presented as a sheet instead (MainViewPresentation).
    @ViewBuilder
    func clipboardManagerOverlayView(isPresented: Binding<Bool>, keyboardMode: Binding<Bool>) -> some View {
        if showClipboardManager && UIDevice.current.userInterfaceIdiom != .phone {
            let theme = resolvedSheetTheme()
            DraggableHUDContainer(
                dismissShortcuts: [.escape],
                // Answer the app's toggle_clipboard_manager menu action while the
                // panel is focused — the shortcut honors KeybindManager remaps, and
                // the terminal (its usual target) isn't reachable from the panel.
                // Routed through the 3-press cycle, not a plain dismiss: the field
                // can hold focus before keyboard mode is on (manual tap), where
                // the toggle means "enter keyboard mode", not close.
                forwardsClipboardManagerToggle: true,
                onForwardedToggle: { advanceClipboardManagerCycle() },
                onDismiss: { isPresented.wrappedValue = false }
            ) {
                ClipboardManagerOverlay(
                    style: .hud,
                    isPresented: isPresented,
                    keyboardMode: keyboardMode,
                    pasteHandler: { text in pasteFromClipboardManager(text) }
                )
                .fileManagerTheme(theme.themeColors?.labels == nil ? .none : theme)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The regular-width toggle_clipboard_manager cycle: press 1 opens the
    /// passthrough HUD (terminal keeps the keyboard), press 2 enters keyboard
    /// mode (the HUD's search field takes focus), press 3 closes. Reached from
    /// the .toggleClipboardManager observer (terminal focused) and from the
    /// HUD host's forwarded menu action (HUD field focused).
    func advanceClipboardManagerCycle() {
        // Keyboard mode needs the search field on screen. While the HUD shows
        // the disabled/locked pane there is nothing to focus, and raising the
        // overlay-owns-keyboard gate then would strand first responder — fall
        // through to close instead.
        let manager = ClipboardHistoryManager.shared
        let canFocusSearch = manager.isEnabled
            && !(manager.requireBiometric && !manager.isUnlocked)
        if !showClipboardManager {
            showClipboardManager = true
        } else if !clipboardManagerKeyboardMode && canFocusSearch {
            clipboardManagerKeyboardMode = true
        } else {
            showClipboardManager = false
        }
    }

    /// Pastes clipboard-manager content into the focused terminal, resolved at
    /// invocation time (same pattern as the search overlay).
    func pasteFromClipboardManager(_ text: String) {
        guard terminals.indices.contains(selectedTabIndex),
              let focusedTerminal = terminals[selectedTabIndex].focusedTerminal else { return }
        focusedTerminal.pasteText(text)
        focusedTerminal.becomeFirstResponder()
    }

    /// Returns the compose overlay if the focused terminal has compose active.
    @ViewBuilder
    var composeOverlay: some View {
        TerminalComposeOverlayHost(tabsModel: tabsModel)
    }

    /// The terminal overlays ZStack (reconnection, compose, full-size panels).
    @ViewBuilder
    func terminalOverlays() -> some View {
        Group {
            // The editor owns the retry controls while it is open.
            if sshRetryRequest == nil {
                reconnectionOverlay
            }

            multiplexerRestoreOverlay

            // Detach banner lives on MainView’s content area (not here) so it
            // still shows after tmux -CC prune empties every tab.

            // Full-size panels stand in for the terminal column only
            fileManagerOverlays(fullSize: true)

            #if !CHINA_BUILD
            httpCaptureOverlays(fullSize: true)
            #endif

            agentInboxOverlays(fullSize: true)

            gitDiffOverlays(fullSize: true)

            // Compose text overlay
            composeOverlay

            // Multiplexer session discovery overlay
            sessionDiscoveryOverlay

            #if os(visionOS)
            // Floating button to toggle keyboard toolbar ornament
            visionOSKeyboardToggle
            #endif
        }
        .themeTint(sheetAccentColor)
        .optionalColorSchemeEnvironment(sheetColorSchemeForSheets)
    }

    /// Draggable HUDs. Laid over the docked sidebar and the terminal column so
    /// they can be dragged across both.
    @ViewBuilder
    func floatingHUDOverlays(theme: ResolvedTabBarTheme) -> some View {
        Group {
            // The front display's tab-switch pill, under the camera and
            // clear of where swipes start.
            if tabIndicatorUsesPill, tabIndicator.isShowing, !showsHorizontalTabs {
                tabIndicatorOverlay(compact: true, theme: theme)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // Search overlay for focused terminal
            searchOverlay

            if showQuickSettingsOverlay {
                QuickSettingsHUD(isPresented: $showQuickSettingsOverlay)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if showOpenInFolderOverlay, let model = openInFolderModel {
                OpenInFolderHUD(isPresented: $showOpenInFolderOverlay, model: model, shortcut: openInFolderShortcut) { directory, placement in
                    openInFolder(model.target, directory: directory, placement: placement)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // File manager HUD, or the transfer pill while it is hidden
            fileManagerOverlays(fullSize: false)

            #if !CHINA_BUILD
            httpCaptureOverlays(fullSize: false)
            #endif

            agentInboxOverlays(fullSize: false)

            // Git diff HUD, or its summary pill
            gitDiffOverlays(fullSize: false)

            // Theme picker overlay
            themePickerOverlayView(isPresented: $showThemePickerOverlay)

            // Clipboard manager overlay (glass HUD; sheet on iPhone)
            clipboardManagerOverlayView(
                isPresented: $showClipboardManager,
                keyboardMode: $clipboardManagerKeyboardMode
            )

            if showIPLookup, let model = ipLookupModel {
                IPLookupHUD(isPresented: $showIPLookup, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            #if canImport(FluidAudio) && !CHINA_BUILD
            if showDictationHUD {
                DictationHUD(isPresented: $showDictationHUD) { dictationTarget }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            #endif

            // YubiKey insert/touch prompt, last so no panel or HUD hides it
            HardwareKeyPromptOverlay()
        }
        .themeTint(sheetAccentColor)
        .optionalColorSchemeEnvironment(sheetColorSchemeForSheets)
    }

    #if os(visionOS)
    @ViewBuilder
    private var visionOSKeyboardToggle: some View {
        if !showKeyboardToolbar {
            Button {
                NotificationCenter.default.post(name: .toggleKeyboardToolbar, object: nil)
            } label: {
                Image(systemName: "keyboard")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .background(.regularMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding([.trailing, .bottom], 16)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.2), value: showKeyboardToolbar)
        }
    }
    #endif

    /// Above the whole content area, so it carries on from an empty window to
    /// its tabs, but only as wide as the terminal column.
    var sessionRestoreAnimation: some View {
        GeometryReader { geometry in
            let columns = terminals.isEmpty ? nil : terminalRowColumns(width: geometry.size.width)
            let inset = columns == nil || !roundedPanes ? 0 : PaneCardStyle.gap
            SessionRestoreOverlay(
                tabsModel: tabsModel, isRestoringWindow: restorationInFlight, isExposed: tabExpose.isActive,
                colors: effectiveThemeColors)
                .frame(width: max(0, columns?.terminal ?? geometry.size.width))
                .padding(.leading, (columns?.docked ?? 0) + inset)
        }
        .allowsHitTesting(false)
    }

    /// Keep the surrounding chrome interactive. Password and retry
    /// prompts take precedence over passive progress for a carrying shell.
    @ViewBuilder
    var multiplexerRestoreOverlay: some View {
        if let tab = tabsModel.selectedTab,
           tab.focusedTerminal?.state.showsReconnectionOverlay != true {
            if tab.awaitingTmuxReconcile {
                RestoreStatus(title: tab.title, message: "Reconnecting tmux…", isAnimated: tabsModel.showsRestoreAnimation) {
                    if tab.splitTree.isEmpty {
                        tmuxReconnectActionButtons(for: tab, gatewayAvailable: tmuxReconnectGatewayTab(for: tab) != nil)
                    }
                }
                .id(tab.id)
                .allowsHitTesting(tab.splitTree.isEmpty)
            } else if tabsModel.displayedTabID == nil,
                      tabsModel.pendingProjection != nil {
                RestoreStatus(title: tab.title, message: "Restoring session…", isAnimated: tabsModel.showsRestoreAnimation) { EmptyView() }
                    .id(tab.id)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Post-detach / already-attached / missing-mux banner. Hosted above both
    /// the terminal stack and the empty state — tmux -CC detach prunes every
    /// tab immediately, so a terminal-only overlay never paints.
    ///
    /// Sized to the card only (no full-bleed VStack). A max-size container in
    /// `.overlay` steals Catalyst hits from the dismiss control even when the
    /// spacer disables hit testing.
    @ViewBuilder
    var muxDetachBannerOverlay: some View {
        if let banner = muxDetachBanner {
            HStack(spacing: 10) {
                Image(systemName: banner.offer == nil ? "exclamationmark.triangle.fill" : "eject.circle.fill")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(banner.message)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if banner.isDetach {
                        Button("Never Show Again") {
                            neverShowMuxDetachBanner()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if banner.offer != nil {
                    Button("Reconnect") {
                        reconnectFromMuxDetachBanner()
                    }
                    .buttonStyle(.readableProminent)
                    .controlSize(.small)
                }
                Button {
                    dismissMuxDetachBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, 12)
            .padding(.trailing, 8)
            .padding(.vertical, 10)
            .frame(maxWidth: 480)
            .bannerBackground()
            .padding(.top, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
            .animation(.easeInOut(duration: 0.2), value: muxDetachBanner)
        }
    }

    private func tmuxReconnectActionButtons(for tab: TabModel, gatewayAvailable: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                tmuxReconnectGatewayButton(for: tab, available: gatewayAvailable)
                tmuxReconnectCancelButton(for: tab)
            }

            VStack(spacing: 8) {
                tmuxReconnectGatewayButton(for: tab, available: gatewayAvailable)
                    .frame(maxWidth: .infinity)
                tmuxReconnectCancelButton(for: tab)
                    .frame(maxWidth: .infinity)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .controlSize(.small)
    }

    @ViewBuilder
    private func tmuxReconnectGatewayButton(for tab: TabModel, available: Bool) -> some View {
        if available {
            Button {
                selectTmuxReconnectGateway(for: tab)
            } label: {
                Label("Gateway", systemImage: "terminal")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .buttonStyle(.bordered)
        }
    }

    private func tmuxReconnectCancelButton(for tab: TabModel) -> some View {
        Button(role: .destructive) {
            cancelTmuxReconnectRecovery(for: tab)
        } label: {
            Label("Cancel Recovery", systemImage: "xmark.circle")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .buttonStyle(.bordered)
    }

    private func tmuxReconnectGatewayTab(for tab: TabModel) -> TabModel? {
        guard let owner = tab.owningGatewayTerminalUUID else { return nil }
        return TmuxWindowRegistry.gatewayTab(ownerTerminalUUID: owner)?.tab
    }

    private func selectTmuxReconnectGateway(for tab: TabModel) {
        guard let owner = tab.owningGatewayTerminalUUID else { return }
        if let gatewayTab = terminals.first(where: { candidate in
            candidate.splitTree.contains { $0.uuid == owner }
        }) {
            gatewayTab.isHiddenTmuxWindow = false
            gatewayTab.pendingHiddenTmuxGatewayRestore = false
            selectTab(id: gatewayTab.id)
        } else if let located = TmuxWindowRegistry.gatewayTab(ownerTerminalUUID: owner) {
            _ = TmuxWindowRegistry.selectGateway(ownerTerminalUUID: owner, allowFocus: true)
            activateWindowIfPossible(windowId: located.windowId)
        }
    }

    private func activateWindowIfPossible(windowId: String) {
        guard windowId != self.windowId,
              let sceneSessionId = TerminalWindowRegistry.sceneSessionId(for: windowId),
              let scene = UIApplication.shared.connectedScenes
                  .compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.session.persistentIdentifier == sceneSessionId })
        else { return }
        UIApplication.shared.requestSceneSessionActivation(
            scene.session,
            userActivity: nil,
            options: nil,
            errorHandler: { error in
                Ghostty.logger.error("Failed to activate gateway window: \(error.localizedDescription)")
            }
        )
    }

    private func cancelTmuxReconnectRecovery(for tab: TabModel) {
        guard let owner = tab.owningGatewayTerminalUUID else {
            if let index = tabsModel.index(of: tab.id) {
                terminals.remove(at: index)
                tabsModel.repairSelectionIfNeeded()
            }
            return
        }

        if let gateway = TmuxWindowRegistry.gatewayView(ownerTerminalUUID: owner) {
            gateway.cancelTmuxRestoreRecovery()
            return
        }

        TmuxWindowRegistry.removeAwaitingPlaceholders(ownerTerminalUUID: owner)
    }

    /// A gesture-only fallback for restored tmux window placeholders. Normal
    /// terminal swipes live on `TerminalView`, but an awaiting-reconcile
    /// placeholder has an empty split tree, so there is no terminal view under
    /// the reconnect pill to receive a screen swipe.
    @ViewBuilder
    var tmuxReconnectingSwipeFallback: some View {
        if terminals.indices.contains(selectedTabIndex) {
            let tab = terminals[selectedTabIndex]
            if tab.awaitingTmuxReconcile && tab.splitTree.isEmpty {
                TmuxReconnectSwipeFallbackView(
                    leftAction: reconnectPlaceholderSwipeAction(for: .left),
                    rightAction: reconnectPlaceholderSwipeAction(for: .right)
                )
                .allowsHitTesting(true)
            }
        }
    }

    private func reconnectPlaceholderSwipeAction(for direction: SwipeDirection) -> TmuxReconnectSwipeFallbackView.Action {
        switch SwipeGestureManager.shared.binding(for: direction) {
        case .preset(.nextTab):
            return .tabNavigation({ nextTab() })
        case .preset(.previousTab):
            return .tabNavigation({ previousTab() })
        default:
            // Sequence/custom-key/multiplexer bindings need a live terminal
            // surface to receive bytes. Leave them disabled on empty placeholders
            // instead of silently consuming the swipe.
            return .disabled
        }
    }

    /// Returns the session discovery overlay if the focused terminal has discovered sessions.
    @ViewBuilder
    var sessionDiscoveryOverlay: some View {
        TerminalSessionDiscoveryOverlayHost(tabsModel: tabsModel, bottomClearanceProvider: overlayBottomClearance)
    }

    /// How much of a terminal overlay the docked keyboard and toolbar cover.
    private func overlayBottomClearance(_ geometry: GeometryProxy, _ focusedTerminal: Ghostty.TerminalView) -> CGFloat {
        terminalBottomPadding(
            geometry: geometry,
            keyboardFrame: effectManager.keyboardFrame,
            keyboardHeight: effectManager.keyboardHeight,
            reservedBottomToolbarHeight: focusedTerminal.reservedKeyboardToolbarHeightAtBottom,
            accessoryFrame: focusedTerminal.keyboardAccessoryFrameInScreen,
            touchKeyboardFrame: focusedTerminal.dockedTouchKeyboardFrameInScreen,
            containerBottomSafeAreaExpansion: 0,
            terminalEffectsEnabled: false
        )
    }

    /// Tabs whose split gaps the effect skips: those on screen, unless exposé
    /// or a full-size panel stands in for them.
    var effectGapTabIDs: [UUID] {
        guard roundedPanes, !tabExpose.isActive, !fullPanelHidesTerminal else { return [] }
        if let swipe = appTabSwipeState { return [swipe.sourceTabID, swipe.targetTabID] }
        return tabsModel.displayedTabID.map { [$0] } ?? []
    }

    /// The effect overlay layer (ocean, CRT, etc.)
    @ViewBuilder
    func effectOverlay(leadingExtension: CGFloat) -> some View {
        if effectManager.activeEffect != nil,
           visibleContentAllowsTerminalEffects {
            // The selected Integrated tab is a window onto this same effect,
            // which reaches through the tab row to draw there.
            let topExtension = effectTopExtension
            let bottomExtension = effectBottomExtension
            GeometryReader { geometry in
                let _ = effectManager.keyboardStateVersion
                let frame = geometry.frame(in: .global)
                let effectFrame = CGRect(x: frame.minX - leadingExtension, y: frame.minY - topExtension,
                                         width: frame.width + leadingExtension,
                                         height: frame.height + topExtension + bottomExtension)
                TerminalEffectView()
                    .environment(\.terminalEffectBottomInset, effectBottomInset(in: effectFrame))
                    // GeometryReader keeps the widened effect out of the
                    // ZStack's layout calculation. The terminal therefore
                    // retains its exact frame while only the effect overflows
                    // left across the docked sidebar and into the tab row.
                    .frame(width: effectFrame.width, height: effectFrame.height)
                    // Rounded Panes: paint only the cards, never the gaps or
                    // the square corners around them
                    .modifier(TerminalEffectWindowClip(
                        roundedPanes: roundedPanes,
                        sidebarWidth: leadingExtension,
                        topExtension: topExtension,
                        bottomExtension: bottomExtension,
                        origin: effectFrame.origin,
                        join: topExtension > 0 || bottomExtension > 0 ? integratedTabJoin : nil,
                        gaps: paneCardGaps,
                        gapTabIDs: effectGapTabIDs))
                    .offset(x: -leadingExtension, y: -topExtension)
                    // Use different blend mode for light vs dark themes
                    .blendMode(effectManager.isLightTheme ? .multiply : .plusLighter)
            }
            .allowsHitTesting(false)
            // Extend into bottom safe area for ocean effect; cards end at the
            // column
            .ignoresSafeArea(edges: roundedPanes ? [] : .bottom)
            // Tab Exposé is normally the topmost terminal-content layer.
            // While it is active, keep this *same* effect view above the
            // mirrored terminal pixels so animations and video continue
            // seamlessly through the reveal instead of disappearing and
            // returning later. The controller flips `isActive` at progress
            // zero on both ends, where changing the stacking order is
            // visually lossless and does not recreate the effect view.
            // Text Above Effect keeps it beneath every glyph, the exposé's
            // included; the exposé backdrop moves beneath it instead.
            .zIndex(tabExpose.isActive && !effectManager.isTextAboveEffectActive ? 2 : 0)
        }
    }

    /// How far the effect reaches above the terminal to show through the
    /// selected Integrated tab.
    var effectTopExtension: CGFloat {
        integratedTabWindowsEffect && !showsBottomTabBar ? TabMetrics.tabBarHeight : 0
    }

    /// How far it reaches below the terminal, for a bottom tab bar.
    var effectBottomExtension: CGFloat {
        integratedTabWindowsEffect && showsBottomTabBar ? TabMetrics.tabBarHeight : 0
    }

    /// Background fill when terminal is inset for ocean effect.
    @ViewBuilder
    var terminalBackgroundFill: some View {
        if visibleContentAllowsTerminalEffects,
           effectManager.terminalBottomInsetFraction > 0,
           let themeColors = effectiveThemeColors,
           let bgColor = Color(hex: themeColors.background) {
            bgColor
                .opacity(transparencyManager.effectiveBackgroundOpacity)
                .cardFillExtent(roundedPanes)
        }
    }

    /// Theme-colored fill shown while no tab content is displayable: a tab
    /// swap is mid-reveal with nothing to hold on screen (first tab at
    /// launch, the displayed tab was just closed, reveal timeout). Prevents
    /// the translucent window background from ever showing raw desktop on
    /// macOS. Deliberately NOT shown while a previous tab is still visible:
    /// the terminal's own background is already drawn at this opacity, and
    /// stacking a second fill behind it would darken the window.
    @ViewBuilder
    var tabRevealBackdropFill: some View {
        let displayedTab = tabsModel.displayedTabID.flatMap { id in
            terminals.first(where: { $0.id == id })
        }
        let hasDisplayedContent = displayedTab.map { !$0.splitTree.isEmpty } ?? false
        if !hasDisplayedContent,
           let themeColors = effectiveThemeColors,
           let bgColor = Color(hex: themeColors.background) {
            bgColor
                .opacity(transparencyManager.effectiveBackgroundOpacity)
                .cardFillExtent(roundedPanes)
                // Closing a tab clears the displayed tab inside its animation;
                // a fade-in would dip the window's opacity.
                .transition(.identity)
        }
    }

    /// How much of an effect drawn in `frame` (global space) the docked
    /// keyboard and toolbar cover, from the same frames the terminal reserves.
    func effectBottomInset(in frame: CGRect) -> CGFloat {
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        guard terminals.indices.contains(selectedTabIndex),
              let pane = terminals[selectedTabIndex].focusedPane,
              let window = pane.window else { return 0 }
        // The terminal keeps its layout behind a sheet, but the keys are gone.
        if KeyboardTracker.shared.isKeyboardHiddenByOverlay(in: window) { return 0 }
        func localFrame(_ frame: CGRect) -> CGRect {
            window.convert(frame, from: window.screen.coordinateSpace)
        }
        let bounds = window.bounds
        let keyboard = pane.dockedTouchKeyboardFrameInScreen.map(localFrame)
            ?? TerminalKeyboardGeometry.includingAccessory(
                keyboard: localFrame(effectManager.keyboardFrame),
                accessory: pane.keyboardAccessoryFrameInScreen.map(localFrame),
                container: bounds)
        // Docking is judged against the window, not this frame: a floating
        // keyboard can span a narrow sidebar while the terminal ignores it.
        let docked = keyboard.maxY >= bounds.maxY - 50
            && TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: bounds) > 0
        let keyboardCover = docked
            ? TerminalKeyboardGeometry.overlapHeight(keyboard: keyboard, container: frame, requireFullWidth: false) : 0
        // A latched toolbar-only reservation stands on the window's bottom edge.
        let toolbarHeight = pane.reservedKeyboardToolbarHeightAtBottom
        let toolbar = CGRect(x: bounds.minX, y: bounds.maxY - toolbarHeight, width: bounds.width, height: toolbarHeight)
        let toolbarCover = TerminalKeyboardGeometry.overlapHeight(keyboard: toolbar, container: frame, requireFullWidth: false)
        let cover = max(keyboardCover, toolbarCover)
        // Keys sliding away with scrollback keep their frame, so take off what they uncover.
        guard let slide = pane.asTerminal?.keyboardAccessoryController?.keyboardSlide, slide.reservedHeight > 0 else { return cover }
        return cover * (1 - min(slide.exposedHeight / slide.reservedHeight, 1))
        #else
        return effectManager.keyboardOverlapHeight(in: frame)
        #endif
    }

    /// Calculates bottom padding for a terminal based on effects and keyboard.
    /// - Parameters:
    ///   - geometry: The geometry proxy for the terminal view
    ///   - keyboardFrame: The current keyboard frame (passed explicitly to ensure SwiftUI dependency tracking)
    ///   - keyboardHeight: The current keyboard height (passed explicitly to ensure SwiftUI dependency tracking)
    ///   - reservedBottomToolbarHeight: Actual toolbar/accessory height reserved by the selected focused terminal.
    ///   - accessoryFrame: Visible terminal toolbar in screen coordinates, when available.
    ///   - touchKeyboardFrame: Requested docked custom-keyboard frame, independent of system notifications.
    ///   - containerBottomSafeAreaExpansion: Height the container safe-area escape actually gained
    ///     this layout pass, measured by the reader pair in `terminalTabsView`.
    func terminalBottomPadding(
        geometry: GeometryProxy,
        keyboardFrame reportedKeyboardFrame: CGRect,
        keyboardHeight: CGFloat,
        reservedBottomToolbarHeight: CGFloat,
        accessoryFrame: CGRect?,
        touchKeyboardFrame: CGRect?,
        containerBottomSafeAreaExpansion: CGFloat,
        terminalEffectsEnabled: Bool
    ) -> CGFloat {
        terminalBottomPadding(
            containerFrame: geometry.frame(in: .global),
            containerSafeAreaBottom: geometry.safeAreaInsets.bottom,
            keyboardFrame: reportedKeyboardFrame,
            keyboardHeight: keyboardHeight,
            reservedBottomToolbarHeight: reservedBottomToolbarHeight,
            accessoryFrame: accessoryFrame,
            touchKeyboardFrame: touchKeyboardFrame,
            containerBottomSafeAreaExpansion: containerBottomSafeAreaExpansion,
            terminalEffectsEnabled: terminalEffectsEnabled)
    }

    /// `containerFrame` is in global space. `hostWindow` stands in for the
    /// focused pane's window when the selected tab has no pane.
    func terminalBottomPadding(
        containerFrame: CGRect,
        containerSafeAreaBottom: CGFloat,
        keyboardFrame reportedKeyboardFrame: CGRect,
        keyboardHeight: CGFloat,
        reservedBottomToolbarHeight: CGFloat,
        accessoryFrame: CGRect?,
        touchKeyboardFrame: CGRect?,
        containerBottomSafeAreaExpansion: CGFloat,
        terminalEffectsEnabled: Bool,
        hostWindow: UIWindow? = nil
    ) -> CGFloat {
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        let window = (terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].focusedPane?.window : nil) ?? hostWindow ?? activeKeyboardToolbarPane?.window
        // SwiftUI's global space belongs to this window; notification and
        // accessory frames belong to its screen. Convert on every layout so
        // moved/resized windows and the upper tabletop region stay accurate.
        func localFrame(_ frame: CGRect) -> CGRect {
            guard let window else { return .zero }
            return window.convert(frame, from: window.screen.coordinateSpace)
        }
        let accessoryFrame = accessoryFrame.map(localFrame)
        let touchKeyboardFrame = touchKeyboardFrame.map(localFrame)
        // Use the notification's destination throughout the transition. The
        // live guide still describes an intermediate placement when UIKit
        // clears its animation flag; switching to it can shrink the grid again
        // after the shell has already redrawn for the dismissed keyboard.
        let systemKeyboardFrame = localFrame(reportedKeyboardFrame)
        let keyboardFrame = touchKeyboardFrame ?? TerminalKeyboardGeometry.includingAccessory(
            keyboard: systemKeyboardFrame, accessory: accessoryFrame, container: containerFrame)
        let isDocked = touchKeyboardFrame != nil || window.map {
            TerminalKeyboardGeometry.isDocked(keyboard: keyboardFrame, container: $0.bounds)
        } == true
        let keyboardHeight = TerminalKeyboardGeometry.overlapHeight(
            keyboard: keyboardFrame, container: containerFrame)
        let visibleKeyboardFrameHeight = keyboardHeight
        let isPhone = window?.traitCollection.horizontalSizeClass != .regular
        // Every "is a system keyboard docked" signal below is a height
        // threshold over the whole keyboard region — and that region is the
        // input accessory itself when no keyboard is up. A tall accessory then
        // reads as a keyboard: two stacked drawer rows alone reach 132pt, past
        // the 120pt line and EffectManager's 100pt dock test. Discount the
        // region the accessory accounts for first. Coverage is always clamped
        // to this terminal container, including in resized windows.
        let keyboardRegionHeight = max(
            visibleKeyboardFrameHeight,
            max(keyboardHeight, keyboardFrame.isNull || keyboardFrame.isEmpty ? 0 : keyboardFrame.height)
        )
        // Tolerance is the bottom safe area: UIKit may contribute part of the
        // home-indicator strip below the accessory itself. A real docked
        // keyboard is hundreds of points tall and stays clear of this window.
        let accessoryOwnsWholeKeyboardRegion = reservedBottomToolbarHeight > 0
            && keyboardRegionHeight <= reservedBottomToolbarHeight + windowSafeAreaInsets.bottom + 2
        let hasSoftwareKeyboard = !accessoryOwnsWholeKeyboardRegion && (
            KeyboardTracker.shared.isSoftwareKeyboardVisible ||
            keyboardHeight > 0 ||
            visibleKeyboardFrameHeight >= 120
        )
        let dockedKeyboardCoverage = visibleKeyboardFrameHeight
        let hasDockedKeyboard = isDocked && hasSoftwareKeyboard && dockedKeyboardCoverage > 0
        // A toolbar in the lower tabletop input region must not consume a
        // second toolbar-height strip from the upper terminal workspace.
        let toolbarIntersectsContainer = accessoryFrame.map {
            TerminalKeyboardGeometry.overlapHeight(keyboard: $0, container: containerFrame) > 0
        } ?? window.map {
            // Cached insets: a live UIWindow.safeAreaInsets read here asks the
            // hosting controllers for status-bar preferences, re-entering SwiftUI.
            containerFrame.maxY >= $0.bounds.maxY - windowSafeAreaInsets.bottom - 2
        } ?? false
        let reservesBottomToolbar = reservedBottomToolbarHeight > 0 && toolbarIntersectsContainer

        // Calculate the raw keyboard coverage (for ocean calculation)
        let rawKeyboardCoverage: CGFloat
        if hasDockedKeyboard {
            rawKeyboardCoverage = dockedKeyboardCoverage
        } else if reservesBottomToolbar {
            rawKeyboardCoverage = reservedBottomToolbarHeight
        } else {
            rawKeyboardCoverage = 0
        }

        // The safe-area escape pushes the terminal's bottom edge below the
        // keyboard top by whatever it expanded; give that back as padding while
        // a docked keyboard occupies the bottom, so terminal bottom == keyboard
        // top by construction. Measured in this same pass, not modelled: the
        // previous version gated the reported inset on a "preserved keyboard is
        // physically hidden" flag, and on iOS 27 the flag and the safe-area
        // change stopped landing together, wobbling the terminal both ways.
        // A toolbar-only / accessory input view subsumes the inset the same
        // way (expansion is 0 while it is up), so a reserved toolbar gets the
        // same compensation when an overlay or app switch hides it.
        let preservedKeyboardSafeAreaCompensation: CGFloat =
            (hasDockedKeyboard || reservesBottomToolbar) ? containerBottomSafeAreaExpansion : 0

        // Calculate adjusted offset for terminal positioning (reduced to avoid excess gap)
        let keyboardOffset: CGFloat
        if hasDockedKeyboard {
            keyboardOffset = dockedKeyboardCoverage + preservedKeyboardSafeAreaCompensation
        } else if reservesBottomToolbar {
            if isPhone {
                // The terminal container already ends at the top of the
                // bottom safe-area strip, and the toolbar stands on the
                // screen's bottom edge (primary input view in toolbar-only
                // mode, flush accessory next to a hardware keyboard), so
                // reserve exactly the part of the accessory that rises above
                // the strip.
                keyboardOffset = max(
                    0,
                    reservedBottomToolbarHeight - windowSafeAreaInsets.bottom
                ) + preservedKeyboardSafeAreaCompensation
            } else {
                // The iPad container already keeps the terminal above the
                // bottom safe-area strip. Reserve only the toolbar height that
                // extends above that strip, or toolbar-only mode leaves the
                // Home-indicator clearance as a visible gap above the row.
                // Rounded cards end one card gap above the screen edge instead.
                let stripClearance = paneCardsEnterHomeIndicatorStrip ? PaneCardStyle.gap : windowSafeAreaInsets.bottom
                keyboardOffset = max(
                    0,
                    reservedBottomToolbarHeight - stripClearance
                ) + preservedKeyboardSafeAreaCompensation
            }
        } else {
            keyboardOffset = 0
        }

        #else
        let keyboardFrame = reportedKeyboardFrame
        let keyboardOffset = effectManager.keyboardOverlapHeight(in: containerFrame, keyboardFrame: keyboardFrame)
        let rawKeyboardCoverage = keyboardOffset
        #endif

        var padding: CGFloat = 0
        let reservesOcean = terminalEffectsEnabled
            && effectManager.terminalBottomInsetFraction > 0

        if reservesOcean {
            // The ocean is a fraction of the effect's height, which reaches
            // into the tab row for the Integrated tab.
            let fraction = effectManager.terminalBottomInsetFraction
            padding += effectTopExtension * fraction
            // A bottom row holds the ocean's lowest stretch.
            padding -= effectBottomExtension * (1 - fraction)
            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            // `hasDockedKeyboard`, not raw `isDocked`: EffectManager calls any
            // full-width bottom-touching region over 100pt docked, which a drawer
            // row plus the reserved strip satisfies on its own.
            if reservesBottomToolbar && !hasDockedKeyboard {
                // Effects fit above an accessory-only toolbar too (see
                // effectBottomInset), so the ocean band sits on top of it.
                let toolbarCoverage = keyboardOffset - preservedKeyboardSafeAreaCompensation
                let visibleHeight = max(0, containerFrame.height - toolbarCoverage)
                padding += keyboardOffset
                padding += visibleHeight * effectManager.terminalBottomInsetFraction
            } else {
                // Docked keyboard or no keyboard with ocean: add ocean gap
                let visibleHeight = max(0, containerFrame.height - rawKeyboardCoverage)
                padding += visibleHeight * effectManager.terminalBottomInsetFraction
                padding += rawKeyboardCoverage
                padding += preservedKeyboardSafeAreaCompensation
            }
            #else
            // visionOS and Mac Catalyst do not have an undocked software
            // keyboard path, so only the standard ocean inset applies.
            let visibleHeight = max(0, containerFrame.height - rawKeyboardCoverage)
            padding += visibleHeight * effectManager.terminalBottomInsetFraction
            padding += rawKeyboardCoverage
            #endif
            padding = max(0, padding)
        } else {
            #if os(visionOS)
            // visionOS needs safe area padding when the ocean reserves nothing
            padding += containerSafeAreaBottom
            #endif
            // Use reduced keyboard offset with no ocean space (tighter spacing)
            if keyboardOffset > 0 {
                padding += keyboardOffset
            }
        }

        #if os(visionOS)
        // Add clearance for the keyboard toolbar ornament when visible; a
        // bottom tab bar takes it instead.
        if showKeyboardToolbar && !showsBottomTabBar {
            padding += KeyboardSizes.iPad.toolbar.height
        }
        #endif

        return padding
    }

    enum TerminalTabsLayer: Equatable {
        case content
        /// Text Above Effect pane backgrounds, laid out exactly like the content.
        case underlay
    }

    /// The terminal tabs ForEach view.
    @ViewBuilder
    func terminalTabsView(geometry: GeometryProxy, width: CGFloat, layer: TerminalTabsLayer = .content) -> some View {
        // Read keyboard state directly to ensure SwiftUI tracks these dependencies
        let keyboardFrame = effectManager.keyboardFrame
        let keyboardHeight = effectManager.keyboardHeight
        let _ = effectManager.keyboardStateVersion // Force re-render on keyboard state changes
        let _ = layer == .content ? checkUniquePaneOwnership() : ()
        // `inner` sits outside the container safe-area escape and `expanded`
        // inside it, so their height difference is the expansion UIKit granted
        // this pass. The escape lets the drawable extend into the home-indicator
        // strip; the grid stays above it via ghostty_surface_set_bottom_inset.
        // visionOS/macCatalyst add the bottom inset in terminalBottomPadding
        // instead, so they keep the single-reader path.
        GeometryReader { inner in
            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            GeometryReader { expanded in
                terminalTabsStack(
                    // Coverage is measured before the safe-area escape;
                    // terminalBottomPadding adds the expansion exactly once.
                    geometry: inner,
                    width: width,
                    keyboardFrame: keyboardFrame,
                    keyboardHeight: keyboardHeight,
                    // Only the bottom escape; the top one is the surface's top inset.
                    containerBottomSafeAreaExpansion: max(
                        0, expanded.frame(in: .global).maxY - inner.frame(in: .global).maxY),
                    layer: layer
                )
            }
            // The top escape lets scrollback fill the band above the grid,
            // which ghostty_surface_set_top_inset keeps below the safe area.
            .ignoresSafeArea(.container, edges: terminalExtendsUnderTopSafeArea ? .top : [])
            // A floating keyboard still reports a keyboard region the size of
            // the strip, which would otherwise cancel the escape.
            .ignoresSafeArea([.container, .keyboard], edges: (duoTabletopAvailable && !duoTabletopDisabled) || roundedPanes ? [] : .bottom)
            // Keep in sync with the per-tab `.transaction` in terminalTabsStack.
            // The escape used to sit under that modifier, which is what kept the
            // strip-driven resize off any ambient sheet animation.
            .transaction {
                if appTabSwipeState?.isSettling != true {
                    $0.animation = nil
                }
            }
            #else
            terminalTabsStack(
                geometry: geometry,
                width: width,
                keyboardFrame: keyboardFrame,
                keyboardHeight: keyboardHeight,
                containerBottomSafeAreaExpansion: 0,
                layer: layer
            )
            #endif
        }
    }

    /// The tabs ZStack. Contains the per-tab `.zIndex` (set by
    /// `appTabSwipeVisualMetrics` to order tabs during an app-tab swipe)
    /// inside its OWN stacking context. A bare `ForEach` would flatten into
    /// the parent `terminalContentZStack`, so the displayed tab's zIndex (1)
    /// would compete with — and paint OVER — the zIndex-0 overlays and effect
    /// layer in that ZStack (theme picker, search, compose, reconnection,
    /// `effectOverlay`...), hiding them and swallowing touch/keyboard input.
    /// Wrapping in a ZStack scopes those zIndex values to the tabs alone and
    /// restores plain source-order layering against the overlays.
    @ViewBuilder
    private func terminalTabsStack(
        geometry: GeometryProxy,
        width: CGFloat,
        keyboardFrame: CGRect,
        keyboardHeight: CGFloat,
        containerBottomSafeAreaExpansion: CGFloat,
        layer: TerminalTabsLayer
    ) -> some View {
        // One measurement of the active pane's accessory for this layout pass;
        // existing keyboard notifications already invalidate the shared view.
        // Uses `activeKeyboardToolbarPane` so a tab switch doesn't dip to 0
        // during the frame between `selectedTabID` changing and the incoming
        // pane acquiring first responder (or while rapid scrubbing settles).
        #if !os(visionOS) && !targetEnvironment(macCatalyst)
        let toolbarPane = activeKeyboardToolbarPane
        let accessoryFrame = toolbarPane?.keyboardAccessoryFrameInScreen
        let touchKeyboardFrame = toolbarPane?.dockedTouchKeyboardFrameInScreen
        let selectedBottomToolbarHeight = toolbarPane?.reservedKeyboardToolbarHeightAtBottom ?? 0
        // Bottom panes can draw through glass or into the area exposed by scrolling.
        let allowsKeyboardUnderlap = toolbarPane?.allowsKeyboardUnderlap == true
        #else
        let accessoryFrame: CGRect? = nil
        let touchKeyboardFrame: CGRect? = nil
        let selectedBottomToolbarHeight: CGFloat = 0
        let allowsKeyboardUnderlap = false
        #endif
        // Tabletop holds the toolbar and keyboard in a region below the fold, outside
        // this container, so the band reaches on to the window's bottom edge. Not across
        // a bottom tab bar, and only while a docked keyboard fills the region below the
        // fold: a hardware keyboard's toolbar stays above it.
        let tabletopUnderlap: CGFloat = {
            #if !os(visionOS) && !targetEnvironment(macCatalyst)
            guard allowsKeyboardUnderlap, duoTabletopAvailable, !duoTabletopDisabled, !showsBottomTabBar,
                  let window = toolbarPane?.window else { return 0 }
            let bottom = geometry.frame(in: .global).maxY
            let lowerRegion = CGRect(x: window.bounds.minX, y: bottom + 1,
                                     width: window.bounds.width, height: max(0, window.bounds.maxY - bottom - 1))
            func fillsLowerRegion(_ frame: CGRect?) -> Bool {
                guard let frame, !frame.isNull, !frame.isEmpty else { return false }
                let local = window.convert(frame, from: window.screen.coordinateSpace)
                return TerminalKeyboardGeometry.isDocked(keyboard: local, container: window.bounds)
                    && !local.intersection(lowerRegion).isEmpty
            }
            // Drawer rows can make a toolbar-only region pass for a docked keyboard. The
            // toolbar owns it only when it spans the reported frame, not when it rests
            // apart below the fold over the system keys.
            let toolbarOwnsKeyboardRegion: Bool = {
                guard let accessoryFrame, !keyboardFrame.isNull, !keyboardFrame.isEmpty else { return false }
                let toolbar = window.convert(accessoryFrame, from: window.screen.coordinateSpace)
                let keyboard = window.convert(keyboardFrame, from: window.screen.coordinateSpace)
                return toolbar.minY <= keyboard.minY + 2
                    && toolbar.maxY >= keyboard.maxY - windowSafeAreaInsets.bottom - 2
            }()
            let systemKeyboardFills = !toolbarOwnsKeyboardRegion && fillsLowerRegion(keyboardFrame)
            return fillsLowerRegion(touchKeyboardFrame) || systemKeyboardFills
                ? max(0, window.bounds.maxY - bottom) : 0
            #else
            return 0
            #endif
        }()
        let containerFrame = geometry.frame(in: .global)
        let containerSafeAreaBottom = geometry.safeAreaInsets.bottom
        let layoutSignature = TerminalTabSlotLayoutSignature(
            containerFrame: containerFrame,
            containerSafeAreaBottom: containerSafeAreaBottom,
            keyboardFrame: keyboardFrame,
            keyboardHeight: keyboardHeight,
            accessoryFrame: accessoryFrame,
            touchKeyboardFrame: touchKeyboardFrame,
            containerBottomSafeAreaExpansion: containerBottomSafeAreaExpansion
        )
        // Presenting on an external display: the tabs lay out at its size and
        // the stage, not each slot, keeps clear of the keyboard and toolbar.
        let stageWidth = externalDisplay.stageSize?.width
        let stageBottomInset: CGFloat = stageWidth == nil ? 0 : terminalBottomPadding(
            containerFrame: containerFrame,
            containerSafeAreaBottom: containerSafeAreaBottom,
            keyboardFrame: keyboardFrame,
            keyboardHeight: keyboardHeight,
            reservedBottomToolbarHeight: selectedBottomToolbarHeight,
            accessoryFrame: accessoryFrame,
            touchKeyboardFrame: touchKeyboardFrame,
            containerBottomSafeAreaExpansion: containerBottomSafeAreaExpansion,
            terminalEffectsEnabled: false
        )
        ZStack {
            ForEach(terminals) { tab in
                TerminalTabSlotView(
                    tab: tab,
                    layer: layer,
                    width: stageWidth ?? width,
                    appTabSwipeState: appTabSwipeState,
                    selectedBottomToolbarHeight: selectedBottomToolbarHeight,
                    allowsKeyboardUnderlap: allowsKeyboardUnderlap,
                    tabletopUnderlap: stageWidth == nil ? tabletopUnderlap : 0,
                    roundedPanes: roundedPanes,
                    showsHorizontalTabs: showsHorizontalTabs,
                    topTabStyle: topTabStyle,
                    horizontalTabPosition: horizontalTabPosition,
                    integratedTabsJoinCards: integratedTabsJoinCards,
                    integratedTabJoin: integratedTabJoin,
                    integratedTabSurface: integratedTabSurface,
                    paneCardGaps: paneCardGaps,
                    allowsPaneRearrangement: !tab.paneMove.isPending && !isAnySheetPresented
                        && appTabSwipeState == nil && !tabExpose.isActive
                        && tabsModel.fullScreenPaneID == nil,
                    tabAllowsTerminalEffects: tabAllowsTerminalEffects(tab),
                    layoutSignature: layoutSignature,
                    presentsExternally: stageWidth != nil,
                    computeBottomPadding: { reservedHeight, effectsEnabled in
                        stageWidth != nil ? 0 : terminalBottomPadding(
                            containerFrame: containerFrame,
                            containerSafeAreaBottom: containerSafeAreaBottom,
                            keyboardFrame: keyboardFrame,
                            keyboardHeight: keyboardHeight,
                            reservedBottomToolbarHeight: reservedHeight,
                            accessoryFrame: accessoryFrame,
                            touchKeyboardFrame: touchKeyboardFrame,
                            containerBottomSafeAreaExpansion: containerBottomSafeAreaExpansion,
                            terminalEffectsEnabled: effectsEnabled
                        )
                    },
                    onMove: { source, destination, zone in
                        handlePaneMove(tabID: tab.id, source: source, destination: destination, zone: zone)
                    },
                    tabMove: paneTabMove(for: tab),
                    onZoom: { pane in
                        guard tab.isSelectedInWindow else { return }
                        togglePaneZoom(of: pane)
                    },
                    onFocusPane: { pane in focusSwipedPane(pane, in: tab) }
                )
                .equatable()
            }
        }
        // App-tab swipe views deliberately travel beyond their own bounds.
        // Clip at the expanded terminal viewport (which already includes the
        // bottom safe-area escape) so they cannot smear beneath the sidebar.
        // Tabletop's underlap continues below it, past the fold.
        .modifier(ExternalDisplayStageModifier(
            presentation: externalDisplay, bottomInset: stageBottomInset,
            bottomSafeArea: max(containerBottomSafeAreaExpansion, containerSafeAreaBottom),
            showsControls: layer == .content, tabletopUnderlap: tabletopUnderlap))
    }

    /// A pane may be a leaf of exactly one tab's split tree. Two tabs sharing a
    /// pane makes two SplitTreeHostingViews fight over the same UIView every
    /// layout pass, and used to crash SwiftUI outright ("repeated view"). Logs
    /// rather than traps so a device build keeps running and names the offenders.
    /// Debug-only; compiles to a no-op in release.
    private func checkUniquePaneOwnership() {
        #if DEBUG
        var owners: [ObjectIdentifier: UUID] = [:]
        for tab in terminals {
            let tabID = tab.id
            for pane in tab.splitTree.terminalLeaves {
                let key = ObjectIdentifier(pane)
                guard let other = owners[key] else {
                    owners[key] = tabID
                    continue
                }
                if other != tabID {
                    let paneUUID = pane.uuid
                    Ghostty.logger.fault(
                        "pane \(paneUUID) is in two tabs' split trees: \(other) and \(tabID)")
                }
            }
        }
        #endif
    }

    /// A translucent full-size file manager or HTTP capture would show the
    /// terminal through it. Exposé hides the panels and mirrors the terminal.
    var fullPanelHidesTerminal: Bool {
        guard transparencyManager.fullPanelIsTranslucent, !tabExpose.isActive else { return false }
        #if !CHINA_BUILD
        if httpCaptureShowsOverlay && httpCapturePresentation == .full { return true }
        #endif
        if gitDiffShowsOverlay && gitDiffPresentation == .full { return true }
        if agentInboxShowsOverlay && agentInboxPresentation == .full { return true }
        return fileManagerShowsOverlay && fileManagerPresentation == .full
    }

    /// The main terminal content ZStack (terminals + effects + overlays).
    @ViewBuilder
    func terminalContentZStack(
        geometry: GeometryProxy,
        width: CGFloat,
        railInsets: EdgeInsets,
        effectLeadingExtension: CGFloat
    ) -> some View {
        let terminalOpacity: Double = fullPanelHidesTerminal ? 0 : 1
        let textAboveEffect = effectManager.isTextAboveEffectActive
        ZStack {
            terminalBackgroundFill
                .opacity(terminalOpacity)
            tabRevealBackdropFill
                .opacity(terminalOpacity)
            // Text Above Effect: pane backgrounds and the exposé backdrop,
            // then the effect, then glyph-only terminals and exposé mirrors.
            if textAboveEffect {
                terminalTabsView(geometry: geometry, width: width, layer: .underlay)
                    .opacity(terminalOpacity)
                    .allowsHitTesting(false)
                tabExposeBackdropHost(width: width)
                effectOverlay(leadingExtension: effectLeadingExtension)
            }
            terminalTabsView(geometry: geometry, width: width)
                .opacity(terminalOpacity)
            tmuxReconnectingSwipeFallback
            if !textAboveEffect {
                effectOverlay(leadingExtension: effectLeadingExtension)
            }
            terminalOverlays()
                .modifier(DuoControlClearance())
                .padding(railInsets)
                // A see-through exposé backdrop would show them.
                .opacity(tabExpose.isActive ? 0 : 1)
            if tabTransferDropOverlayVisible {
                Color.clear
                    .contentShape(Rectangle())
                    .onDrop(
                        of: [TabTransferCoordinator.dragUTType],
                        delegate: WindowTabTransferDropDelegate(
                            windowId: windowId,
                            insertionIndex: {
                                tabsModel.selectedTabID
                                    .flatMap { tabsModel.index(of: $0) }
                                    .map { $0 + 1 }
                            },
                            groupOverride: {
                                tabsModel.isGroupedModeEnabled ? tabsModel.activeGroupID : nil
                            },
                            isWindowFocused: {
                                isWindowFocused
                            }
                        )
                    )
            }
            // Tab exposé: live previews pulled down over the terminal. Last so it
            // covers the HUD overlays; inert (hit-test nil) while hidden. The
            // already-mounted background effect temporarily rises above it while
            // active so its animation remains continuous through the transition.
            tabExposeHost(geometry: geometry, width: width)
                .modifier(DuoControlClearance())
        }
        .frame(width: width)
        // Disable SwiftUI's automatic keyboard avoidance - we handle it manually via terminalBottomPadding
        // which correctly distinguishes docked vs undocked keyboards.
        // A tabletop keyboard frame starts at the terminal's bottom edge, so
        // ignoring it would expand the terminal across the reserved pane.
        .ignoresSafeArea(.keyboard, edges: duoTabletopAvailable && !duoTabletopDisabled ? [] : .all)
    }

    /// Default width of the docked (pinned) tab sidebar column, and the target
    /// the resize divider magnetically snaps to / double-tap resets to. The
    /// floating overlay panel (TabSidebarPresentation / TabSidebarPanelView) is
    /// a SEPARATE fixed 420; the docked column is now user-resizable (see
    /// `TabSidebarLayout`), so the two can differ once the user drags it.
    static let pinnedTabSidebarWidth: CGFloat = TabSidebarLayout.defaultWidth

    /// The width the docked (pinned) tab sidebar column occupies at the given
    /// window width; 0 when the sidebar isn't docked. Layout-only clamp: the
    /// column is user-resizable, capped at half the window so a narrow iPad
    /// pane can't starve the terminal. Do NOT write the clamped value back to
    /// `tabSidebarDockedWidth` — a transiently narrow window (Split View /
    /// Stage Manager) would otherwise permanently shrink the user's chosen
    /// width; it re-expands when the window grows.
    ///
    /// Shared by the layout HStack and by window-level overlays (e.g. the tab
    /// indicator HUD) that must center over the terminal, not the window.
    func dockedTabSidebarWidth(windowWidth: CGFloat) -> CGFloat {
        guard tabSidebarIsDocked else { return 0 }
        let dockedMin = TabSidebarLayout.dockedMinWidth(textSize: tabSidebarTextSize)
        return min(max(tabSidebarDockedWidth, dockedMin), windowWidth * 0.5)
    }

    /// The width the AI agent sidebar occupies on the trailing edge; 0 when
    /// hidden (and on China builds, which ship without the AI sidebar).
    /// Counterpart to `dockedTabSidebarWidth(windowWidth:)` for overlays that
    /// center over the terminal.
    func aiAgentSidebarCurrentWidth() -> CGFloat {
        #if !CHINA_BUILD
        guard terminals.indices.contains(selectedTabIndex),
              shouldShowAISidebar(currentTabId: terminals[selectedTabIndex].id) else { return 0 }
        return aiAgentSidebarWidth
        #else
        return 0
        #endif
    }

    var paneCardsEnterHomeIndicatorStrip: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return roundedPanes && !isPhone && !showsBottomTabBar
        #else
        return false
        #endif
    }

    struct TerminalRowColumns {
        let docked: CGFloat
        let aiSidebar: CGFloat
        let fileManager: CGFloat
        let httpCapture: CGFloat
        let agentInbox: CGFloat
        let gitDiff: CGFloat
        let terminal: CGFloat
    }

    /// Column widths for a content row `width` wide, after Rounded Panes' outer
    /// gaps. Shared with the header so it can find the terminal card.
    /// How far a pill at the foot of the terminal area rises: that area ignores the
    /// keyboard, so it clears the keyboard or the terminal's toolbar. A bottom tab bar
    /// already lifts the whole column.
    func pillKeyboardLift(above terminal: Ghostty.TerminalView?) -> CGFloat {
        showsBottomTabBar ? 0 : max(effectManager.keyboardHeight, terminal?.reservedKeyboardToolbarHeightAtBottom ?? 0)
    }

    func terminalRowColumns(width: CGFloat) -> TerminalRowColumns {
        let cardGap: CGFloat = roundedPanes ? PaneCardStyle.gap : 0
        let rowWidth = width - cardGap * 2
        let dockedWidth = dockedTabSidebarWidth(windowWidth: width)
        #if !CHINA_BUILD
        let sidebarWidth: CGFloat = if !aiAgentSidebarVisibleTabs.isEmpty,
                                       terminals.indices.contains(selectedTabIndex),
                                       shouldShowAISidebar(currentTabId: terminals[selectedTabIndex].id) {
            aiAgentSidebarWidth
        } else {
            0
        }
        #else
        let sidebarWidth: CGFloat = 0
        #endif
        // The file manager column never squeezes the terminal below 320pt.
        let fileManagerWidth = fileManagerShowsSidebar
            ? min(fileManagerSidebarWidth, max(FileManagerSidebarView.minWidth, rowWidth - dockedWidth - sidebarWidth - 320))
            : 0
        // HTTP capture shares the file manager's slot; at most one is docked.
        #if !CHINA_BUILD
        let httpCaptureWidth = httpCaptureShowsSidebar
            ? min(httpCaptureSidebarWidth, max(HTTPCaptureSidebarView.minWidth, rowWidth - dockedWidth - sidebarWidth - 320))
            : 0
        #else
        let httpCaptureWidth: CGFloat = 0
        #endif
        let agentInboxWidth = agentInboxShowsSidebar
            ? min(agentInboxSidebarWidth, max(AgentInboxSidebarView.minWidth, rowWidth - dockedWidth - sidebarWidth - 320))
            : 0
        let gitDiffWidth = gitDiffShowsSidebar
            ? min(gitDiffSidebarWidth, max(GitDiffSidebarView.minWidth, rowWidth - dockedWidth - sidebarWidth - 320))
            : 0
        return TerminalRowColumns(
            docked: dockedWidth,
            aiSidebar: sidebarWidth,
            fileManager: fileManagerWidth,
            httpCapture: httpCaptureWidth,
            agentInbox: agentInboxWidth,
            gitDiff: gitDiffWidth,
            terminal: rowWidth - sidebarWidth - dockedWidth - fileManagerWidth - httpCaptureWidth - agentInboxWidth
                - gitDiffWidth)
    }

    /// The complete terminal and AI sidebar content.
    @ViewBuilder
    func terminalAndSidebarContent(
        geometry: GeometryProxy,
        theme: ResolvedTabBarTheme,
        sheetTheme: ResolvedSheetTheme,
        railInsets: EdgeInsets,
        duoFrontSafeTop: CGFloat = 0
    ) -> some View {
        // Docked (pinned) tab sidebar: a left column that shrinks the terminal.
        // Available on both China and non-China builds.
        let docked = tabSidebarIsDocked
        let dockedWidth = dockedTabSidebarWidth(windowWidth: geometry.size.width)
        let dockedSidebarTheme: ResolvedSheetTheme? = docked ? sheetTheme : nil
        // Rounded panes inset the whole row; columns divide what remains.
        let cardGap: CGFloat = roundedPanes ? PaneCardStyle.gap : 0
        // Floating tabs leave slack beside the cards in the tab row, which
        // already separates them, and Integrated tabs join the adjacent card.
        // Ledger fills the row and keeps the gap.
        let cardTopGap: CGFloat = showsHorizontalTabHeader && topTabStyle != .ledger ? 0 : cardGap
        let cardBottomGap: CGFloat = showsBottomTabBar
            ? (topTabStyle != .ledger ? 0 : cardGap)
            : (paneCardsEnterHomeIndicatorStrip || windowSafeAreaInsets.bottom < cardGap ? cardGap : 0)
        // Mac terminals draw their own translucent background, so the backdrop
        // is painted only around the cards (here and between splits), unless
        // the window backdrop shows there instead.
        #if targetEnvironment(macCatalyst)
        let cardBackdrop: Color? = roundedPanes && !effectManager.isBackdropEnabled
            ? tabBarChromeBackground(theme).opacity(transparencyManager.backgroundOpacity)
            : nil
        #else
        let cardBackdrop: Color? = nil
        #endif
        let columns = terminalRowColumns(width: geometry.size.width)
        #if !CHINA_BUILD
        let currentTabId: UUID? = !aiAgentSidebarVisibleTabs.isEmpty && terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].id
            : nil
        let shouldShowSidebar = currentTabId.map { shouldShowAISidebar(currentTabId: $0) } ?? false
        #endif
        let sidebarWidth = columns.aiSidebar
        let fileManagerWidth = columns.fileManager
        let httpCaptureWidth = columns.httpCapture
        let agentInboxWidth = columns.agentInbox
        let gitDiffWidth = columns.gitDiff
        let terminalWidth = columns.terminal
        let portsTerminal = showRemotePorts && terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].focusedPane?.asTerminal
            : nil
        // Otherwise the globe sits under the software keyboard on iPhone and cannot be tapped.
        let portPillKeyboardLift = pillKeyboardLift(above: portsTerminal)

        HStack(spacing: 0) {
            if let dockedSidebarTheme {
                let windowWidth = geometry.size.width
                DockedTabSidebar {
                    dockedTabSidebar(windowWidth: windowWidth, theme: dockedSidebarTheme)
                }
                .frame(width: dockedWidth)
                .transition(.move(edge: .leading))
                // Paint the docked column above the terminal content so an
                // effect spanning in from the terminal stays behind its
                // controls and resize divider.
                .zIndex(1)
            }

            terminalContentZStack(
                geometry: geometry,
                width: terminalWidth,
                railInsets: railInsets,
                effectLeadingExtension: backgroundEffectIncludesPinnedSidebar
                    && backgroundSidebarEffectID == BackgroundEffectSelection.followTerminalID
                    ? dockedWidth
                    : 0
            )
            .overlay(alignment: .bottomTrailing) {
                if showRemotePorts, let portsTerminal {
                    ListeningPortsPill(
                        terminal: portsTerminal,
                        onOpen: { preview in
                            openPortPreview(preview)
                        },
                        // Leave room for the pill's own 12 pt side padding so a
                        // long chip row scrolls instead of leaving the column.
                        maxWidth: max(120, terminalWidth - railInsets.leading - railInsets.trailing - 24)
                    )
                    // Expanded/busy state belongs to one pane.
                    .id(portsTerminal.uuid)
                    .padding(.bottom, portPillKeyboardLift)
                    .padding(railInsets)
                    .opacity(tabExpose.isActive ? 0 : 1)
                }
            }
            #if !targetEnvironment(macCatalyst) && !os(visionOS)
            .overlay(alignment: .bottom) {
                KeyboardPinHintHost(tabsModel: tabsModel)
                    .modifier(trailingPanelBottomClearance(geometry))
                    .padding(railInsets)
                    .opacity(tabExpose.isActive ? 0 : 1)
                    .themeTint(sheetAccentColor)
                    .optionalColorSchemeEnvironment(sheetColorSchemeForSheets)
            }
            #endif

            // The row ignores the keyboard; touch controls at a column's foot must clear it.
            fileManagerSidebarColumn(width: fileManagerWidth, totalWidth: geometry.size.width,
                                     bottomClearance: fileManagerWidth > 0 ? trailingPanelBottomClearance(geometry) : .init())

            agentInboxSidebarColumn(width: agentInboxWidth, totalWidth: geometry.size.width,
                                    bottomClearance: agentInboxWidth > 0 ? trailingPanelBottomClearance(geometry) : .init())

            gitDiffSidebarColumn(width: gitDiffWidth, totalWidth: geometry.size.width,
                                 bottomClearance: gitDiffWidth > 0 ? trailingPanelBottomClearance(geometry) : .init())

            #if !CHINA_BUILD
            httpCaptureSidebarColumn(width: httpCaptureWidth, totalWidth: geometry.size.width)

            if shouldShowSidebar, let currentTabId, let session = aiAgentSessions[currentTabId] {
                aiSidebarView(currentTabId: currentTabId, session: session, sidebarWidth: sidebarWidth, totalWidth: geometry.size.width,
                              bottomClearance: trailingPanelBottomClearance(geometry))
            }
            #endif
        }
        // Above the docked column's zIndex, so HUDs can float over the sidebar.
        .overlay(alignment: .leading) {
            floatingHUDOverlays(theme: theme)
                .modifier(DuoControlClearance())
                // On Duo's front display in Side Rail mode the terminal canvas
                // extends to the vertical screen edges, stripping safe area
                // insets; keep floating HUDs clear of the rounded display corners.
                .padding(railInsets)
                .padding(.top, duoFrontSafeTop)
                .padding(.bottom, duoLayout.extendsTerminalToVerticalEdges ? windowSafeAreaInsets.bottom : 0)
                // Exposé covers the terminal, and with it these HUDs.
                .opacity(tabExpose.isActive ? 0 : 1)
                .frame(width: dockedWidth + terminalWidth)
                .ignoresSafeArea(.keyboard, edges: duoTabletopAvailable && !duoTabletopDisabled ? [] : .all)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The sidebar fill sits below its controls. Linked effects span in from
        // the terminal; independently selected effects draw inside this column.
        .background(alignment: .leading) {
            if let dockedSidebarTheme {
                let dockedSidebarSurface = dockedSidebarTheme.themeColors?.background ?? Color(uiColor: .systemBackground)
                dockedTabSidebarBackground(theme: dockedSidebarTheme)
                    .overlay {
                        if backgroundSidebarEffectID != BackgroundEffectSelection.followTerminalID,
                           let effect = effectManager.effect(withId: backgroundSidebarEffectID) {
                            GeometryReader { proxy in
                                let _ = effectManager.keyboardStateVersion
                                effect.createEffectView()
                                    .environment(\.terminalEffectBottomInset, effectBottomInset(in: proxy.frame(in: .global)))
                            }
                            .id(effect.id)
                            .blendMode(effectManager.isLightTheme ? .multiply : .plusLighter)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .frame(width: dockedWidth - cardGap)
                    .clipShape(PaneCardStyle.shape(rounded: roundedPanes))
                    .paneCardDepth(roundedPanes, shape: PaneCardStyle.shape(rounded: true),
                                   palette: IntegratedTabEdgePalette(cardSurface: dockedSidebarSurface))
                    // Keyboard too: a floating keyboard's strip-sized region
                    // would stop the fill short of the bottom edge.
                    .ignoresSafeArea([.container, .keyboard], edges: roundedPanes ? [] : .bottom)
            }
        }
        // iPad cards run into the home-indicator strip (the surface inset keeps
        // the grid above it). iPhone display corners would clip them there, so
        // its cards stop at the strip, which already separates the bottom edge.
        .padding(EdgeInsets(top: cardTopGap, leading: cardGap, bottom: cardBottomGap, trailing: cardGap))
        .background {
            if let cardBackdrop {
                GeometryReader { proxy in
                    let height = max(0, proxy.size.height - cardTopGap - cardBottomGap)
                    PaneCardBackdropShape(holes: [
                        .init(rect: CGRect(x: cardGap, y: cardTopGap, width: max(0, dockedWidth - cardGap), height: height),
                              cornerRadius: PaneCardStyle.cornerRadius),
                        .init(rect: CGRect(x: cardGap + dockedWidth, y: cardTopGap, width: terminalWidth, height: height),
                              cornerRadius: 0),
                    ])
                    .fill(cardBackdrop, style: FillStyle(eoFill: true))
                }
                .allowsHitTesting(false)
            }
        }
        .environment(\.paneCardBackdrop, cardBackdrop)
        .environment(\.paneCardRimPalette, theme.integratedEdgePalette)
        .environment(\.floatingPaneTheme, FloatingPaneTheme(
            theme: theme, style: topTabStyle, strip: tabBarChromeBackground(theme)))
        // Keyboard too: a floating keyboard reports a strip-sized keyboard
        // region that would lift the cards out of the strip.
        .ignoresSafeArea([.container, .keyboard], edges: paneCardsEnterHomeIndicatorStrip ? .bottom : [])
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: docked)
        // Animate width changes when the docked column toggles/snaps, but never
        // during the live drag (the gesture drives width directly). Outside the
        // CHINA gate — the docked path ships on China builds too.
        .animation(tabSidebarIsDragging ? .none : .interactiveSpring(), value: dockedWidth)
        .animation(fileManagerSidebarIsDragging ? .none : .spring(response: 0.3, dampingFraction: 0.85), value: fileManagerWidth)
        .animation(agentInboxSidebarIsDragging ? .none : .spring(response: 0.3, dampingFraction: 0.85), value: agentInboxWidth)
        .animation(gitDiffSidebarIsDragging ? .none : .spring(response: 0.3, dampingFraction: 0.85), value: gitDiffWidth)
        #if !CHINA_BUILD
        .animation(httpCaptureSidebarIsDragging ? .none : .spring(response: 0.3, dampingFraction: 0.85), value: httpCaptureWidth)
        .animation(
            aiAgentSidebarIsDragging ? .none : .spring(response: 0.3, dampingFraction: 0.85),
            value: shouldShowSidebar
        )
        .animation(
            aiAgentSidebarIsDragging ? .none : .interactiveSpring(),
            value: sidebarWidth
        )
        #endif
    }

    // Build the column in its own body after the GeometryReader and terminal
    // row builders have unwound. Their large intermediate views otherwise
    // share the stack with sidebar construction during a tab close.
    private struct DockedTabSidebar<Content: View>: View {
        let content: () -> Content

        var body: some View { content() }
    }

    /// The pinned tab sidebar rendered inline as a docked left column (square
    /// edges + trailing separator). Reuses the same `VerticalTabSidebar`
    /// content the floating overlay hosts. On Mac Catalyst the user can opt
    /// into matching the terminal window's background opacity.
    @ViewBuilder
    private func dockedTabSidebar(
        windowWidth: CGFloat,
        theme: ResolvedSheetTheme
    ) -> some View {
        HStack(spacing: 0) {
            verticalTabSidebarContent(
                sheetTheme: theme,
                isDocked: true,
                dockedBottomClearance: DockedClearance { dockedSidebarBottomClearance() }
            )
                // Zero minimum and a clip, so content wider than the column
                // (a half-window cap can undercut the floor) is cut off at the
                // divider and never pushes it under the terminal.
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .clipped()
                .paneCardClip(roundedPanes)

            // Resize divider on the column's trailing edge (drag right widens).
            // Its 1pt line replaces the old static trailing separator and lives
            // INSIDE the column's width so the 16pt hit area never overhangs the
            // terminal. Snaps to / double-taps back to the default width.
            SidebarResizeDivider(
                side: .left,
                width: $tabSidebarDockedWidth,
                isDragging: $tabSidebarIsDragging,
                minWidth: TabSidebarLayout.dockedMinWidth(textSize: tabSidebarTextSize),
                maxWidth: windowWidth * 0.5,
                defaultWidth: TabSidebarLayout.defaultWidth,
                cardGap: roundedPanes ? PaneCardStyle.gap : nil,
                // The parent supplies the fill below the effect. Keeping the
                // divider hit area clear leaves that canvas visible across its
                // 16pt interaction strip.
                backgroundColor: .clear,
                onCommit: { TabSidebarLayout.saveDockedWidth($0) }
            )
        }
        .frame(maxHeight: .infinity)
        // Match the floating panel's `.tint(...)` so standard controls and
        // context menus in the docked column carry the theme accent too (and the
        // divider's drag-accent resolves to the theme color). The sidebar's own
        // glyphs use the explicit `accentTint`, since `.tint` doesn't reach
        // `Color.accentColor` inside its hosting controller — see
        // VerticalTabSidebar.accentTint. `nil` = no override.
        .themeTint(theme.accentColor)
        // Match the floating panel (TabSidebarPresentation): without this the
        // docked column's `.primary`/`.secondary` content follows the *device*
        // appearance, rendering black-on-dark (unreadable) under a dark theme
        // when the device is in Light mode. `nil` = no override.
        .optionalColorSchemeEnvironment(theme.colorScheme)
    }

    /// Theme surface below the docked sidebar's share of the continuous effect
    /// canvas. Kept separate from `dockedTabSidebar` so the effect can composite
    /// over the fill while tab rows and controls remain crisp above it.
    private func dockedTabSidebarBackground(theme: ResolvedSheetTheme) -> Color {
        let opaque = theme.themeColors?.background ?? Color(uiColor: .systemBackground)
        guard transparencyManager.pinnedSidebarTransparencyEnabled else { return opaque }
        return (theme.translucentBackground ?? opaque).opacity(transparencyManager.effectiveBackgroundOpacity)
    }

    #if !os(visionOS) && !targetEnvironment(macCatalyst)
    /// The pane currently owning this window's bottom keyboard/toolbar.
    ///
    /// During a tab switch, `MainView.body` evaluates as soon as `selectedTabID`
    /// changes — before `handleSelectedTabChange` transfers first responder to
    /// the incoming tab (and throughout rapid key-repeat scrubbing). Asking only
    /// `terminals[selectedTabIndex].focusedPane` during that window reads `0`
    /// from the not-yet-focused incoming pane, causing `dockedBottomClearance`
    /// (and the pinned sidebar's usage footer) to dip to `0` and bounce back up
    /// on the next turn. Falling back to the outgoing first-responder pane
    /// bridges the handoff seamlessly with zero clearance dip.
    private var activeKeyboardToolbarPane: SplitPaneView? {
        let selectedPane = terminals.indices.contains(selectedTabIndex)
            ? terminals[selectedTabIndex].focusedPane
            : nil
        if let selectedPane,
           selectedPane.isFirstResponder
            || selectedPane.reservedKeyboardToolbarHeightAtBottom > 0
            || selectedPane.dockedTouchKeyboardFrameInScreen != nil {
            return selectedPane
        }
        // The pane a zoom just left keeps the keyboard until the incoming one is
        // in the window.
        if let selectedPane, selectedPane.awaitsWindowForFocus,
           let owner = terminals[selectedTabIndex].splitTree.first(where: { $0.isFirstResponder }) {
            return owner
        }
        if let displayedID = tabsModel.displayedTabID,
           let displayedPane = tabsModel.tab(withID: displayedID)?.focusedPane,
           displayedPane.isFirstResponder
            || displayedPane.reservedKeyboardToolbarHeightAtBottom > 0
            || displayedPane.dockedTouchKeyboardFrameInScreen != nil {
            return displayedPane
        }
        for tab in terminals {
            if let pane = tab.focusedPane, pane.isFirstResponder {
                return pane
            }
        }
        return selectedPane
    }
    #endif

    /// Bottom clearance for the docked tab sidebar's content so it stays
    /// clear of whatever occupies the window's bottom edge. Two cases,
    /// mirroring the terminal's own `terminalBottomPadding`:
    ///
    /// - Docked software keyboard visible: the keyboard spans the full window
    ///   width, so the column's lower rows and footer are covered and
    ///   unreachable unless the content compresses. Clearance is the
    ///   keyboard's coverage (its frame already includes the accessory
    ///   toolbar), minus the bottom inset the column's content already sits
    ///   above (the safe area, or the card gap with rounded panes).
    /// - Otherwise, the keyboard toolbar docked at the bottom edge (hardware
    ///   keyboard, toolbar-only mode, or a floating software keyboard):
    ///   clearance is the active toolbar-owning pane's reservation.
    ///
    /// The sidebar applies `.ignoresSafeArea(.keyboard)`, so SwiftUI's own
    /// avoidance never double-applies; this value is the only bottom inset.
    ///
    /// `columnBottom` (window space) caps the clearance at what actually
    /// overlaps the column: Duo tabletop already ends the row above the fold.
    private func dockedSidebarBottomClearance(columnBottom: CGFloat? = nil) -> CGFloat {
        #if os(visionOS) || targetEnvironment(macCatalyst)
        return 0
        #else
        // Register the SwiftUI dependency so keyboard show/hide, toolbar
        // collapse, and drawer-height changes re-evaluate this (same
        // mechanism terminalTabsView uses for the terminal's own padding).
        let _ = effectManager.keyboardStateVersion
        // A bottom tab bar already lifts the column above both.
        guard !showsBottomTabBar, let pane = activeKeyboardToolbarPane else { return 0 }
        // The system frame stays stationary during a scrollback slide. Use
        // the same reservation as the terminal, already inside the card gap.
        if let slide = pane.asTerminal?.keyboardAccessoryController?.keyboardSlide,
           slide.reservedHeight > 0, !duoTabletopAvailable || duoTabletopDisabled {
            let remaining = max(0, slide.reservedHeight - slide.exposedHeight)
            guard let columnBottom, let host = pane.enclosingSplitHost, let window = host.window else { return remaining }
            let top = host.convert(host.bounds, to: window).maxY + slide.exposedHeight
            return Self.capped(remaining, obstructionTop: top, columnBottom: columnBottom)
        }
        guard let window = pane.window ?? overlayPreservationHostWindow else { return 0 }
        let touchKeyboardFrame = pane.dockedTouchKeyboardFrameInScreen
        let keyboardFrame = window.convert(touchKeyboardFrame ?? effectManager.keyboardFrame,
                                           from: window.screen.coordinateSpace)
        if (touchKeyboardFrame != nil || TerminalKeyboardGeometry.isDocked(keyboard: keyboardFrame, container: window.bounds)) {
            let coverage = TerminalKeyboardGeometry.overlapHeight(keyboard: keyboardFrame, container: window.bounds)
            guard coverage > 0 else { return 0 }
            // Rounded cards end one card gap above the screen edge, not at the strip.
            let stripClearance = paneCardsEnterHomeIndicatorStrip ? PaneCardStyle.gap : windowSafeAreaInsets.bottom
            return Self.capped(max(0, coverage - stripClearance), obstructionTop: keyboardFrame.minY, columnBottom: columnBottom)
        }
        // Not gated on the keyboard: the reservation itself requires the
        // pane to hold first responder (bridged across tab switches by
        // `activeKeyboardToolbarPane`), so it is 0 whenever no toolbar is
        // docked at the bottom edge.
        // A trailing column measures the toolbar where it really is: on Duo it
        // can sit above the fold, with no reservation at the window bottom.
        if let columnBottom, let accessory = pane.keyboardAccessoryFrameInScreen {
            let frame = window.convert(accessory, from: window.screen.coordinateSpace)
            return max(0, columnBottom - frame.minY)
        }
        let reservation = pane.reservedKeyboardToolbarHeightAtBottom
        return Self.capped(reservation, obstructionTop: window.bounds.maxY - reservation, columnBottom: columnBottom)
        #endif
    }

    private static func capped(_ clearance: CGFloat, obstructionTop: CGFloat, columnBottom: CGFloat?) -> CGFloat {
        guard let columnBottom else { return clearance }
        return min(clearance, max(0, columnBottom - obstructionTop))
    }

    /// Clearance for a panel column or tip at the row's foot, measured against that row.
    private func trailingPanelBottomClearance(_ row: GeometryProxy) -> DockedClearance {
        let columnBottom = row.frame(in: .global).maxY
        return DockedClearance { dockedSidebarBottomClearance(columnBottom: columnBottom) }
    }

    #if !CHINA_BUILD
    /// Whether to show the AI sidebar for the given tab.
    func shouldShowAISidebar(currentTabId: UUID) -> Bool {
        !isPhone &&
        AICredentialsManager.shared.aiAgentPresentationMode == .sidebar &&
        terminals.indices.contains(selectedTabIndex) &&
        aiAgentSidebarVisibleTabs.contains(currentTabId) &&
        aiAgentSessions[currentTabId] != nil
    }

    /// The AI Agent sidebar view.
    @ViewBuilder
    func aiSidebarView(currentTabId: UUID, session: AIAgentSession, sidebarWidth: CGFloat, totalWidth: CGFloat,
                       bottomClearance: DockedClearance = .init()) -> some View {
        AIAgentSidebarContainer(
            isPresented: Binding(
                get: { aiAgentSidebarVisibleTabs.contains(currentTabId) },
                set: { newValue in
                    if newValue {
                        aiAgentSidebarVisibleTabs.insert(currentTabId)
                    } else {
                        aiAgentSidebarVisibleTabs.remove(currentTabId)
                    }
                }
            ),
            session: session,
            tabID: currentTabId,
            isDragging: $aiAgentSidebarIsDragging,
            sidebarWidth: $aiAgentSidebarWidth,
            totalWidth: totalWidth,
            // Keep the chat mounted when the keyboard chooser hides the toolbar.
            actionsInRail: duoSystemRailHostsActions,
            bottomClearance: bottomClearance
        )
        .frame(width: sidebarWidth)
        .transition(AnyTransition.move(edge: .trailing).combined(with: .opacity))
        .themeTint(sheetAccentColor)
        .optionalColorSchemeEnvironment(sheetColorSchemeForSheets)
    }
    #endif
}

// MARK: - Docked Tab Sidebar Width Persistence

/// Persistence + bounds for the user-resizable docked tab sidebar width.
/// Plain `UserDefaults` (not `@AppStorage`) so reads/writes don't republish and
/// re-render `MainView` during a live drag — the live value lives in MainView's
/// `tabSidebarDockedWidth` `@State` and is saved here only on drag end / reset.
enum TabSidebarLayout {
    /// Floor for the docked column up to the standard text size (keeps the tab
    /// list usable).
    static let minWidth: CGFloat = 240
    /// Floor from the large text size up, where rows and their 40pt accessory
    /// targets need the room. The header row narrows its own buttons, so it
    /// fits either floor.
    static let minWidthLargeText: CGFloat = 320
    /// Default width + the divider's magnetic-snap / double-tap-reset target.
    static let defaultWidth: CGFloat = 420

    /// The resize floor for the docked column at the current text size,
    /// sliding between the two floors as the text grows.
    static func dockedMinWidth(textSize: Double) -> CGFloat {
        let span = SidebarTextSize.large - SidebarTextSize.standard
        let t = min(max((textSize - SidebarTextSize.standard) / span, 0), 1)
        return (minWidth + (minWidthLargeText - minWidth) * CGFloat(t)).rounded()
    }

    static func loadDockedWidth() -> CGFloat {
        let saved = SettingsStore.shared.get(Settings.Sidebar.dockedWidth)
        return saved >= Double(minWidth) ? CGFloat(saved) : defaultWidth
    }

    static func saveDockedWidth(_ width: CGFloat) {
        SettingsStore.shared.set(Settings.Sidebar.dockedWidth, Double(max(width, minWidth)))
    }
}

/// A clip rectangle that reaches past its view's bottom edge.
struct BottomExtendedRect: Shape {
    let bottom: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + max(0, bottom)))
    }
}

/// Explicit SwiftUI identity for a tab's split-tree subtree: the tab's stable
/// UUID plus the splits' structure. See the `.id(...)` call in `TerminalTabSlotView`.
/// Without the zoom: the host swaps the zoomed pane in place, attaching it before
/// the old one leaves. A rebuild would take the old one out first, dropping first
/// responder, and the keyboard and toolbar with it.
private struct TabSplitTreeIdentity: Hashable {
    let tabID: UUID
    let root: SplitTree<SplitPaneView>.Node.StructuralIdentity?
}

private struct TerminalTabSlotLayoutSignature: Equatable {
    let containerFrame: CGRect
    let containerSafeAreaBottom: CGFloat
    let keyboardFrame: CGRect
    let keyboardHeight: CGFloat
    let accessoryFrame: CGRect?
    let touchKeyboardFrame: CGRect?
    let containerBottomSafeAreaExpansion: CGFloat
}

/// Per-tab isolated view in `terminalTabsStack`. Reads `tab.isSelectedInWindow`
/// and `tab.isDisplayedInWindow` inside its own `body` and conforms to `Equatable`
/// so switching tabs only re-evaluates the outgoing and incoming tabs—skipping
/// `terminalBottomPadding` and `TerminalSplitTreeView.updateUIView` on all hidden tabs.
private struct TerminalTabSlotView: View, Equatable {
    let tab: TabModel
    let layer: MainView.TerminalTabsLayer
    let width: CGFloat
    let appTabSwipeState: MainView.AppTabSwipeState?
    let selectedBottomToolbarHeight: CGFloat
    let allowsKeyboardUnderlap: Bool
    let tabletopUnderlap: CGFloat
    let roundedPanes: Bool
    let showsHorizontalTabs: Bool
    let topTabStyle: TopTabStyle
    let horizontalTabPosition: TabBarPosition
    let integratedTabsJoinCards: Bool
    let integratedTabJoin: IntegratedTabJoin
    let integratedTabSurface: IntegratedTabSurface
    let paneCardGaps: PaneCardGaps
    let allowsPaneRearrangement: Bool
    let tabAllowsTerminalEffects: Bool
    let layoutSignature: TerminalTabSlotLayoutSignature
    /// Equality ignores the padding closure, and a stage as wide as the device
    /// area changes nothing else when presenting starts or stops.
    let presentsExternally: Bool
    let computeBottomPadding: (CGFloat, Bool) -> CGFloat
    let onMove: (SplitPaneView, SplitPaneView, PaneDropZone) -> Void
    let tabMove: PaneTabMove
    let onZoom: (SplitPaneView) -> Void
    let onFocusPane: (SplitPaneView) -> Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tab === rhs.tab
            && lhs.layer == rhs.layer
            && lhs.width == rhs.width
            && lhs.appTabSwipeState == rhs.appTabSwipeState
            && lhs.selectedBottomToolbarHeight == rhs.selectedBottomToolbarHeight
            && lhs.allowsKeyboardUnderlap == rhs.allowsKeyboardUnderlap
            && lhs.tabletopUnderlap == rhs.tabletopUnderlap
            && lhs.roundedPanes == rhs.roundedPanes
            && lhs.showsHorizontalTabs == rhs.showsHorizontalTabs
            && lhs.topTabStyle == rhs.topTabStyle
            && lhs.horizontalTabPosition == rhs.horizontalTabPosition
            && lhs.integratedTabsJoinCards == rhs.integratedTabsJoinCards
            && lhs.integratedTabJoin === rhs.integratedTabJoin
            && lhs.integratedTabSurface === rhs.integratedTabSurface
            && lhs.paneCardGaps === rhs.paneCardGaps
            && lhs.allowsPaneRearrangement == rhs.allowsPaneRearrangement
            && lhs.tabAllowsTerminalEffects == rhs.tabAllowsTerminalEffects
            && lhs.layoutSignature == rhs.layoutSignature
            && lhs.presentsExternally == rhs.presentsExternally
    }

    private func visualMetrics(isDisplayed: Bool) -> (opacity: Double, offsetX: CGFloat, zIndex: Double) {
        guard let state = appTabSwipeState else {
            return (isDisplayed ? 1 : 0, 0, isDisplayed ? 1 : 0)
        }
        guard let offsetX = state.offsetX(for: tab.id, width: width) else { return (0, 0, 0) }
        return (1, offsetX, tab.id == state.sourceTabID ? 2 : 1)
    }

    var body: some View {
        let isSelected = tab.isSelectedInWindow
        let isDisplayed = tab.isDisplayedInWindow
        if !tab.splitTree.isEmpty {
            let terminalEffectsEnabled = tabAllowsTerminalEffects
            let metrics = visualMetrics(isDisplayed: isDisplayed)
            let liveBottomToolbarHeight = tab.focusedPane?.reservedKeyboardToolbarHeightAtBottom ?? 0
            // A herdr tab can be claimed while it is not showing (Take
            // Control), and the size claimed is the size it lays out
            // at. Its own pane is not first responder, so borrow the
            // selected tab's reservation rather than reserving nothing,
            // or it claims several rows too tall and reflows twice.
            // Rex and herdr-core report their size even while hidden.
            let hiddenBottomToolbarHeight: CGFloat =
                (tab.isHerdrWindow || tab.isHerdrGateway || tab.isRexWindow || tab.isHerdrCoreWindow)
                ? selectedBottomToolbarHeight : 0
            // During an app-tab swipe both visible tabs must use the
            // same reservation. During a normal switch, the incoming selected
            // tab may not be first responder on the first body pass yet, so
            // borrow `selectedBottomToolbarHeight` (from the outgoing
            // responder) instead of dipping to 0 for a frame.
            let reservedBottomToolbarHeight: CGFloat = appTabSwipeState?
                .reservedBottomToolbarHeight(for: tab.id)
                ?? ((isSelected || isDisplayed)
                    ? (liveBottomToolbarHeight > 0 ? liveBottomToolbarHeight : selectedBottomToolbarHeight)
                    : hiddenBottomToolbarHeight)
            let bottomPadding = computeBottomPadding(reservedBottomToolbarHeight, terminalEffectsEnabled)
            Group {
                switch layer {
                case .underlay:
                    PaneUnderlay(model: tab.paneUnderlay)
                case .content:
                    TerminalSplitTreeView(
                        tree: tab.splitLayout,
                        onResize: tab.resizeSplit,
                        onMove: onMove,
                        tabMove: tabMove,
                        onZoom: onZoom,
                        onFocusPane: onFocusPane,
                        allowsPaneRearrangement: allowsPaneRearrangement,
                        isActive: isSelected,
                        focusedPane: tab.focusedPane,
                        terminalEffectsEnabled: terminalEffectsEnabled,
                        routesFocusedProgressToIntegratedEdge: topTabStyle == .integrated
                            && showsHorizontalTabs,
                        progressBarPosition: horizontalTabPosition,
                        // Both cards are visible during a swipe. During a delayed
                        // switch the displayed tab can differ from the selected one.
                        integratedTabJoin: metrics.opacity > 0 && integratedTabsJoinCards && showsHorizontalTabs
                            ? integratedTabJoin : nil,
                        tracksSwipe: appTabSwipeState.map { $0.sourceTabID == tab.id || $0.targetTabID == tab.id } ?? false,
                        paneUnderlay: tab.paneUnderlay,
                        integratedTabSurface: topTabStyle == .integrated && showsHorizontalTabs
                            ? integratedTabSurface : nil,
                        paneCardGaps: roundedPanes ? paneCardGaps : nil,
                        tabID: tab.id
                    )
                    // The padding is exactly the band the toolbar and keyboard cover.
                    .environment(\.terminalKeyboardUnderlap,
                                 allowsKeyboardUnderlap ? bottomPadding + tabletopUnderlap : 0)
                    .id(TabSplitTreeIdentity(tabID: tab.id, root: tab.splitTree.root?.structuralIdentity))
                    .overlay(alignment: .top) {
                        if let message = tab.paneMove.errorMessage {
                            Text(message)
                                .font(.callout)
                                .padding(10)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                                .padding(8)
                                .allowsHitTesting(false)
                                .accessibilityLabel(message)
                        }
                    }
                }
            }
            .opacity(metrics.opacity)
            .offset(x: metrics.offsetX)
            .zIndex(metrics.zIndex)
            // Disabling interaction resigns a first responder inside, so the
            // outgoing tab keeps it until the incoming pane (a herdr or tmux
            // attach not yet in the window) can take the keyboard over.
            .allowsHitTesting(layer == .content
                && (isSelected || tab.focusedPane?.isFirstResponder == true)
                && (appTabSwipeState == nil || tab.id == appTabSwipeState?.sourceTabID))
            .padding(.bottom, bottomPadding)
            .transaction {
                if appTabSwipeState?.isSettling != true {
                    $0.animation = nil
                }
            }
            // An animated close would fade a translucent tab over the
            // reveal backdrop. Hidden tabs are at opacity 0 anyway.
            .transition(.identity)
        }
    }
}

private struct TmuxReconnectSwipeFallbackView: UIViewRepresentable {
    enum Action {
        case disabled
        case tabNavigation(@MainActor () -> Void)

        var isEnabled: Bool {
            if case .tabNavigation = self { return true }
            return false
        }
    }

    let leftAction: Action
    let rightAction: Action

    func makeCoordinator() -> Coordinator {
        Coordinator(leftAction: leftAction, rightAction: rightAction)
    }

    func makeUIView(context: Context) -> SwipeFallbackUIView {
        let view = SwipeFallbackUIView()
        view.configure(coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: SwipeFallbackUIView, context: Context) {
        context.coordinator.leftAction = leftAction
        context.coordinator.rightAction = rightAction
        uiView.leftSwipe.isEnabled = leftAction.isEnabled
        uiView.rightSwipe.isEnabled = rightAction.isEnabled
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var leftAction: Action
        var rightAction: Action

        init(leftAction: Action, rightAction: Action) {
            self.leftAction = leftAction
            self.rightAction = rightAction
        }

        @objc
        func handleLeftSwipe(_ gesture: UISwipeGestureRecognizer) {
            perform(leftAction)
        }

        @objc
        func handleRightSwipe(_ gesture: UISwipeGestureRecognizer) {
            perform(rightAction)
        }

        private func perform(_ action: Action) {
            guard case .tabNavigation(let handler) = action else { return }
            #if !os(visionOS)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
            handler()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard touch.type == .direct else { return false }
            guard let view = gestureRecognizer.view else { return false }

            // Preserve the window-level tab-sidebar edge pan. A left-edge
            // rightward swipe should open the drawer, not switch to the previous
            // tab. This mirrors TabSidebarEdgeSwipe's activation band.
            if let fallbackView = view as? SwipeFallbackUIView,
               gestureRecognizer === fallbackView.rightSwipe,
               touch.location(in: view).x <= 32 {
                return false
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    final class SwipeFallbackUIView: UIView {
        let leftSwipe = UISwipeGestureRecognizer()
        let rightSwipe = UISwipeGestureRecognizer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isOpaque = false
            isUserInteractionEnabled = true

            leftSwipe.direction = .left
            leftSwipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            leftSwipe.cancelsTouchesInView = false
            addGestureRecognizer(leftSwipe)

            rightSwipe.direction = .right
            rightSwipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            rightSwipe.cancelsTouchesInView = false
            addGestureRecognizer(rightSwipe)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func configure(coordinator: Coordinator) {
            leftSwipe.removeTarget(nil, action: nil)
            rightSwipe.removeTarget(nil, action: nil)

            leftSwipe.addTarget(coordinator, action: #selector(Coordinator.handleLeftSwipe(_:)))
            rightSwipe.addTarget(coordinator, action: #selector(Coordinator.handleRightSwipe(_:)))
            leftSwipe.delegate = coordinator
            rightSwipe.delegate = coordinator
        }
    }
}

// MARK: - Isolated Overlay Hosts

/// Resolves the active tab's focused terminal inside child `body` views so
/// `@Observable` reads on `TerminalPaneState` never invalidate `MainView.body`.
@MainActor
private func overlayFocusedTerminal(in tabsModel: TabsModel) -> Ghostty.TerminalView? {
    let index = tabsModel.selectedTabIndex ?? 0
    guard tabsModel.tabs.indices.contains(index) else { return nil }
    return tabsModel.tabs[index].focusedTerminal
}

private struct TerminalReconnectionOverlayHost: View {
    let tabsModel: TabsModel
    let windowId: String
    let theme: ResolvedSheetTheme
    let bottomClearanceProvider: (GeometryProxy, Ghostty.TerminalView) -> CGFloat
    let onSSHRetry: (Ghostty.TerminalView, SSHRetryAction) -> Void

    var body: some View {
        if let focusedTerminal = overlayFocusedTerminal(in: tabsModel),
           focusedTerminal.state.showsReconnectionOverlay {
            GeometryReader { geometry in
                let _ = EffectManager.shared.keyboardStateVersion
                prompt(for: focusedTerminal, bottomClearance: bottomClearanceProvider(geometry, focusedTerminal))
            }
            .fileManagerTheme(theme)
            .id(focusedTerminal.uuid)
        }
    }

    @ViewBuilder
    private func prompt(for focusedTerminal: Ghostty.TerminalView, bottomClearance: CGFloat) -> some View {
        let close = {
            NotificationCenter.default.post(
                name: .closeSplit, object: focusedTerminal, userInfo: ["windowId": windowId])
        }
        if let failure = focusedTerminal.state.initialSSHFailure,
           case .ssh(let config) = focusedTerminal.connectionConfig {
            SSHFailureOverlay(failure: failure, config: config, bottomClearance: bottomClearance,
                              onRetry: { onSSHRetry(focusedTerminal, $0) }, onClose: close)
        } else {
            ReconnectionOverlayView(
                state: focusedTerminal.state.restorationState,
                connectionConfig: focusedTerminal.connectionConfig,
                bottomClearance: bottomClearance,
                onReconnect: {
                    if focusedTerminal.state.restorationState == .needsAuthentication,
                       case .ssh(let config) = focusedTerminal.connectionConfig {
                        focusedTerminal.terminalRequestAuthentication(config)
                    } else if focusedTerminal.state.isLiveDisconnectionOverlay {
                        focusedTerminal.state.isLiveDisconnectionOverlay = false
                        focusedTerminal.state.restorationState = .none
                        focusedTerminal.manualReconnect()
                    } else {
                        TerminalRestorationReconnector.retryReconnection(for: focusedTerminal)
                    }
                },
                onEnterPassword: { password in
                    TerminalRestorationReconnector.handlePasswordEntry(for: focusedTerminal, password: password)
                },
                onClose: close
            )
        }
    }
}

private struct TerminalSearchOverlayHost: View {
    let tabsModel: TabsModel

    var body: some View {
        if let focusedTerminal = overlayFocusedTerminal(in: tabsModel),
           let searchState = focusedTerminal.state.searchState {
            // Hosted in a UIKit container so a native pan can drag it smoothly;
            // a SwiftUI DragGesture fights the bar's TextField/buttons for touches.
            // Dismissal honors the customizable start_search binding by answering the
            // app's Find menu action (findInTerminal) while the bar is focused; Escape
            // dismisses via a host UIKeyCommand.
            DraggableHUDContainer(
                dismissShortcuts: [.escape],
                forwardsFindToggle: true,
                onDismiss: { focusedTerminal.closeSearch() }
            ) {
                TerminalSearchOverlay(
                    searchState: searchState,
                    onSearch: { focusedTerminal.performSearch($0) },
                    onNavigate: { focusedTerminal.navigateSearch(direction: $0) },
                    onClose: { focusedTerminal.closeSearch() }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#if !targetEnvironment(macCatalyst) && !os(visionOS)
private struct KeyboardPinHintHost: View {
    let tabsModel: TabsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let terminal = overlayFocusedTerminal(in: tabsModel)
        let shown = terminal?.state.showsKeyboardPinHint == true
        ZStack {
            if let terminal, shown {
                KeyboardPinHint { terminal.state.showsKeyboardPinHint = false }
                    .padding(12)
                    // Leaving the pane ends the tip; it does not wait there.
                    .onDisappear { terminal.state.showsKeyboardPinHint = false }
                    .id(terminal.uuid)
                    .transition(reduceMotion ? .opacity
                        : .scale(scale: 0.9, anchor: .bottom).combined(with: .offset(y: 24)).combined(with: .opacity))
            }
        }
        // Arrives as the keys finish leaving, and goes at once.
        .animation(shown ? .spring(duration: 0.45, bounce: 0.25).delay(0.3) : .smooth(duration: 0.2), value: shown)
    }
}
#endif

private struct TerminalComposeOverlayHost: View {
    let tabsModel: TabsModel

    var body: some View {
        if let focusedTerminal = overlayFocusedTerminal(in: tabsModel),
           focusedTerminal.state.showComposeOverlay {
            TerminalComposeOverlay(
                initialText: focusedTerminal.state.composeText,
                onSend: { text in
                    focusedTerminal.sendComposedText(text)
                    // Explicitly clear persisted text so future opens start empty.
                    // Don't rely on onChange firing before onClose removes the overlay.
                    focusedTerminal.state.composeText = ""
                },
                onClose: {
                    // Restore first responder to terminal BEFORE removing overlay
                    // so the keyboard transitions smoothly without bounce
                    focusedTerminal.becomeFirstResponder()
                    focusedTerminal.state.showComposeOverlay = false
                },
                onTextChanged: { newText in
                    focusedTerminal.state.composeText = newText
                },
                keyboardAccessory: focusedTerminal.shouldShowKeyboardToolbar ? focusedTerminal.keyboardAccessory : nil,
                onTextViewCreated: { textView in
                    focusedTerminal.state.activeComposeTextView = textView
                }
            )
            .id(focusedTerminal.uuid)
        }
    }
}

private struct TerminalSessionDiscoveryOverlayHost: View {
    let tabsModel: TabsModel
    let bottomClearanceProvider: (GeometryProxy, Ghostty.TerminalView) -> CGFloat

    var body: some View {
        if let focusedTerminal = overlayFocusedTerminal(in: tabsModel),
           let sessions = focusedTerminal.state.discoveredSessions,
           // A manual run keeps the card for an empty result, so it can report back.
           !sessions.isEmpty || focusedTerminal.state.sessionDiscoveryIsManual {
            GeometryReader { geometry in
                // This overlay shares the terminal's keyboard-ignoring host,
                // but does not make the terminal's bottom safe-area escape.
                let _ = EffectManager.shared.keyboardStateVersion
                let bottomClearance = bottomClearanceProvider(geometry, focusedTerminal)
                SessionPickerOverlay(
                    sessions: sessions,
                    sessionTypes: focusedTerminal.state.discoveredSessionTypes,
                    selectedIndex: focusedTerminal.state.sessionSelectionIndex,
                    // The user invoking the command IS the intent, so skip the
                    // "you've already typed" confirmation on a manual run.
                    hasUserTyped: focusedTerminal.state.hasUserTyped && !focusedTerminal.state.sessionDiscoveryIsManual,
                    placeholder: focusedTerminal.state.sessionDiscoveryPlaceholder,
                    bottomClearance: bottomClearance,
                    tmuxAttachMode: Binding(
                        get: { focusedTerminal.state.tmuxDiscoveryAttachMode },
                        set: { newValue in
                            let resolvedValue = focusedTerminal.allowsTmuxControlDiscoveryAttach
                                ? newValue
                                : .regular
                            focusedTerminal.state.tmuxDiscoveryAttachMode = resolvedValue
                            if focusedTerminal.allowsTmuxControlDiscoveryAttach {
                                TmuxAutoMode.persistedDiscoveryAttachMode = resolvedValue
                            }
                        }
                    ),
                    allowsTmuxControlAttach: focusedTerminal.allowsTmuxControlDiscoveryAttach,
                    herdrAttachMode: Binding(
                        get: { focusedTerminal.state.herdrDiscoveryAttachMode },
                        set: { newValue in
                            let resolvedValue = focusedTerminal.allowsHerdrControlDiscoveryAttach
                                ? newValue
                                : .regular
                            focusedTerminal.state.herdrDiscoveryAttachMode = resolvedValue
                            if focusedTerminal.allowsHerdrControlDiscoveryAttach {
                                HerdrAutoMode.persistedDiscoveryAttachMode = resolvedValue
                            }
                        }
                    ),
                    allowsHerdrControlAttach: focusedTerminal.allowsHerdrControlDiscoveryAttach,
                    onSelect: { session in
                        focusedTerminal.attachToSession(session)
                    },
                    onChangeSelection: { index in
                        focusedTerminal.state.sessionSelectionIndex = index
                    },
                    onDismiss: {
                        focusedTerminal.dismissSessionDiscovery()
                        focusedTerminal.becomeFirstResponder()
                    }
                )
            }
        }
    }
}

/// Fast restores leave only the themed backdrop. A longer wait identifies
/// the destination and then offers recovery without flashing destructive
/// controls under a finger as the window opens. While the restore animation
/// plays, the card comes in with it and sits below, without a spinner.
struct RestoreStatus<Actions: View>: View {
    let title: String?
    let message: LocalizedStringKey
    var isAnimated = false
    @ViewBuilder let actions: () -> Actions
    @Setting(Settings.SessionRestore.animation) private var animates
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var showActions = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if isAnimated {
                // Clear of the icon at the top of its bounce.
                ForEach(0..<4, id: \.self) { _ in Spacer(minLength: 0) }
            }
            if visible || isAnimated {
                VStack(spacing: 14) {
                    HStack(spacing: 12) {
                        if !isAnimated {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            if let title, !title.isEmpty {
                                Text(verbatim: title)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Text(message)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    if showActions { actions() }
                }
                .padding(16)
                .bannerBackground()
                .frame(maxWidth: 420)
                .padding(.horizontal, 12)
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                // The animation brings the card in; this is for when it can't play.
                let lead = animates && !reduceMotion ? 600 : 300
                try await Task.sleep(for: .milliseconds(lead))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { visible = true }
                try await Task.sleep(for: .milliseconds(1500 - lead))
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { showActions = true }
            } catch { return }
        }
    }
}
