//
//  MainView+Presentation.swift
//  rootshell
//
//  Scene/sheet modifier pipeline and sheet-presentation predicates for MainView.
//  Extracted from MainView.swift for build parallelization.
//

import SwiftUI
import Combine
import GhosttyKit
import os
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

extension MainView {

    // MARK: - Sheet Presentation Predicates

    private var pendingClosePaneExists: Bool {
        // Avoid observing every tab's split tree during ordinary rendering.
        // Topology changes matter here only while a confirmation is pending.
        guard pendingClosePaneID != nil else { return false }
        return PaneCloseConfirmationPolicy.targetExists(
            pendingID: pendingClosePaneID,
            livePaneIDs: terminals.flatMap { $0.splitTree.map(\.uuid) }
        )
    }

    private var pendingTabCloseExists: Bool {
        guard let id = pendingTabClose?.tabID else { return false }
        return terminals.contains { $0.id == id }
    }

    /// Which multiplexer the pending "Ask Each Time" tab belongs to, and
    /// whether it offers Hide Tab. (id=tmux-tab-close-action)
    private var pendingMuxCloseKind: MultiplexerCloseTabDialogModifier.Kind {
        guard let id = pendingMuxCloseTabID,
              let tab = terminals.first(where: { $0.id == id }) else { return .tmux(canHide: true) }
        if tab.isHerdrWindow { return .herdr }
        if tab.isRexWindow { return .rex(RexController.controller(forTab: tab)?.serverKind ?? .rex) }
        // Hiding an already-hidden tab is a no-op, and performTmuxClose(.hideTab)
        // would fall back to kill-window, turning a non-destructive choice destructive.
        return .tmux(canHide: !tab.isHiddenTmuxWindow)
    }

    private var voiceAgentPresentationDetents: Set<PresentationDetent> {
        UIDevice.current.userInterfaceIdiom == .phone ? [.large] : [.medium, .large]
    }

    /// Returns true if any sheet or overlay is currently presented
    /// Used to prevent focus restoration from showing keyboard over sheets
    var isAnySheetPresented: Bool {
        // The docked sidebar does NOT cover the terminal or own the
        // keyboard (the user types in the terminal beside it), so it must
        // not count as a presented sheet — otherwise the overlay-owns-
        // keyboard gate would refuse the terminal first responder.
        (showingTabSwitcher && !tabSidebarIsDocked) || isSheetPresentedBesidesFloatingTabSidebar
    }

    /// `isAnySheetPresented` without the floating tab sidebar, for things
    /// that work alongside it (its own rows' hover previews).
    var isSheetPresentedBesidesFloatingTabSidebar: Bool {
        let baseFlags = showSettings ||
            showToolbarSettings ||
            showConnectionSidebar ||
            showPasswordPromptSheet ||
            showKeyboardInteractivePrompt ||
            !askpassQueue.isEmpty ||
            showKeyResolutionSheet ||
            showYubiKeyPINPrompt ||
            showThemePickerOverlay ||
            showQuickSettingsOverlay ||
            showKeyboardChooser ||
            showOpenInFolderOverlay ||
            fileManagerOwnsKeyboard ||
            httpCaptureHoldsKeyboard ||
            agentInboxOwnsKeyboard ||
            gitDiffOwnsKeyboard ||
            // The iPhone presentation is a sheet that owns the keyboard. On
            // regular width the clipboard manager is a passthrough glass HUD (like
            // the Find HUD, which is intentionally absent here) and must NOT count
            // — the terminal would surrender first responder with nothing to take
            // it, i.e. steal focus. The exception is keyboard mode, where the
            // HUD's search field is guaranteed to take focus (the toggle cycle
            // refuses keyboard mode while the disabled/locked pane is showing).
            (showClipboardManager &&
                (UIDevice.current.userInterfaceIdiom == .phone || clipboardManagerKeyboardMode)) ||
            connectionInfoToShow != nil || displayPickerPane != nil ||
            tmuxDashboardRequest != nil ||
            herdrDashboardRequest != nil ||
            pendingNewTabRequest != nil ||
            unavailableNewTabRequest != nil ||
            trzszTransferOriginRequest != nil ||
            trzszTransferIncomingOffer != nil
        #if !CHINA_BUILD
        return baseFlags || showAIAgentOverlay
        #else
        return baseFlags
        #endif
    }

