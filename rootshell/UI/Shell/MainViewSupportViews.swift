//
//  MainViewSupportViews.swift
//  rootshell
//
//  Standalone helper views and modifiers used by MainView's body and
//  modifier pipeline, extracted for build parallelization.
//

import SwiftUI
import Combine
import GhosttyKit
import os
import UniformTypeIdentifiers

#if canImport(UIKit)
import UIKit
#endif

// ConnectionSheetModifier has been replaced by ConnectionSidebarModifier
// (see ConnectionSidebarModifier.swift)

// MARK: - AI Agent Sheet Modifier

#if !CHINA_BUILD
/// Presents AI Agent overlay as sheet on iPhone only.
/// On iPad/Catalyst/visionOS, this is a no-op as the AI Agent is embedded in tab content.
struct AIAgentSheetModifier: ViewModifier {
    @Binding var showOverlay: Bool
    let session: AIAgentSession?
    let tabID: UUID

    private var isPhone: Bool {
#if os(visionOS)
        return false
#else
        return UIDevice.current.userInterfaceIdiom == .phone
#endif
    }

    func body(content: Content) -> some View {
        if isPhone {
            content
                .sheet(isPresented: $showOverlay) {
                    if let session = session {
                        AIAgentOverlayView(isPresented: $showOverlay, session: session, tabID: tabID)
                            .presentationDetents([.large])
                            .presentationDragIndicator(.visible)
                    }
                }
        } else {
            // iPad/Catalyst/visionOS: no-op, AI Agent is embedded in tab content
            content
        }
    }
}
#endif

// MARK: - Health Popover Overlay

/// Hovered-tab health tooltip. Receives the hovered `TabModel` reference
/// (class, structural under Observation) and reads `tab.connectionHealth`
/// inside its own body. With the previous body-scope inline form, MainView
/// read `tab.connectionHealth` directly which registered per-tab health
/// observation on MainView.body — keepalive ping bursts during network
/// instability would then re-invalidate the whole MainView graph just to
/// re-evaluate whether to show the popover.
struct HealthPopoverOverlay: View {
    let hover: TabHoverController
    let tabsModel: TabsModel
    let tabFrames: TabFramesStore
    let geometryWidth: CGFloat
    let enabled: Bool
    /// The hover preview card takes the same spot; the tooltip yields to it.
    /// Read here, not in MainView.body, so the card's show/hide invalidates
    /// only this overlay.
    let previews: TabHoverPreviewController

    var body: some View {
        let hoveredTabId = hover.hoveredTabId
        // Persistent container so the popover's insertion and removal animate.
        // Fixed full size keeps `.position` coordinates stable as it empties.
        ZStack {
            popover(hoveredTabId: hoveredTabId)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: hoveredTabId)
    }

    @ViewBuilder
    private func popover(hoveredTabId: UUID?) -> some View {
        if enabled,
           let hoveredTabId,
           let tab = tabsModel.tabs.first(where: { $0.id == hoveredTabId }),
           previews.previewedTabID != tab.id,
           let health = tab.connectionHealth,
           let tabFrame = tabFrames.frames[hoveredTabId] {
            ConnectionHealthPopover(health: health)
                .fixedSize()
                .position(
                    x: min(max(tabFrame.midX, 150), geometryWidth - 150),
                    y: tabFrame.maxY + 120
                )
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))
                    )
                )
                .zIndex(1000)
        }
    }
}

// MARK: - Session Census Observer

/// Walks every tab's panes here rather than in MainView.body, keeping that
/// census off every MainView body pass.
struct SessionCensusObserver: View {
    let tabsModel: TabsModel
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: WindowSessionCensus.observedCounts(in: tabsModel.tabs)) { _, _ in
                onChange()
            }
    }
}

// MARK: - Current Window Title Accessor

/// Wraps `WindowAccessor` so the selected tab's title is read inside this
/// child view's body, not at MainView body construction time. Without this
/// indirection, MainView reads `terminals[selectedTabIndex].title` itself,
/// which registers per-tab title Observation on `MainView.body` — every
/// reconnect-driven OSC 0/2 title update then invalidates the entire
/// MainView graph and contributes to the 0x8BADF00D scene-update budget
/// pressure documented in the crash IPS files.
struct CurrentWindowTitleAccessor: View {
    let tabsModel: TabsModel

    var body: some View {
        let title: String = {
            let selectedTab = tabsModel.selectedTab ?? tabsModel.tabs.first
            guard let selectedTab else { return "Terminal" }
            return selectedTab.title
        }()
        WindowAccessor(windowTitle: title)
    }
}

// MARK: - Tab Indicator Overlay

/// Overlay shown briefly when switching tabs with the tab bar hidden.
/// Displays the current tab title, optional keyboard shortcut, and position indicator dots.
///
/// Takes the `TabModel` reference rather than a `String tabTitle` so the
/// `tab.title` Observation read happens inside this view's body. With the
/// previous `String`-parameter shape, MainView had to read the title at
/// construction time, which registered per-tab title observation on
/// `MainView.body` and made every reconnect-driven OSC 0/2 title update
/// invalidate the entire MainView graph.
struct TabIndicatorOverlay: View {
    let tab: TabModel?
    let allTabs: [TabModel]
    let currentIndex: Int
    let totalCount: Int
    let keyboardShortcut: String?
    let tmuxBadgePalette: TmuxTabBadgePalette
    /// Appearance of the themed terminal, for panes with no live color.
    let terminalScheme: ColorScheme?
    /// The slim one-row pill for the Duo front display.
    var compact = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var paneBackgroundRevision = 0

