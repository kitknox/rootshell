//
//  FloatingPaneHeader.swift
//  rootshell
//
//  A floating card's header: the card's pane drawn as a tab of the window's
//  own tab style, on the tab strip's color, with the card's controls beside
//  it. The tab is a real `TabButton`, themed the way the tab bar themes its
//  tabs, so the two never drift apart.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UIKit

/// The tab bar's resolved look, handed down to the floating cards.
struct FloatingPaneTheme: Equatable {
    var theme: ResolvedTabBarTheme
    var style: TopTabStyle
    /// The strip behind the tabs, which a card's header continues.
    var strip: Color

    static let fallback = FloatingPaneTheme(
        theme: .fallback, style: .pills, strip: Color(uiColor: .secondarySystemBackground))

    var stripColor: UIColor { UIColor(strip) }
    var keyline: UIColor { UIColor(theme.integratedEdgePalette.keyline(increasedContrast: false)) }
}

private struct FloatingPaneThemeKey: EnvironmentKey {
    static let defaultValue = FloatingPaneTheme.fallback
}

extension EnvironmentValues {
    var floatingPaneTheme: FloatingPaneTheme {
        get { self[FloatingPaneThemeKey.self] }
        set { self[FloatingPaneThemeKey.self] = newValue }
    }
}

/// What one card's header shows. The card sets it; SwiftUI draws it.
@MainActor
@Observable
final class FloatingPaneHeaderModel {
    let id = UUID()
    var look = FloatingPaneTheme.fallback
    var isFocused = false
    var rounded = false
    var cardWidth: CGFloat = 0
    /// The layer's own name, for when its pane has none.
    var fallbackTitle = ""
    /// The pane's background, which a joined Integrated tab fills with.
    var surface: Color?
    /// Bumped when a title source that is not observable changes.
    var titleRevision = 0
    /// The server can hide a floating pane: show Minimize.
    var canMinimize = true
    var canDock = true
    @ObservationIgnored weak var pane: SplitPaneView?
    @ObservationIgnored var paneTitle: (SplitPaneView) -> String? = { _ in nil }
    @ObservationIgnored var onRaise: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onMinimize: () -> Void = {}
    @ObservationIgnored var onDock: () -> Void = {}

    /// What the tab is called, as the tab bar would call the pane.
    var title: String {
        _ = titleRevision
        guard let pane else { return fallbackTitle }
        // Observed, so a program's new title redraws the header.
        _ = pane.presentation.title
        return paneTitle(pane) ?? fallbackTitle
    }

    static let height = TabMetrics.tabBarHeight
    #if targetEnvironment(macCatalyst)
    static let controlWidth: CGFloat = 30
    static let closeGap: CGFloat = 9
    #else
    // Finger-sized, with Close set apart so a stray tap on Minimize or
    // Dock can't close the pane.
    static let controlWidth: CGFloat = 38
    static let closeGap: CGFloat = 13
    #endif
    /// The title's share of a narrow card, kept before Dock, then Minimize,
    /// leave the header for the Options menu (which always offers both).
    static let minimumTitleWidth: CGFloat = 96

    /// An Integrated tab rises from the card with nothing beside it, as the
    /// selected tab rises from its pane; the other styles head a strip.
    var joinsTab: Bool { look.style == .integrated }

    /// Ledger runs its title from the edge; a joined tab's shoulder lands
    /// where the card's top edge turns straight; capsules sit inset.
    var tabInset: CGFloat {
        switch look.style {
        case .ledger: 0
        case .integrated: rounded ? PaneCardStyle.cornerRadius : 0
        case .pills, .trough: 6
        }
    }

    /// The buttons the header has room for. Options and Close always show.
    var shows: (dock: Bool, minimize: Bool) {
        var dock = canDock, minimize = canMinimize
        if titleRoom(dock: dock, minimize: minimize) < Self.minimumTitleWidth { dock = false }
        if titleRoom(dock: dock, minimize: minimize) < Self.minimumTitleWidth { minimize = false }
        return (dock, minimize)
    }

    /// The tab's width. A joined tab carries the controls; otherwise they
    /// end the strip.
    var tabWidth: CGFloat {
        let shown = shows
        let controls = controlsWidth(dock: shown.dock, minimize: shown.minimize)
        let available = cardWidth - tabInset - (joinsTab ? 0 : controls) - 8
        return max(0, min(240 + (joinsTab ? controls : 0), available)).rounded()
    }

    private func controlsWidth(dock: Bool, minimize: Bool) -> CGFloat {
        Self.controlWidth * CGFloat(2 + (dock ? 1 : 0) + (minimize ? 1 : 0)) + Self.closeGap
    }

    /// A joined tab's title also gives up its padding inside the tab.
    private func titleRoom(dock: Bool, minimize: Bool) -> CGFloat {
        let padding: CGFloat = joinsTab ? TabMetrics.horizontalPadding + 24 : TabMetrics.horizontalPadding * 2
        return cardWidth - tabInset - controlsWidth(dock: dock, minimize: minimize) - 8 - padding
    }
}

struct FloatingPaneHeaderView: View {
    let model: FloatingPaneHeaderModel

    @Setting(Settings.CodingAgents.attentionBadges) private var agentMarks
    @Setting(Settings.Tabs.programIcons) private var programIcons
    @Environment(\.avoidsMaterials) private var avoidsMaterials

