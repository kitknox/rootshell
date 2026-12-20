//
//  FloatingPaneHeader.swift
//  rootshell
//
//  A floating card's title bar: its pane's mark and title, then the card's
//  controls. One layout in every tab style and at every size; the tab bar
//  lends it only its colors.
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
    var look = FloatingPaneTheme.fallback
    var isFocused = false
    /// The layer's own name, for when its pane has none.
    var fallbackTitle = ""
    /// The pane's background, which an Integrated card's header shares.
    var surface: Color?
    /// Bumped when a title source that is not observable changes.
    var titleRevision = 0
    /// The server can hide a floating pane: show Minimize.
    var canMinimize = true
    @ObservationIgnored weak var pane: SplitPaneView?
    @ObservationIgnored var paneTitle: (SplitPaneView) -> String? = { _ in nil }
    @ObservationIgnored var onRaise: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onMinimize: () -> Void = {}
    /// The card's menu, from Options and from a long press.
    @ObservationIgnored var menu: () -> [UIMenuElement] = { [] }

    /// What the card is called, as the tab bar would call its pane.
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
    #else
    static let controlWidth: CGFloat = 38
    #endif
    static let titleInset: CGFloat = 14

    /// An Integrated card is one surface, as the selected tab is one with its
    /// pane; the other styles head the card with the strip.
    var sharesSurface: Bool { look.style == .integrated }

    var fill: Color {
        sharesSurface ? surface ?? look.theme.selectedFill(for: .integrated) : look.strip
    }
}

struct FloatingPaneHeaderView: View {
    let model: FloatingPaneHeaderModel

    @Setting(Settings.CodingAgents.attentionBadges) private var agentMarks
    @Setting(Settings.Tabs.programIcons) private var programIcons

    var body: some View {
        let look = model.look
        let theme = look.theme
        let fill = model.fill
        let scheme = ColorScheme(lightSurface: fill.isLight)
        let presentation = model.pane?.presentation
        let ink = ThemeContrast.ink(
            model.isFocused ? theme.titleColor(for: look.style, selected: true) : theme.tabSecondaryText, on: fill)
        let tint = ThemeContrast.ink(ink, on: fill, minimum: 3)
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                if let mark = AgentBrandMark.logoMark(
                    agentID: presentation?.detectedAgentRow?.agentID, presentation: presentation,
                    agentMarks: agentMarks, programIcons: programIcons) {
                    AgentBrandMark(mark: mark, size: 14, tint: ink, surfaceScheme: scheme)
                        .fixedSize()
                }
                if agentMarks, let status = presentation?.attentionStatus {
                    AttentionStatusDotView(status: status, size: 7)
                        .fixedSize()
                }
                Text(model.title)
                    .font(.system(size: TabMetrics.titleFontSize, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, FloatingPaneHeaderModel.titleInset)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: model.onRaise)
            #if targetEnvironment(macCatalyst)
            .catalystCursorRegion(.openHand)
            #endif

            // Minimize and Close are the common ones. The menu sits between
            // them, so a tap that misses either opens it instead of the other.
            if model.canMinimize {
                FloatingPaneHeaderControl(
                    symbol: "minus", label: String(localized: "Minimize", comment: "Floating panes: minimize a floating pane"),
                    tint: tint, action: model.onMinimize)
            }
            FloatingPaneHeaderControl(symbol: "ellipsis", label: String(localized: "Pane Options"), tint: tint, menu: model)
            FloatingPaneHeaderControl(
                symbol: "xmark", size: 12,
                label: String(localized: "Close", comment: "Floating panes: close a floating pane"),
                tint: tint, action: model.onClose)
        }
        .frame(height: FloatingPaneHeaderModel.height)
        .background(model.sharesSurface ? .clear : look.strip)
        .overlay(alignment: .bottom) {
            if !model.sharesSurface {
                IntegratedTabEdgeRuleView(palette: theme.integratedEdgePalette)
            }
        }
        .environment(\.colorScheme, scheme)
    }
}

/// A header button, sized and lit like the tab strip's own. Given a menu, it
/// opens that instead of acting.
private struct FloatingPaneHeaderControl: View {
    let symbol: String
    var size: CGFloat = 13
    let label: String
    let tint: Color
    var menu: FloatingPaneHeaderModel?
    var action: () -> Void = {}

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.14))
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
        .accessibilityLabel(label)
        .accessibilityHidden(menu != nil)
        .overlay {
            if let menu { FloatingPaneMenuTarget(model: menu, label: label) }
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}

/// Takes the taps on the Options button. The menu is built at tap time, so
/// tabs opened or closed since the card was created are reflected.
private struct FloatingPaneMenuTarget: UIViewRepresentable {
    let model: FloatingPaneHeaderModel
    let label: String

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityLabel = label
        button.accessibilityHint = String(localized: "You can also drag the title to another tab.")
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak model] completion in
            completion(model?.menu() ?? [])
        }])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {}
}