    // MARK: - View Modifiers

    // Stored once so body evaluations don't tear down and resubscribe (see NotificationHandlersModifier).
    #if os(visionOS)
    private static let toggleKeyboardToolbarPublisher = NotificationCenter.default.publisher(for: .toggleKeyboardToolbar)
    #endif
    private static let trzszTransferOfferPublisher = NotificationCenter.default.publisher(for: .trzszTransferOfferReceived)
    private static let trzszTransferLeafShouldRemovePublisher = NotificationCenter.default.publisher(for: .trzszTransferLeafShouldRemove)

    @ViewBuilder
    func applySceneModifiers<V: View>(_ view: V) -> some View {
#if targetEnvironment(macCatalyst)
        // hideWindowTitleBar also forces the top safe area ignored: with the
        // titlebar merely hidden (not removed) the OS may still report a top
        // inset, which would push content down and expose the window backdrop.
        view
            .modifier(TitlebarTabsModifier(isEnabled: usesTitlebarTabs || hideWindowTitleBar, fullScreenEnabled: false))
            .background(windowId == "visor" ? nil : CurrentWindowTitleAccessor(tabsModel: tabsModel))
#elseif !os(visionOS)
        view
            .modifier(TitlebarTabsModifier(isEnabled: usesTitlebarTabs, fullScreenEnabled: fullScreenModeEnabled))
            .background(windowId == "visor" ? nil : CurrentWindowTitleAccessor(tabsModel: tabsModel))
#else
        view
            .modifier(TitlebarTabsModifier(isEnabled: usesTitlebarTabs, fullScreenEnabled: false))
            .ornament(
                visibility: showKeyboardToolbar ? .visible : .hidden,
                attachmentAnchor: .scene(.bottom),
                contentAlignment: .center
            ) {
                KeyboardToolbarOrnament(
                    focusedTerminal: terminals.indices.contains(selectedTabIndex)
                        ? terminals[selectedTabIndex].focusedTerminal : nil,
                    focusedPane: terminals.indices.contains(selectedTabIndex)
                        ? terminals[selectedTabIndex].focusedPane : nil,
                    isVisible: $showKeyboardToolbar
                )
            }
            .onReceive(Self.toggleKeyboardToolbarPublisher) { _ in
                showKeyboardToolbar.toggle()
            }
#endif
    }

    // Note: `allTabTitles` / `allTabRoamProtocols` moved into `TabBar`
    // (Views/TabBar.swift) so per-tab title and roam-protocol mutations
    // do not invalidate `MainView.body`.

    private func applyHerdrDashboard<V: View>(_ view: V) -> some View {
        view.sheet(item: $herdrDashboardRequest) { request in
            HerdrWorkspaceSheet(request: request)
        }
    }

    private func applyAskpassSheet<V: View>(_ view: V, sheetTheme: ResolvedSheetTheme) -> some View {
        view.sheet(item: presentedAskpassRequest) { request in
            RemoteAskpassPromptView(
                request: request,
                isPending: { askpassQueue.first?.id == request.id },
                onSubmit: { value in respondToAskpass(id: request.id, value: value) },
                onCancel: { respondToAskpass(id: request.id, value: nil) }
            )
            // Explicit Send/Cancel so the remote helper always gets an answer.
            .interactiveDismissDisabled()
            .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            .id(request.id)
        }
    }