    var body: some View {
        let look = model.look
        let theme = look.theme
        let style = look.style
        let presentation = model.pane?.presentation
        let width = model.tabWidth
        HStack(spacing: 0) {
            // The card's only tab, so always the selected one, as a lone
            // tab is in the bar; focus shows in its title and indicator.
            TabButton(
                id: model.id,
                title: model.title,
                isSelected: true,
                selectedBackgroundColor: style == .integrated
                    ? model.surface ?? theme.selectedFill(for: style) : theme.selectedFill(for: style),
                unselectedBackgroundColor: theme.inactiveHoverBackground(for: style),
                textColor: model.isFocused ? theme.titleColor(for: style, selected: true) : theme.tabSecondaryText,
                secondaryTextColor: theme.tabSecondaryText,
                isLightTheme: theme.isLight,
                integratedEdgePalette: theme.integratedEdgePalette,
                indicatorColor: model.isFocused
                    ? theme.indicatorColor(for: style) : theme.tabSecondaryText.opacity(0.45),
                namespace: nil,
                onTap: model.onRaise,
                onClose: model.onClose,
                trackFrame: false,
                attentionBadge: agentMarks ? presentation?.attentionStatus : nil,
                logoMark: AgentBrandMark.logoMark(
                    agentID: presentation?.detectedAgentRow?.agentID, presentation: presentation,
                    agentMarks: agentMarks, programIcons: programIcons),
                titleBackground: { hovered in
                    if theme.improveContrast, style == .integrated, let surface = model.surface { return surface }
                    return theme.titleBackground(for: style, selected: true, hovered: hovered, flat: avoidsMaterials)
                },
                logoSurfaceScheme: {
                    theme.contentScheme(selected: true, hovered: $0, style: style, flat: avoidsMaterials, backdrop: $1)
                },
                style: style,
                tabWidth: width,
                accessory: model.joinsTab ? AnyView(controls) : nil,
                // Close ends the card's controls, in every style.
                showsCloseButton: false
            )
            .frame(width: width)
            #if targetEnvironment(macCatalyst)
            .catalystCursorRegion(.openHand)
            #endif
            .background {
                if style == .trough {
                    TroughWellBackground(segmentCount: 1, selectedSegment: 0, segmentWidth: width, theme: theme)
                }
            }
            Spacer(minLength: 0)
            if !model.joinsTab {
                controls
                    .overlay(alignment: .leading) {
                        // The same divider the strip puts before its own buttons.
                        if style.usesStripLayout {
                            Rectangle()
                                .fill(theme.tabText.opacity(theme.isLight ? 0.16 : 0.22))
                                .frame(width: 0.5, height: 18)
                                .allowsHitTesting(false)
                        }
                    }
            }
        }
        .padding(.leading, model.tabInset)
        .frame(height: FloatingPaneHeaderModel.height)
        .background(model.joinsTab ? .clear : look.strip)
        .overlay(alignment: .bottom) {
            if style.usesStripLayout, !model.joinsTab {
                IntegratedTabEdgeRuleView(palette: theme.integratedEdgePalette)
            }
        }
        // The card's rim opens under a joined tab, whose outline carries it on.
        .environment(\.integratedTabJoinsCard, model.joinsTab)
        .environment(\.colorScheme, ColorScheme(lightSurface: theme.isLight))
    }

    /// One group in every style: Options, Minimize, Dock, Close, as a
    /// window's title bar orders them. A narrow card keeps Options and Close.
    private var controls: some View {
        let shown = model.shows
        return HStack(spacing: 0) {
            FloatingPaneOptions(model: model)
                .frame(width: FloatingPaneHeaderModel.controlWidth, height: FloatingPaneHeaderModel.height)
            if shown.minimize {
                control("minus", label: String(localized: "Minimize", comment: "Floating panes: minimize a floating pane"),
                        action: model.onMinimize)
            }
            if shown.dock {
                control("rectangle.split.2x1", label: String(localized: "Dock Pane",
                                                  comment: "Floating panes: put a floating pane back into the layout"),
                        action: model.onDock)
            }
            // Taps here fall through to the header: they raise, never close.
            Rectangle()
                .fill(model.look.theme.tabText.opacity(model.look.theme.isLight ? 0.16 : 0.22))
                .frame(width: 0.5, height: 16)
                .frame(width: FloatingPaneHeaderModel.closeGap)
                .allowsHitTesting(false)
            control("xmark", size: 12, label: String(localized: "Close", comment: "Floating panes: close a floating pane"),
                    action: model.onClose)
        }
    }

    private func control(_ symbol: String, size: CGFloat = 13, label: String,
                         action: @escaping () -> Void) -> some View {
        FloatingPaneHeaderControl(
            symbol: symbol, size: size, label: label,
            tint: model.isFocused ? model.look.theme.tabText : model.look.theme.tabSecondaryText,
            isLightTheme: model.look.theme.isLight, action: action)
    }
}

/// The same ellipsis as a split handle. Build the menu at tap time so tabs
/// opened or closed since the card was created are reflected immediately.
private struct FloatingPaneOptions: UIViewRepresentable {
    let model: FloatingPaneHeaderModel

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "ellipsis", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        button.accessibilityLabel = String(localized: "Pane Options")
        button.accessibilityHint = String(localized: "You can also drag the title to another tab.")
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak model] completion in
            guard let pane = model?.pane else { completion([]); return }
            completion(pane.moveTabMenuElements() + pane.floatingMenuElements())
        }])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        let theme = model.look.theme
        button.tintColor = UIColor(model.isFocused ? theme.tabText : theme.tabSecondaryText)
    }
}

/// A header button, sized and lit like the tab strip's own.
private struct FloatingPaneHeaderControl: View {
    let symbol: String
    let size: CGFloat
    let label: String
    let tint: Color
    let isLightTheme: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(tint.opacity(isLightTheme ? 0.10 : 0.14))
                    .frame(width: 26, height: 26)
                    .opacity(isHovered ? 1 : 0)
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(tint)
            }
            .frame(width: FloatingPaneHeaderModel.controlWidth, height: FloatingPaneHeaderModel.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovered)
        .accessibilityLabel(label)
    }
}