    /// The pane showing through the material under the logo, as it draws
    /// now: a program can recolor it (OSC 11) and Tint by Host shifts it.
    /// Falls back to the focused pane until the tab's panes are on screen.
    private func liveTerminalScheme(under logoFrame: CGRect) -> ColorScheme? {
        func coverage(_ terminal: Ghostty.TerminalView) -> CGFloat {
            let shared = terminal.visibleWindowFrame.intersection(logoFrame)
            return shared.width * shared.height
        }
        let covered = tab?.splitTree.terminalLeaves.max { coverage($0) < coverage($1) }
        let terminal = covered.flatMap { coverage($0) > 0 ? $0 : nil }
            ?? (tab?.focusedPane ?? tab?.splitTree.first)?.asTerminal
        return terminal?.paneBackgroundColor
            .map { ColorScheme(lightSurface: EffectiveSurface.resolve(background: Color(uiColor: $0)).isLight) }
    }

    /// The darkened material still reads light over a light terminal in
    /// Light appearance, and dark in every other pairing.
    private func surfaceScheme(under logoFrame: CGRect) -> ColorScheme {
        let terminal = liveTerminalScheme(under: logoFrame) ?? terminalScheme
        return ColorScheme(lightSurface: colorScheme == .light && terminal != .dark)
    }

    var body: some View {
        // A recolored pane re-resolves the logo.
        let _ = paneBackgroundRevision
        Group {
            if compact { pill } else { card }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .terminalPaneBackgroundDidChange) {
                paneBackgroundRevision &+= 1
            }
        }
    }

    private var card: some View {
        VStack(spacing: 12) {
            titleLine(font: .system(size: 16, weight: .semibold), logoSize: 14, shortcut: keyboardShortcut)
            if totalCount > 1 {
                positionDots(size: 6, currentSize: 8, spacing: 6)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.3))
                )
        )
        .shadow(color: .black.opacity(0.3), radius: 20, x: 0, y: 10)
    }

    /// One row: title, then dots while they stay short, else "3/7".
    private var pill: some View {
        HStack(spacing: 8) {
            titleLine(font: .system(size: 13, weight: .semibold), logoSize: 12, shortcut: nil)
            if totalCount > 1 {
                if totalCount <= 5 {
                    positionDots(size: 5, currentSize: 6, spacing: 4)
                } else {
                    Text(verbatim: "\(currentIndex + 1)/\(totalCount)")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundColor(.white.opacity(0.7))
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(Capsule(style: .continuous).fill(Color.black.opacity(0.3)))
        )
        .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
    }

    @ViewBuilder
    private func titleLine(font: Font, logoSize: CGFloat, shortcut: String?) -> some View {
        if let tab {
            TabTitleLine(
                tab: tab,
                allTabs: allTabs,
                tmuxBadgePalette: tmuxBadgePalette,
                keyboardShortcut: shortcut,
                titleFont: font,
                logoSize: logoSize,
                surfaceScheme: { surfaceScheme(under: $0) }
            )
        } else {
            Text("Terminal")
                .font(font)
                .foregroundColor(.white)
                .lineLimit(1)
        }
    }

    private func positionDots(size: CGFloat, currentSize: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(0..<totalCount, id: \.self) { index in
                Circle()
                    .fill(index == currentIndex ? Color.white : Color.white.opacity(0.4))
                    .frame(width: index == currentIndex ? currentSize : size,
                           height: index == currentIndex ? currentSize : size)
                    .animation(.easeInOut(duration: 0.15), value: currentIndex)
            }
        }
    }
}

/// Observe keyboard travel only where padding is applied, keeping the
/// terminal row and the sidebar contents out of per-frame updates.
struct DockedClearance: ViewModifier {
    var clearance: () -> CGFloat = { 0 }

    func body(content: Content) -> some View {
        content.padding(.bottom, clearance())
    }
}

// MARK: - AI Agent Sidebar Container

#if !CHINA_BUILD
/// Sidebar container for AI Agent on iPad/Catalyst/visionOS.
/// Rendered within the tab content area with a draggable resize divider.
/// Only used when presentation mode is .sidebar
struct AIAgentSidebarContainer: View {
    @Binding var isPresented: Bool
    let session: AIAgentSession
    let tabID: UUID
    @Binding var isDragging: Bool
    @Binding var sidebarWidth: CGFloat
    let totalWidth: CGFloat
    var actionsInRail = false
    var bottomClearance: DockedClearance = .init()

    var body: some View {
        AIAgentSidebarView(
            isPresented: $isPresented,
            session: session,
            tabID: tabID,
            isDragging: $isDragging,
            sidebarWidth: $sidebarWidth,
            totalWidth: totalWidth,
            actionsInRail: actionsInRail,
            bottomClearance: bottomClearance
        )
        .transition(.move(edge: .trailing).combined(with: .opacity))
    }
}
#endif

// MARK: - Container Corner Modifier

struct ContainerCornerModifier: ViewModifier {
    func body(content: Content) -> some View {
#if os(visionOS)
        // containerCornerOffset is not available on visionOS
        content
#else
        if #available(iOS 26.0, *) {
            content.containerCornerOffset(.leading, sizeToFit: true)
        } else {
            content
        }
#endif
    }
}

// MARK: - Titlebar Tabs Modifier

struct TitlebarTabsModifier: ViewModifier {
    let isEnabled: Bool
    let fullScreenEnabled: Bool

    func body(content: Content) -> some View {
#if targetEnvironment(macCatalyst)
        if isEnabled {
            content.ignoresSafeArea(.container, edges: .top)
        } else {
            content
        }
#elseif !os(visionOS)
        // Keep the backdrop and terminal hosts mounted across Full Screen
        // toggles. Recreating them can leave the gradient above the terminal.
        content.ignoresSafeArea(.container, edges: fullScreenEnabled ? .top : [])
#else
        content
#endif
    }
}