    @ViewBuilder
    func applySheetModifiers<V: View>(_ view: V, sheetTheme: ResolvedSheetTheme) -> some View {
        let sheetHost = applyAskpassSheet(applyHerdrDashboard(view), sheetTheme: sheetTheme)
        sheetHost
            .modifier(SettingsSheetModifier(
                showSettings: $showSettings,
                settingsDestination: settingsDestination,
                onDismiss: {
                    settingsDestination = nil
                    // onDismiss runs inside SwiftUI's presentation-state write; resigning
                    // first responder there re-enters SheetBridge and traps.
                    DispatchQueue.main.async {
                        flushPendingHTTPCaptureOpen()
                        flushPendingTransferOffer()
                    }
                },
                openHTTPCapture: settingsOpenHTTPCapture,
                themeColors: sheetTheme.themeColors,
                accentColor: sheetTheme.accentColor,
                colorScheme: sheetTheme.colorScheme
            ))
            .modifier(TabSidebarModifier(
                // The floating overlay is mounted only in floating mode; the
                // instant the user pins, `tabSidebarIsDocked` flips true and the
                // overlay animates out (the docked column takes over). Dismissing
                // the overlay (backdrop/✕) clears `showingTabSwitcher`.
                showSidebar: Binding(
                    get: { showingTabSwitcher && !tabSidebarIsDocked },
                    set: { newValue in if !newValue { showingTabSwitcher = false } }
                ),
                leavesSideRailLive: showsDuoSideRail,
                themeColors: sheetTheme.themeColors,
                accentColor: sheetTheme.accentColor,
                colorScheme: sheetTheme.colorScheme,
                // The floating sidebar is re-hosted in a window-level
                // UIHostingController (SidePanelOverlay), which does not inherit
                // MainView's environment. Without this injection, the tmux
                // session dashboard sheet presented from the sidebar crashes in
                // TmuxPreviewContainer's @EnvironmentObject read.
                sidebarContent: { verticalTabSidebarContent(sheetTheme: sheetTheme, isDocked: false).environmentObject(ghosttyApp) }
            ))
            .sheet(isPresented: $showToolbarSettings) {
                ToolbarSettingsSheet(context: toolbarSettingsContext, surface: toolbarSettingsSurface)
                .presentationDragIndicator(.visible)
                .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            // Clipboard manager: compact-width presentation (iPhone). Regular
            // width mounts the draggable glass HUD in floatingHUDOverlays() instead.
            .sheet(isPresented: Binding(
                get: { showClipboardManager && UIDevice.current.userInterfaceIdiom == .phone },
                set: { if !$0 { showClipboardManager = false } }
            )) {
                ClipboardManagerOverlay(
                    style: .sheet,
                    isPresented: $showClipboardManager,
                    keyboardMode: .constant(false),
                    pasteHandler: { text in pasteFromClipboardManager(text) }
                )
                .presentationDetents([.medium, .large])
                .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            // File manager: iPhone presentation. Larger screens use the sidebar or HUD.
            .modifier(fileManagerPhoneSheetModifier(sheetTheme: sheetTheme))
            #if !CHINA_BUILD
            .modifier(httpCapturePhoneSheetModifier(sheetTheme: sheetTheme))
            #endif
            .modifier(agentInboxPhoneSheetModifier(sheetTheme: sheetTheme))
            .modifier(gitDiffPhoneSheetModifier(sheetTheme: sheetTheme))
            .modifier(ThemePickerSheetModifier(
                isPresented: Binding(
                    get: { showThemePickerOverlay && themePickerUsesSheet },
                    set: { if !$0 { showThemePickerOverlay = false } }
                ),
                windowId: windowId,
                currentTabId: terminals.indices.contains(selectedTabIndex) ? terminals[selectedTabIndex].id : nil,
                sheetTheme: sheetTheme,
                onThemeSelected: handleThemePickerSelection
            ))
            .sheet(item: $displayPickerPane) { pane in
                VNCDisplayPicker(pane: pane)
                    .presentationDetents([.medium, .large])
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            .sheet(item: $connectionInfoToShow) { info in
                ConnectionInfoSheet(info: info)
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            // Keep the dialog's view builder outside this large modifier chain.
            .modifier(CloseConfirmationDialogModifier(
                title: pendingClosePaneCompanionIDs.isEmpty ? "Close Pane?" : "Close Panes?",
                confirmTitle: pendingClosePaneCompanionIDs.isEmpty ? "Close Pane" : "Close Panes",
                message: pendingClosePaneCompanionIDs.isEmpty
                    ? "Closing this pane will end its current session."
                    : "Closing these panes will end their current sessions.",
                targetExists: pendingClosePaneExists,
                dismiss: {
                    pendingClosePaneID = nil
                    pendingClosePaneCompanionIDs = []
                },
                confirm: { confirmPendingPaneClose() }
            ))
            .modifier(CloseConfirmationDialogModifier(
                title: "Close Tab?",
                confirmTitle: "Close Tab",
                message: "Closing this tab will end its session.",
                targetExists: pendingTabCloseExists,
                dismiss: { pendingTabClose = nil },
                confirm: { confirmPendingTabClose() }
            ))
            // Kept as a modifier: inlining another dialog here pushes this
            // chain past the type-checker's budget. (id=tmux-tab-close-action)
            .modifier(MultiplexerCloseTabDialogModifier(
                pendingTabID: $pendingMuxCloseTabID,
                kind: pendingMuxCloseKind,
                run: { action in runPendingMuxClose(action) }
            ))
            .confirmationDialog(
                "New Tab",
                isPresented: Binding(
                    get: { pendingNewTabRequest != nil },
                    set: { if !$0 { pendingNewTabRequest = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingNewTabRequest
            ) { request in
                Button("Local Shell") {
                    pendingNewTabRequest = nil
                    createLocalShellTab(for: request)
                }
                .keyboardShortcut(.defaultAction)
                if let title = request.duplicateTitle {
                    Button(title) {
                        pendingNewTabRequest = nil
                        runNewTabDuplicate(request)
                    }
                }
                Button("Open Connections") {
                    pendingNewTabRequest = nil
                    addNewTab()
                }
                Button("Cancel", role: .cancel) { pendingNewTabRequest = nil }
                    .keyboardShortcut(.cancelAction)
            } message: { _ in
                Text("Choose what to open in a new tab.")
            }
            .alert(
                "Session Unavailable",
                isPresented: Binding(
                    get: { unavailableNewTabRequest != nil },
                    set: { if !$0 { unavailableNewTabRequest = nil } }
                ),
                presenting: unavailableNewTabRequest
            ) { request in
                Button("Local Shell") {
                    unavailableNewTabRequest = nil
                    createLocalShellTab(for: request)
                }
                Button("Open Connections") {
                    unavailableNewTabRequest = nil
                    addNewTab()
                }
                Button("Cancel", role: .cancel) { unavailableNewTabRequest = nil }
            } message: { _ in
                Text("The original tmux session is no longer available. Open a local shell or choose another connection.")
            }
            .sheet(item: $tmuxDashboardRequest) { request in
                TmuxSessionDashboardView(controller: request.controller)
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            .sheet(item: $trzszTransferOriginRequest) { request in
                TrzszTransferOriginSheet(
                    originator: request.originator,
                    displayName: request.displayName,
                    onDismiss: { trzszTransferOriginRequest = nil }
                )
                .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            .sheet(item: $trzszTransferIncomingOffer) { offer in
                TrzszTransferReceiveSheet(
                    offer: offer,
                    onAcceptedTab: { ticketID, displayName, host in
                        createTrzszTransferReceivedTab(
                            ticketID: ticketID,
                            displayName: displayName,
                            host: host
                        )
                    },
                    onDismiss: { trzszTransferIncomingOffer = nil }
                )
                .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
            }
            .onReceive(Self.trzszTransferOfferPublisher) { _ in
                consumePendingTransferOffer()
            }
            .onReceive(Self.trzszTransferLeafShouldRemovePublisher) { note in
                guard let info = note.userInfo,
                      let tabId = info["tabId"] as? UUID,
                      let leafId = info["leafId"] as? UUID else { return }
                handleTrzszTransferLeafRemoval(tabId: tabId, leafId: leafId)
            }
            // The island's deep link can land before this window exists.
            .onChange(of: AgentInboxRouter.shared.pendingOpen, initial: true) { _, pending in
                if pending { consumePendingAgentInboxOpen() }
            }
            .modifier(ConnectionSidebarModifier(
                showSidebar: $showConnectionSidebar,
                contentID: AnyHashable(connectionSidebarInitialTab),
                preventDismissal: terminals.isEmpty,
                themeColors: sheetTheme.themeColors,
                accentColor: sheetTheme.accentColor,
                colorScheme: sheetTheme.colorScheme,
                // onDismiss runs inside SwiftUI's presentation-state write; resigning
                // first responder there re-enters SheetBridge and traps.
                onSheetDismiss: {
                    DispatchQueue.main.async {
                        flushPendingFileManagerOpen()
                        flushPendingTransferOffer()
                    }
                },
                phoneContent: { connectionSheetContentForPhone.environment(\.connectionPaneOptions, connectionPaneOptions) },
                // Same SidePanelOverlay re-hosting as the tab sidebar above:
                // inject so @EnvironmentObject reads under this overlay can
                // never hit the missing-object trap. (The phone path is an
                // in-hierarchy sheet and inherits naturally.)
                sidebarContent: {
                    connectionSheetContent.environmentObject(ghosttyApp)
                        .environment(\.connectionPaneOptions, connectionPaneOptions)
                }
            ))
            .sheet(isPresented: $showPasswordPromptSheet) {
                if let profile = passwordPromptProfile {
                    PasswordPromptSheet(
                        host: profile.sshConfig.host,
                        port: profile.sshConfig.port,
                        username: profile.sshConfig.username,
                        onSubmit: { password, shouldSave in
                            handlePasswordSubmit(profile: profile, password: password, shouldSave: shouldSave)
                        },
                        onCancel: {
                            showPasswordPromptSheet = false
                            passwordPromptProfile = nil
                            passwordPromptRouteKey = nil
                        }
                    )
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
                }
            }
            .sheet(isPresented: $showKeyboardInteractivePrompt) {
                if let entry = keyboardInteractiveQueue.first {
                    KeyboardInteractivePromptView(
                        challenge: entry.challenge,
                        sessionLabel: entry.sessionLabel,
                        onSubmit: { responses in
                            respondToKeyboardInteractive(id: entry.id, responses: responses)
                        },
                        onCancel: {
                            respondToKeyboardInteractive(id: entry.id, responses: nil)
                        },
                        authBannerStates: entry.authBannerStates
                    )
                    // Force an explicit Submit/Cancel: a swipe-dismiss must still
                    // resume the continuation, so treat interactive dismissal as
                    // cancel via the same handler.
                    .interactiveDismissDisabled()
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
                    .id(entry.id)
                }
            }
            #if !CHINA_BUILD
            .modifier(AIAgentSheetModifier(
                showOverlay: $showAIAgentOverlay,
                session: currentAIAgentSession(),
                tabID: terminals.indices.contains(selectedTabIndex) ? terminals[selectedTabIndex].id : UUID()
            ))
            .overlay(alignment: .topTrailing) {
                if let voiceSession = currentVoiceAgentSession(), voiceSession.state.isActive {
                    VoiceAgentPillView(
                        session: voiceSession,
                        onTap: {
                            resignFirstResponderForSheetPresentation()
                            showVoiceAgentExpanded = true
                        },
                        onClose: {
                            voiceSession.stop()
                            if terminals.indices.contains(selectedTabIndex) {
                                voiceAgentSessions.removeValue(forKey: terminals[selectedTabIndex].id)
                            }
                        }
                    )
                    .padding(.top, 8)
                    .padding(.trailing, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .sheet(isPresented: $showVoiceAgentExpanded) {
                if let voiceSession = currentVoiceAgentSession() {
                    VoiceAgentExpandedView(
                        session: voiceSession,
                        onCollapse: { showVoiceAgentExpanded = false },
                        onEnd: {
                            voiceSession.stop()
                            showVoiceAgentExpanded = false
                            if terminals.indices.contains(selectedTabIndex) {
                                voiceAgentSessions.removeValue(forKey: terminals[selectedTabIndex].id)
                            }
                        }
                    )
                    .presentationDetents(voiceAgentPresentationDetents)
                    .presentationDragIndicator(.visible)
                }
            }
            .onChange(of: currentVoiceAgentSession()?.pendingApproval?.id) { _, newValue in
                guard newValue != nil else { return }
                resignFirstResponderForSheetPresentation()
                showVoiceAgentExpanded = true
            }
            #endif
            .sheet(isPresented: $showKeyResolutionSheet) {
                if let config = keyResolutionConfig {
                    KeyResolutionSheet(
                        unresolvedKeys: keyResolutionUnresolvedKeys,
                        config: config,
                        profileID: keyResolutionProfileID,
                        connectionIdentity: keyResolutionConnectionIdentity,
                        onResolved: { resolvedConfig in
                            showKeyResolutionSheet = false
                            connectWithConfig(resolvedConfig, connectionProtocol: keyResolutionProtocol, splitOption: keyResolutionSplitOption, trzszTransportMode: keyResolutionTransportMode, trzszMTU: keyResolutionTrzszMTU, trzszPortMin: keyResolutionTrzszPortMin, trzszPortMax: keyResolutionTrzszPortMax, trzszServerPath: keyResolutionTrzszServerPath, sourceProfileID: keyResolutionProfileID)
                        },
                        onCancel: {
                            showKeyResolutionSheet = false
                        }
                    )
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
                }
            }
            .sheet(isPresented: $showYubiKeyPINPrompt) {
                if let request = yubiKeyConnectionManager.pendingPINRequest(for: windowSceneSessionID) {
                    // Completions carry the displayed request's ID and the view is keyed
                    // by it, so a sheet left over from a withdrawn request can neither
                    // answer nor hide the prompt of the request that replaced it.
                    YubiKeyPINPromptView(request: request) { pin in
                        yubiKeyConnectionManager.completePINRequest(id: request.id, with: pin)
                    } onCancel: {
                        yubiKeyConnectionManager.completePINRequest(id: request.id, with: nil)
                    }
                    .id(request.id)
                    .themedSheet(themeColors: sheetTheme.themeColors, accentColor: sheetTheme.accentColor, colorScheme: sheetTheme.colorScheme)
                }
            }
            .onChange(of: yubiKeyConnectionManager.pendingPINRequest(for: windowSceneSessionID)) { _, newValue in
                showYubiKeyPINPrompt = newValue != nil
            }
    }

    @ViewBuilder
    func applyOverlayChangeHandlers<V: View>(_ view: V) -> some View {
        view
            #if !CHINA_BUILD
            .onChange(of: showAIAgentOverlay) { _, newValue in
                handleAIAgentOverlayChange(newValue)
            }
            .onChange(of: aiAgentSidebarVisibleTabs) { oldValue, newValue in
                handleAIAgentSidebarVisibilityChange(oldValue: oldValue, newValue: newValue)
            }
            .onChange(of: isPhone) { _, compact in
                if compact { moveAIAgentSidebarsOffCompactLayout() }
            }
            #endif
            .onChange(of: isPhone) { _, compact in
                agentInboxLayoutDidChange(compact: compact)
            }
            .onChange(of: showSettings) { _, presented in
                if presented { showQuickSettingsOverlay = false; showOpenInFolderOverlay = false; showIPLookup = false }
            }
            .onChange(of: showClipboardManager) { _, presented in
                if presented { showQuickSettingsOverlay = false; showOpenInFolderOverlay = false; showIPLookup = false }
            }
            .onChange(of: showConnectionSidebar) { _, presented in
                if presented { showQuickSettingsOverlay = false; showOpenInFolderOverlay = false; showIPLookup = false }
            }
            .onChange(of: showIPLookup) { _, presented in
                guard !presented else { return }
                ipLookupModel?.end()
                ipLookupModel = nil
                // Passthrough HUD: hand the keyboard back if its field took it.
                restoreFirstResponderAfterHUDDismissal()
            }
            #if canImport(FluidAudio) && !CHINA_BUILD
            .onChange(of: showDictationHUD) { _, presented in
                guard !presented else { return }
                DictationController.shared.stop(ownedBy: DictationController.hudOwner)
                restoreFirstResponderAfterHUDDismissal()
            }
            #endif
            .onChange(of: showQuickSettingsOverlay) { _, presented in
                setOverlayOwnsKeyboardForAllTerminals(isAnySheetPresented)
                if !presented { restoreFirstResponderAfterSheetDismissal() }
            }
            .onChange(of: showOpenInFolderOverlay) { _, presented in
                setOverlayOwnsKeyboardForAllTerminals(isAnySheetPresented)
                if !presented {
                    openInFolderModel?.end()
                    openInFolderModel = nil
                    openInFolderShortcut = nil
                    restoreFirstResponderAfterSheetDismissal()
                }
            }
            .onChange(of: showThemePickerOverlay) { _, newValue in
                if !newValue { themePickerUsesSheet = false }
                handleThemePickerOverlayChange(newValue)
            }
            .onChange(of: showingTabSwitcher) { _, newValue in
                NotificationCenter.default.post(
                    name: .tabSwitcherVisibilityChanged,
                    object: nil,
                    userInfo: ["visible": newValue]
                )
            }
    }

}

/// "Ask Each Time" close of a tmux or herdr control-mode tab: close on the
/// host, detach, detach and close the gateway, or (tmux) hide.
/// (id=tmux-tab-close-action)
private struct MultiplexerCloseTabDialogModifier: ViewModifier {
    enum Kind: Equatable {
        case tmux(canHide: Bool)
        case herdr
        case rex(RexServerKind)
    }

    private var title: LocalizedStringKey {
        switch kind {
        case .tmux: return "Close tmux Tab"
        case .herdr: return "Close herdr Tab"
        case .rex(let server): return "Close \(server.name) Window"
        }
    }

    @Binding var pendingTabID: UUID?
    let kind: Kind
    let run: (MultiplexerTabCloseAction) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(
                get: { pendingTabID != nil },
                set: { if !$0 { pendingTabID = nil } }
            ),
            titleVisibility: .visible
        ) {
            switch kind {
            case .tmux(let canHide):
                Button("Close tmux Window") { run(.closeWindow) }
                    .keyboardShortcut(.defaultAction)
                Button("Detach Session") { run(.detachSession) }
                Button("Detach Session & Close Gateway") { run(.detachSessionAndCloseGateway) }
                if canHide {
                    Button("Hide Tab") { run(.hideTab) }
                }
            case .herdr:
                Button("Close herdr Tab") { run(.closeWindow) }
                    .keyboardShortcut(.defaultAction)
                Button("Detach from herdr") { run(.detachSession) }
                Button("Detach & Close Gateway") { run(.detachSessionAndCloseGateway) }
            case .rex(let server):
                Button("Close \(server.name) Window") { run(.closeWindow) }
                    .keyboardShortcut(.defaultAction)
                Button("Detach Session") { run(.detachSession) }
                Button("Disconnect from \(server.name)") { run(.detachSessionAndCloseGateway) }
            }
            Button("Cancel", role: .cancel) { pendingTabID = nil }
                .keyboardShortcut(.cancelAction)
        } message: {
            switch kind {
            case .tmux:
                Text("Choose what to do with this tmux control-mode tab.")
            case .herdr:
                Text("Closing removes the tab from the herdr session on the host. Detaching leaves the session running and returns the gateway tab to its shell.")
            case .rex:
                Text("Closing ends this window on the server. Detaching leaves the session running. Open it again from the server status tab.")
            }
        }
    }
}

/// Optional confirmation for a user-requested pane or tab close.
private struct CloseConfirmationDialogModifier: ViewModifier {
    let title: LocalizedStringKey
    let confirmTitle: LocalizedStringKey
    let message: LocalizedStringKey
    let targetExists: Bool
    let dismiss: () -> Void
    let confirm: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(
                get: { targetExists },
                set: { if !$0 { dismiss() } }
            ),
            titleVisibility: .visible
        ) {
            Button(confirmTitle, role: .destructive, action: confirm)
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel, action: dismiss)
                .keyboardShortcut(.cancelAction)
        } message: {
            Text(message)
        }
        .onChange(of: targetExists) { _, exists in
            // Server reconciliation and tab removal bypass closeSplit.
            // Observe the live tree so those paths dismiss the dialog too.
            if !exists { dismiss() }
        }
    }
}

/// Sheet fallback for the theme picker when the HUD area is too short to fit
/// even the ultra-compact header plus one selectable row (e.g. Duo tabletop + bottom tabs).
private struct ThemePickerSheetModifier: ViewModifier {
    @Binding var isPresented: Bool
    let windowId: String
    let currentTabId: UUID?
    let sheetTheme: ResolvedSheetTheme
    let onThemeSelected: (String, ThemePickerOverlay.ThemePickerScope) -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            ThemePickerOverlay(
                style: .sheet,
                isPresented: $isPresented,
                windowId: windowId,
                currentTabId: currentTabId,
                onThemeSelected: onThemeSelected
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .themedSheet(
                themeColors: sheetTheme.themeColors,
                accentColor: sheetTheme.accentColor,
                colorScheme: sheetTheme.colorScheme
            )
        }
    }
}
