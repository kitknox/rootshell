//
//  TabComponents.swift
//  rootshell
//
//  Shared tab button and glass effect components used by MainView and AIAgentWindowView
//

import SwiftUI
import UIKit

// MARK: - Tmux Tab Badges

struct TmuxTabBadge: Equatable {
    enum Role: Equatable {
        case gateway
        case window
        case herdrWindow

        var systemImage: String {
            switch self {
            case .gateway: return "star.fill"
            case .window: return "t.square.fill"
            case .herdrWindow: return "h.square.fill"
            }
        }
    }

    let role: Role
    let groupIndex: Int

    /// H/T give way to the agent's logo in the top tab; the gateway star stays.
    var yieldsToAgentLogo: Bool { role != .gateway }

    func color(in palette: TmuxTabBadgePalette) -> Color {
        palette.gatewayColor(at: groupIndex)
    }
}

struct TmuxTabBadgePalette {
    let themeColors: ThemeManager.ThemeInfo.ThemeColors?
    let baseColor: Color?
    let isLight: Bool

    static let fallback = TmuxTabBadgePalette(themeColors: nil, baseColor: nil, isLight: false)

    init(theme: ResolvedTabBarTheme) {
        self.themeColors = theme.themeColors
        self.baseColor = theme.baseColor
        self.isLight = theme.isLight
    }

    @MainActor
    static var currentTheme: TmuxTabBadgePalette {
        guard let themeInfo = ThemeManager.shared.currentThemeInfo else { return .fallback }
        let baseColor = Color(hex: themeInfo.colors.background)
        return TmuxTabBadgePalette(
            themeColors: themeInfo.colors,
            baseColor: baseColor,
            isLight: themeInfo.isLight
        )
    }

    private init(
        themeColors: ThemeManager.ThemeInfo.ThemeColors?,
        baseColor: Color?,
        isLight: Bool
    ) {
        self.themeColors = themeColors
        self.baseColor = baseColor
        self.isLight = isLight
    }

    func gatewayColor(at index: Int) -> Color {
        let background = baseColor ?? Color(uiColor: .systemBackground)
        let themeCandidates = themePaletteCandidates(on: background)

        if !themeCandidates.isEmpty {
            return cycledColor(from: themeCandidates, at: index)
        }

        return fallbackThemeDerivedColor(at: index, on: background)
    }

    private func themePaletteCandidates(on background: Color) -> [Color] {
        guard let themeColors else { return [] }
        return themeColors.palette
            .compactMap(Color.init(hex:))
            .filter { color in
                color.saturation >= 0.18 &&
                !isReservedRoamHue(color.hue)
            }
            .map { adjustedForBadgeContrast($0, on: background) }
            .filter { PaletteManager.shared.improveTextContrast || $0.contrastRatio(against: background) >= 2.0 }
            .deduplicatedByHue()
    }

    private func cycledColor(from colors: [Color], at index: Int) -> Color {
        let color = colors[index % colors.count]
        let cycle = index / colors.count
        guard cycle > 0 else { return color }

        let amount = min(CGFloat(cycle) * 0.10, 0.28)
        return isLight
            ? color.blendedWithBlack(amount)
            : color.blendedWithWhite(amount)
    }

    private func fallbackThemeDerivedColor(at index: Int, on background: Color) -> Color {
        let seedHue = seedHue()
        var hue = (seedHue + (Double(index + 1) * 0.618_033_988_749_895))
            .truncatingRemainder(dividingBy: 1)

        while isReservedRoamHue(CGFloat(hue)) {
            hue = (hue + 0.13).truncatingRemainder(dividingBy: 1)
        }

        let saturation = isLight ? 0.72 : 0.64
        let brightness = isLight ? 0.55 : 0.88
        let color = Color(hue: hue, saturation: saturation, brightness: brightness)
        return adjustedForBadgeContrast(color, on: background)
    }

    private func seedHue() -> Double {
        if let accent = themeColors?.vibrantAccentColor, accent.saturation >= 0.18 {
            return Double(accent.hue)
        }
        if let baseColor, baseColor.saturation >= 0.10 {
            return Double(baseColor.hue)
        }
        return 0
    }

    private func adjustedForBadgeContrast(_ color: Color, on background: Color) -> Color {
        if baseColor != nil && PaletteManager.shared.improveTextContrast {
            return ThemeContrast.ink(color, on: background, minimum: 3)
        }
        guard color.contrastRatio(against: background) < 2.0 else { return color }
        return isLight
            ? color.blendedWithBlack(0.32)
            : color.blendedWithWhite(0.22)
    }

    private func isReservedRoamHue(_ hue: CGFloat) -> Bool {
        // Keep tmux gateway groups away from the blue/teal roam badges.
        (0.42...0.70).contains(hue)
    }
}

@MainActor
enum TmuxTabBadgeResolver {
    static func badge(for tab: TabModel, allTabs: [TabModel]) -> TmuxTabBadge? {
        badge(for: tab, gatewayOwnerIDs: activeGatewayOwnerIDs(in: allTabs))
    }

    /// Resolve the badge against a precomputed ordered gateway owner-ID list.
    /// `groupIndex` is the gateway's position in this list, so the list MUST
    /// reflect live tab order — reordering gateways recolors badges even when a
    /// tab's own index is unchanged. Compute the list ONCE per tab-bar render
    /// with `activeGatewayOwnerIDs(in:)` and reuse it for every tab (O(n), not
    /// the per-tab O(n²) of `badge(for:allTabs:)`); the top tab bar also stores
    /// the resolved badge so `TabBarItem` equality can compare it directly
    /// instead of re-deriving order from `allTabs`.
    /// The gateway terminal UUID of a herdr control-mode family. Kept apart
    /// from `ownerID(for:)`, which feeds tmux grouping.
    static func herdrOwnerID(for tab: TabModel) -> UUID? {
        if tab.isHerdrWindow {
            return tab.owningGatewayTerminalUUID
        }
        guard tab.isHerdrGateway else { return nil }
        return tab.splitTree.terminalLeaves.first(where: { $0.herdrController != nil })?.uuid
    }

    static func badge(for tab: TabModel, gatewayOwnerIDs: [UUID]) -> TmuxTabBadge? {
        guard let role = role(for: tab),
              let ownerID = ownerID(for: tab) ?? herdrOwnerID(for: tab) else { return nil }
        let groupIndex = gatewayOwnerIDs.firstIndex(of: ownerID) ?? 0
        return TmuxTabBadge(role: role, groupIndex: groupIndex)
    }

    private static func role(for tab: TabModel) -> TmuxTabBadge.Role? {
        if tab.isTmuxGateway || tab.isHerdrGateway { return .gateway }
        if tab.isTmuxWindow { return .window }
        if tab.isHerdrWindow { return .herdrWindow }
        return nil
    }

    /// The gateway terminal UUID that identifies a tab's tmux group: the
    /// owning gateway's terminal for window tabs, the live gateway view's
    /// uuid for gateway tabs. Also used by the vertical tab sidebar to
    /// bucket window tabs under their gateway.
    static func ownerID(for tab: TabModel) -> UUID? {
        if tab.isTmuxWindow {
            return tab.owningGatewayTerminalUUID
        }

        guard tab.isTmuxGateway else { return nil }
        for view in tab.splitTree.terminalLeaves {
            if view.tmuxController?.isActive == true || view.isTmuxGatewaySurfaceActive {
                return view.uuid
            }
        }
        return tab.focusedTerminal?.uuid
    }

    /// Ordered, de-duplicated gateway owner IDs in live tab order. Drives tmux
    /// badge group colors (a gateway's index here is its `groupIndex`). Compute
    /// once per tab-bar render and pass to `badge(for:gatewayOwnerIDs:)`.
    static func activeGatewayOwnerIDs(in tabs: [TabModel]) -> [UUID] {
        var seen = Set<UUID>()
        var ids: [UUID] = []
        for tab in tabs {
            guard let id = ownerID(for: tab) ?? herdrOwnerID(for: tab), seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        return ids
    }

}

private extension Array where Element == Color {
    func deduplicatedByHue() -> [Color] {
        var result: [Color] = []
        for color in self {
            guard !result.contains(where: { $0.hueDifference(from: color.hue) < 0.025 }) else {
                continue
            }
            result.append(color)
        }
        return result
    }
}

struct RoamTabBadgeView: View {
    let roamProtocol: MainView.RoamProtocol
    var compensateVibrancy: Bool = false

    private var color: Color {
        switch roamProtocol {
        case .mosh: return .blue
        case .trzsz: return .teal
        case .none: return .clear
        }
    }

    var body: some View {
        if roamProtocol != .none {
            Text("R")
                .font(.caption2)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.15))
                .foregroundColor(color)
                .cornerRadius(4)
                .badgeVibrancyCompensated(compensateVibrancy)
        }
    }
}

/// A herdr tab another client sizes, or whose panes another client holds.
struct HerdrControlledElsewhereBadge: View {
    var body: some View {
        Image(systemName: "person.2")
            .font(.caption2)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.15))
            .foregroundColor(.secondary)
            .cornerRadius(4)
            .accessibilityLabel(String(localized: "Controlled by another herdr client"))
    }
}

struct TmuxTabBadgeView: View {
    let badge: TmuxTabBadge
    let palette: TmuxTabBadgePalette
    var compensateVibrancy: Bool = false

    var body: some View {
        let color = badge.color(in: palette)
        switch badge.role {
        case .gateway:
            Image(systemName: badge.role.systemImage)
                .font(.caption2)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.15))
                .foregroundColor(color)
                .cornerRadius(4)
                .badgeVibrancyCompensated(compensateVibrancy)
                .accessibilityLabel("tmux gateway")
        case .window:
            Text("T")
                .font(.caption2)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.15))
                .foregroundColor(color)
                .cornerRadius(4)
                .badgeVibrancyCompensated(compensateVibrancy)
                .accessibilityLabel("tmux window")
        case .herdrWindow:
            Text("H")
                .font(.caption2)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.15))
                .foregroundColor(color)
                .cornerRadius(4)
                .badgeVibrancyCompensated(compensateVibrancy)
                .accessibilityLabel("herdr tab")
        }
    }
}

// MARK: - Tab Frame Preference Key

/// Preference key for tracking tab frame positions (used for drag/drop reordering)
struct TabFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - Tab Sizing Constants

/// Platform-specific tab sizing metrics
enum TabMetrics {
    static let closeTargetWidth: CGFloat = 44

    #if os(visionOS)
    static let tabMaxHeight: CGFloat = 60
    static let tabBarHeight: CGFloat = 72
    static let horizontalPadding: CGFloat = 18
    static let verticalPadding: CGFloat = 14
    static let closeButtonSize: CGFloat = 28
    static let closeIconSize: CGFloat = 14
    static let titleInnerPadding: CGFloat = 32
    static let titleFontSize: CGFloat = 17
    /// The close target stays inside the selected tab's outline, whose
    /// shoulders take 16pt of each side.
    static let integratedCloseSpacing: CGFloat = 0
    static let integratedTrailingInset: CGFloat = 16
    // Ledger has only 4pt of title spacing and 6pt of trailing padding.
    // Reserve the whole gaze target so neither neighbor loses hit area.
    static let ledgerCloseWidth = closeTargetWidth
    static let troughKnobInset: CGFloat = 4
    #else
    static let tabMaxHeight: CGFloat = 32
    static let tabBarHeight: CGFloat = 44
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 6
    static let closeButtonSize: CGFloat = 16
    static let closeIconSize: CGFloat = 10
    static let titleInnerPadding: CGFloat = 20
    static let titleFontSize: CGFloat = 14
    static let integratedCloseSpacing: CGFloat = 4
    static let integratedTrailingInset: CGFloat = 9
    static let ledgerCloseWidth: CGFloat = 28
    /// Gap between the trough well and the selected knob riding inside it.
    static let troughKnobInset: CGFloat = 2
    #endif

    /// Opacity of the Integrated hover fill, and of a hovered capsule's.
    static let hoverFillOpacity: Double = 0.75

    /// Opacity of the fill behind an inactive Pills or Trough tab. visionOS
    /// always draws one so tabs look targetable for gaze; elsewhere it is the
    /// hover fill, opaque where materials are avoided.
    static func capsuleFillOpacity(hovered: Bool, flat: Bool) -> Double {
        #if os(visionOS)
        return 0.5
        #else
        return hovered ? (flat ? 1 : hoverFillOpacity) : 0
        #endif
    }
}

// MARK: - Group Menu Sizing

/// Small is the original 11pt pill; the other sizes scale it.
extension TabScopeMenuSize {
    var labelFontSize: CGFloat {
        switch self {
        case .small: return 11
        case .medium: return 13
        case .large: return 15
        case .extraLarge: return 17
        }
    }

    var labelHeight: CGFloat {
        switch self {
        case .small: return 24
        case .medium: return 28
        case .large: return 32
        case .extraLarge: return 36
        }
    }

    private var scale: CGFloat { labelFontSize / 11 }

    var maxLabelWidth: CGFloat { (170 * scale).rounded() }

    /// Collapsed pill width for `title`, including icon, chevron and padding.
    func labelWidth(for title: String) -> CGFloat {
        let font = UIFont.systemFont(ofSize: labelFontSize, weight: .semibold)
        let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return min(maxLabelWidth, max(66 * scale, textWidth + 46 * scale))
    }
}

// MARK: - Tab Button

/// Reusable tab button with glass effect, hover-to-close, and optional health indicator
struct TabButton: View {
    let id: UUID
    let title: String
    let isSelected: Bool
    var selectedBackgroundColor: Color = Color(uiColor: .secondarySystemBackground)
    var unselectedBackgroundColor: Color = Color(uiColor: .tertiarySystemBackground)
    var textColor: Color = .primary
    var secondaryTextColor: Color = .secondary
    var isLightTheme: Bool = false
    var integratedEdgePalette: IntegratedTabEdgePalette = .fallback
    var indicatorColor: Color = .accentColor  // Ledger selection bar
    let namespace: Namespace.ID?
    let onTap: () -> Void
    let onClose: () -> Void
    var isWiggling: Bool = false
    var connectionHealth: ConnectionHealth?
    var showHealthIndicator: Bool = true
    var keyboardShortcut: String? = nil  // e.g., "⌘1" - shown when tab shortcuts setting enabled
    var onHoverChange: ((Bool) -> Void)?
    /// Registers this tab's frame for the hover preview card (nil: previews off).
    var previewAnchors: TabHoverPreviewAnchorRegistry? = nil
    var trackFrame: Bool = true  // Whether to report frame via TabFramePreferenceKey
    var hasThemeOverride: Bool = false  // Whether this tab has a theme override
    var roamProtocol: MainView.RoamProtocol = .none  // Whether this is a Mosh/Trzsz roaming connection
    var tmuxBadge: TmuxTabBadge? = nil  // tmux control-mode gateway/window badge
    var tmuxBadgePalette: TmuxTabBadgePalette = .fallback
    /// Another herdr client sizes or holds this tab.
    var controlledElsewhere: Bool = false
    var attentionBadge: AgentAttentionStatus? = nil  // agent attention dot (id=agent-attention)
    var logoMark: BrandMark? = nil  // detected agent, PSP, or shell/program logo
    var titleBackground: ((_ hovered: Bool) -> Color?)? = nil
    /// Appearance of the tab's own surface, hovered or not and over the
    /// gradient behind it if any, for the logo's light/dark artwork.
    var logoSurfaceScheme: ((_ hovered: Bool, _ backdrop: Color?) -> ColorScheme?)? = nil
    var style: TopTabStyle = .pills
    var tabWidth: CGFloat = 240
    var usesTitlebarTabs: Bool = false
    var position: TabBarPosition = .top

    @State private var isHovered: Bool = false
    @State private var isCloseHovered: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// iOS 27 / macOS 27 desaturate saturated content drawn on Liquid Glass (the
    /// colored tab badges) ONLY when the effective appearance is Light. In Dark
    /// appearance the glass applies a vibrancy boost that we want to keep, so we
    /// must NOT touch the badge there. This is true only on a selected tab, on
    /// iOS 27+, in Light appearance (non-visionOS). When true the badge is
    /// boosted + rasterized (see `badgeVibrancyCompensated`) so it escapes the
    /// muting and roughly matches the Dark-appearance vividness.
    ///
    /// `colorScheme` reflects the effective appearance (app Appearance Mode or
    /// system), so this tracks live as the user toggles. Runtime OS check (not
    /// `#available(iOS 27, *)`): the iOS 27 SDK is not installed, so the app
    /// builds against the iOS 26 SDK and runs forward — read the OS version.
    private var badgeNeedsVibrancyEscape: Bool {
        guard isSelected, colorScheme == .light else { return false }
        #if os(visionOS)
        return false
        #else
        guard #available(iOS 26.0, *) else { return false }
        return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        #endif
    }

    /// Close button visibility:
    /// - Mac Catalyst: hover only
    /// - iPad: hover OR selected tab (touch fallback)
    private var shouldShowCloseButton: Bool {
        switch style {
        case .integrated:
            return isSelected || isHovered || tabWidth >= integratedInactiveCloseThreshold
        case .pills, .ledger, .trough:
            #if targetEnvironment(macCatalyst)
            return isHovered
            #else
            return isHovered || isSelected
            #endif
        }
    }

    /// Ledger has no hover fill, so the title itself brightens on hover.
    private var proposedTitleColor: Color {
        if isSelected { return textColor }
        if style == .ledger, isHovered {
            return secondaryTextColor.blended(toward: textColor, amount: 0.6)
        }
        return secondaryTextColor
    }

    /// Centers Integrated content on the tab body, which leaves a strip of
    /// row on the side away from the terminal.
    private var integratedContentOffset: CGFloat {
        position == .bottom ? -2 : 2
    }

    private var integratedInactiveCloseThreshold: CGFloat {
        #if os(visionOS)
        return 220
        #else
        return 160
        #endif
    }

    private var titleContent: some View {
        let background = titleBackground?(isHovered)
        let proposed = proposedTitleColor
        let titleColor = background.map { ThemeContrast.ink(proposed, on: $0) } ?? proposed
        return HStack(spacing: 6) {
            RoamTabBadgeView(
                roamProtocol: roamProtocol,
                compensateVibrancy: badgeNeedsVibrancyEscape
            )
            .fixedSize()

            if let tmuxBadge, !(logoMark != nil && tmuxBadge.yieldsToAgentLogo) {
                TmuxTabBadgeView(
                    badge: tmuxBadge,
                    palette: tmuxBadgePalette,
                    compensateVibrancy: badgeNeedsVibrancyEscape
                )
                .fixedSize()
            }

            if let logoMark {
                TabLogoMark(
                    mark: logoMark,
                    tint: titleColor,
                    scheme: { [isHovered] in logoSurfaceScheme?(isHovered, $0) },
                    followsSurfaceFill: style == .integrated && isSelected
                )
                    .badgeVibrancyCompensated(badgeNeedsVibrancyEscape)
                    .fixedSize()
            }

            if controlledElsewhere {
                HerdrControlledElsewhereBadge()
                    .fixedSize()
            }

            if let attentionBadge {
                AttentionStatusDotView(status: attentionBadge, size: 7)
                    .badgeVibrancyCompensated(badgeNeedsVibrancyEscape)
                    .fixedSize()
            }

            Text(title)
                .font(.system(size: TabMetrics.titleFontSize, weight: isSelected ? .medium : .regular))
                .foregroundColor(titleColor)
                .animation(
                    style == .ledger && !reduceMotion ? .easeOut(duration: 0.12) : nil,
                    value: isHovered
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)

            // Theme override indicator
            if hasThemeOverride {
                Image(systemName: "paintbrush.fill")
                    .font(.system(size: 10))
                    .foregroundColor(.accentColor)
                    .fixedSize()
            }

            // Keyboard shortcut indicator
            if let shortcut = keyboardShortcut {
                Text(shortcut)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(background.map { ThemeContrast.ink(titleColor.opacity(0.6), on: $0) }
                                     ?? titleColor.opacity(0.6))
                    .fixedSize()
            }

            // Health indicator (only show if enabled and health data available)
            if showHealthIndicator, let health = connectionHealth {
                ConnectionHealthIndicator(health: health, textColor: titleColor)
                    .fixedSize()
            }
        }
        .frame(minWidth: 0)
        #if targetEnvironment(macCatalyst)
        // Let the tab handle secondary clicks even when the pointer is
        // directly over its title or badges. The close button is a sibling.
        .allowsHitTesting(false)
        #endif
    }

    private var closeTargetSize: CGSize {
        switch style {
        case .integrated: return CGSize(width: TabMetrics.closeTargetWidth, height: TabMetrics.tabBarHeight)
        case .ledger: return CGSize(width: TabMetrics.ledgerCloseWidth, height: TabMetrics.tabBarHeight)
        case .pills, .trough: return CGSize(width: TabMetrics.closeButtonSize, height: TabMetrics.closeButtonSize)
        }
    }

    #if os(visionOS)
    /// How far the tappable area reaches past `closeTargetSize` on each side.
    /// Gaze needs a 44pt target; the glyph's layout slot can be narrower.
    private var closeTargetOutset: CGSize {
        let target = TabMetrics.closeTargetWidth
        return CGSize(width: max(0, (target - closeTargetSize.width) / 2),
                      height: max(0, (target - closeTargetSize.height) / 2))
    }
    #endif

    /// Pills (including the compact-pills layout) share the same close-button
    /// hover disc as integrated tabs and vertical-sidebar rows. Trough keeps
    /// its existing bare glyph so the close control does not compete with the
    /// selected knob inside the well.
    private var usesCloseHoverDisc: Bool {
        #if os(visionOS)
        return false // The system highlight covers both gaze and pointer.
        #else
        return style.usesStripLayout || style == .pills
        #endif
    }

    private var closeButton: some View {
        Button(action: onClose) {
            ZStack {
                if usesCloseHoverDisc {
                    Circle()
                        .fill((isSelected ? textColor : secondaryTextColor).opacity(isLightTheme ? 0.10 : 0.14))
                        .frame(width: 20, height: 20)
                        .opacity(isCloseHovered ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isCloseHovered)
                }

                Image(systemName: "xmark")
                    .font(.system(size: TabMetrics.closeIconSize, weight: .medium))
                    .foregroundColor(titleBackground?(isHovered).map {
                        ThemeContrast.ink(proposedTitleColor, on: $0, minimum: 3)
                    } ?? (isSelected ? textColor : secondaryTextColor))
            }
            .frame(width: closeTargetSize.width, height: closeTargetSize.height)
            .offset(y: style == .integrated ? integratedContentOffset : 0)
            #if os(visionOS)
            .padding(.horizontal, closeTargetOutset.width)
            .padding(.vertical, closeTargetOutset.height)
            .contentShape(Rectangle())
            #endif
        }
        #if os(visionOS)
        .buttonStyle(TabCloseButtonStyle(
            isHighlightEnabled: shouldShowCloseButton,
            highlightOffset: style == .integrated ? integratedContentOffset : 0
        ))
        .padding(.horizontal, -closeTargetOutset.width)
        .padding(.vertical, -closeTargetOutset.height)
        #endif
        .onHover { hovering in
            if usesCloseHoverDisc {
                isCloseHovered = hovering
            }
        }
        .opacity(shouldShowCloseButton ? 1 : 0)
        .allowsHitTesting(shouldShowCloseButton)
        .accessibilityHidden(!shouldShowCloseButton)
        .animation(.easeInOut(duration: 0.15), value: shouldShowCloseButton)
        .fixedSize()
        .accessibilityLabel("Close \(title)")
    }

    var body: some View {
        Group {
            switch style {
            case .integrated:
                HStack(spacing: TabMetrics.integratedCloseSpacing) {
                    titleContent
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .offset(y: integratedContentOffset)
                    // Hidden controls must not continue consuming their 44pt
                    // target in compact tabs; that space belongs to the title
                    // until the close affordance is actually visible.
                    if shouldShowCloseButton {
                        closeButton
                    }
                }
                .transaction { $0.animation = nil }
                // The selected silhouette consumes its first 10pt with the
                // lower shoulder. Start content inside the vertical body,
                // rather than at the outer shoulder edge.
                .padding(.leading, TabMetrics.horizontalPadding + 11)
                .padding(.trailing, TabMetrics.integratedTrailingInset)
                .frame(maxWidth: .infinity, maxHeight: TabMetrics.tabBarHeight)
                .background {
                    IntegratedTabBackground(
                        isSelected: isSelected,
                        isHovered: isHovered,
                        selectedColor: selectedBackgroundColor,
                        hoverColor: unselectedBackgroundColor,
                        edgePalette: integratedEdgePalette,
                        namespace: namespace,
                        reduceMotion: reduceMotion,
                        position: position
                    )
                }
                .contentShape(Rectangle())
                #if os(visionOS)
                .contentShape(.hoverEffect, IntegratedTabHighlightShape(isSelected: isSelected, position: position))
                .hoverEffect(.highlight)
                #endif
            case .ledger:
                ledgerContent
            case .trough:
                capsuleContent(inset: TabMetrics.troughKnobInset)
            case .pills:
                pillContent
            }
        }
        .background(
            Group {
                if trackFrame {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: TabFramePreferenceKey.self,
                            value: [id: geo.frame(in: .global)]
                        )
                    }
                }
            }
        )
        .background(
            Group {
                if let previewAnchors {
                    TabHoverPreviewAnchor(tabID: id, source: .topBar, registry: previewAnchors)
                }
            }
        )
        .anchorPreference(
            key: IntegratedActiveTabBoundsPreferenceKey.self,
            value: .bounds
        ) { bounds in
            style == .integrated && isSelected ? bounds : nil
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onTapGesture(perform: onTap)
        .onHover { hovering in
            // Keep the hover state change itself immediate. The inactive-tab
            // background owns its small opacity animation so entering a tab
            // does not animate or rebuild the entire button subtree.
            isHovered = hovering
            if !hovering {
                isCloseHovered = false
            }
            onHoverChange?(hovering)
        }
        .offset(x: isWiggling ? 3 : 0)
        .animation(
            isWiggling
                ? .spring(response: 0.06, dampingFraction: 0.15).repeatCount(6, autoreverses: true)
                : .default,
            value: isWiggling
        )
    }

    private var pillContent: some View {
        capsuleContent(inset: 0)
    }

    /// Pill treatment. A non-zero `inset` shrinks the capsule so it rides as
    /// the knob inside the trough well; the tab's full frame stays tappable.
    private func capsuleContent(inset: CGFloat) -> some View {
        Group {
            #if os(visionOS)
            // visionOS: HStack layout so close button takes explicit space and never overlaps title
            HStack(spacing: 8) {
                closeButton
                titleContent
                Spacer(minLength: 0)
            }
            #else
            ZStack {
                // Title centered in the full tab, with padding to avoid close button
                titleContent
                    .padding(.horizontal, TabMetrics.titleInnerPadding)

                // Close button at far left edge (Finder style)
                HStack {
                    closeButton
                    Spacer()
                }
            }
            #endif
        }
        // Suppress the row-level selection animation for the title + close
        // button content. The tab bar wraps selection changes in a scoped
        // `.animation(value: selectedTabID)` so the Liquid Glass / matched
        // geometry background slides smoothly; without this transaction
        // override, that same animation also drives the title text's color
        // and weight transitions, which reads as an ugly fade. The glass
        // background sits in `GlassTabBackgroundModifier` below this point
        // in the chain and still inherits the parent animation.
        .transaction { $0.animation = nil }
        .padding(.horizontal, TabMetrics.horizontalPadding)
        .padding(.vertical, TabMetrics.verticalPadding - inset)
        .frame(maxWidth: .infinity, maxHeight: TabMetrics.tabMaxHeight - inset * 2)
        .modifier(GlassTabBackgroundModifier(
            isSelected: isSelected,
            selectedBackgroundColor: selectedBackgroundColor,
            unselectedBackgroundColor: unselectedBackgroundColor,
            id: id,
            namespace: namespace,
            isLightTheme: isLightTheme,
            isHovered: isHovered
        ))
        .padding(.horizontal, inset)
        .contentShape(inset > 0 ? AnyShape(Rectangle()) : AnyShape(Capsule()))
        #if os(visionOS)
        .contentShape(.hoverEffect, Capsule())
        .hoverEffect(.highlight)
        #endif
    }

    /// Text-only tab. The close button stays in the tree (hidden via opacity)
    /// so the title never reflows on hover.
    private var ledgerContent: some View {
        HStack(spacing: 4) {
            titleContent
                .frame(maxWidth: .infinity, alignment: .leading)
            closeButton
        }
        .transaction { $0.animation = nil }
        .padding(.leading, TabMetrics.horizontalPadding + 2)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, maxHeight: TabMetrics.tabBarHeight)
        // On the keyline, which runs along the terminal side of the strip.
        .overlay(alignment: position == .bottom ? .top : .bottom) {
            LedgerTabIndicator(
                isSelected: isSelected,
                color: colorSchemeContrast == .increased ? textColor : indicatorColor,
                namespace: namespace
            )
        }
        .contentShape(Rectangle())
        #if os(visionOS)
        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 8, style: .continuous))
        .hoverEffect(.highlight)
        #endif
    }
}

/// Ledger selection bar. Full tab width and aligned to the terminal side so it
/// sits on, and occludes, the strip keyline at the active tab.
private struct LedgerTabIndicator: View {
    let isSelected: Bool
    let color: Color
    let namespace: Namespace.ID?

    static let height: CGFloat = 2

    var body: some View {
        if isSelected {
            let bar = Rectangle()
                .fill(color)
                .frame(height: Self.height)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if let namespace {
                bar.matchedGeometryEffect(id: "ledgerSelectedTab", in: namespace)
            } else {
                bar
            }
        }
    }
}

/// A tab's logo, in the artwork for what is drawn under it. The Theme
/// Gradient and the panes a selected Integrated tab paints both vary across
/// the window, so the logo is measured where it sits.
private struct TabLogoMark: View {
    let mark: BrandMark
    let tint: Color
    /// The tab's own scheme over `backdrop`, the gradient behind it if any.
    let scheme: (_ backdrop: Color?) -> ColorScheme?
    let followsSurfaceFill: Bool

    @Environment(\.integratedTabSurfaceFill) private var surfaceFill
    @Environment(\.tabBackdrop) private var tabBackdrop

    var body: some View {
        WindowFrameReader(tracks: followsSurfaceFill || tabBackdrop != nil) { frame in
            let backdrop = tabBackdrop?.color(atWindowY: frame.midY)
            let live = followsSurfaceFill ? surfaceFill?.scheme(atX: frame.midX, over: backdrop) : nil
            AgentBrandMark(mark: mark, size: 14, tint: tint, surfaceScheme: live ?? scheme(backdrop))
        }
    }
}

extension EnvironmentValues {
    /// Reduce Transparency / Increase Contrast replace Liquid Glass with a
    /// flat fill that resolves against the system appearance, ignoring the
    /// app's forced appearance mode entirely (white pill over a dark theme
    /// whenever the window is inactive, issue #250). Tab chrome skips
    /// materials and draws plain theme-colored fills in those modes.
    var avoidsMaterials: Bool {
        accessibilityReduceTransparency || colorSchemeContrast == .increased
    }
}

/// Trough well: the shared segmented-control track behind the tab run. Drawn
/// as a plain theme fill (never glass) so the selected knob's Liquid Glass
/// is not nested inside another glass surface.
struct TroughWellBackground: View {
    let segmentCount: Int
    let selectedSegment: Int?
    let segmentWidth: CGFloat
    let theme: ResolvedTabBarTheme

    @Environment(\.avoidsMaterials) private var flat

    private var hairline: Color {
        theme.tabText.opacity(theme.isLight ? 0.12 : 0.16)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(theme.troughWellFill(flat: flat))
                .overlay(Capsule().strokeBorder(hairline, lineWidth: 0.5))

            // Segment dividers, dropped on either side of the knob.
            ForEach(1..<max(segmentCount, 1), id: \.self) { index in
                let touchesKnob = selectedSegment.map { index == $0 || index == $0 + 1 } ?? false
                Rectangle()
                    .fill(hairline)
                    .frame(width: 0.5, height: TabMetrics.tabMaxHeight / 2)
                    .offset(x: CGFloat(index) * segmentWidth - 0.25)
                    .opacity(touchesKnob ? 0 : 1)
            }
        }
        .frame(height: TabMetrics.tabMaxHeight)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Integrated selected-tab silhouette: rounded away from the terminal, with
/// shoulders that widen into the terminal edge. That edge remains open and
/// flush, so matching the terminal background reads as one connected surface.
private struct BrowserTabShape: Shape {
    var position: TabBarPosition = .top

    // Metrics live in `IntegratedTabGeometry` so this and the outline drawn
    // over it trace the same curve.
    func path(in rect: CGRect) -> Path {
        IntegratedTabGeometry(in: rect, position: position).silhouettePath
    }
}

#if os(visionOS)
/// Matches what `IntegratedTabBackground` draws: the selected tab's outline, or
/// an inactive tab's hover fill.
private struct IntegratedTabHighlightShape: Shape {
    let isSelected: Bool
    let position: TabBarPosition

    func path(in rect: CGRect) -> Path {
        isSelected
            ? BrowserTabShape(position: position).path(in: rect)
            : RoundedRectangle(cornerRadius: 8, style: .continuous).path(in: rect.insetBy(dx: 0, dy: 4))
    }
}

/// The automatic style is bordered: its platter and padding outgrow the tab and
/// take width from the title. The plain style highlights the whole target.
private struct TabCloseButtonStyle: ButtonStyle {
    let isHighlightEnabled: Bool
    let highlightOffset: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(.hoverEffect, Circle().inset(by: 2).offset(y: highlightOffset))
            .hoverEffect(.highlight, isEnabled: isHighlightEnabled)
    }
}
#endif

private struct IntegratedTabBackground: View {
    let isSelected: Bool
    let isHovered: Bool
    let selectedColor: Color
    let hoverColor: Color
    let edgePalette: IntegratedTabEdgePalette
    let namespace: Namespace.ID?
    let reduceMotion: Bool
    var position: TabBarPosition = .top
    @Environment(\.integratedTabJoinsCard) private var joinsCard
    @Environment(\.integratedTabSurfaceFill) private var surfaceFill

    var body: some View {
        ZStack {
            if isSelected {
                selectedBackground
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hoverColor.opacity(TabMetrics.hoverFillOpacity))
                    .padding(.vertical, 4)
                    .opacity(isHovered ? 1 : 0)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }

    /// The surface beside it plus the edge arching around it. Open on the
    /// terminal side so the tab still merges into it; the run it joins is in `MainView`.
    @ViewBuilder
    private var selectedBackground: some View {
        let background = ZStack {
            // Erased in the tab's own pass, so the opening slides with it.
            if surfaceFill?.style.erasesBeneath == true {
                BrowserTabShape(position: position)
                    .fill(.black)
                    .blendMode(.destinationOut)
            }

            IntegratedTabSurfaceFillView(fallback: selectedColor)
                .clipShape(BrowserTabShape(position: position))

            // Between fill and outline: clears the strip's rule out of the
            // outline's shoulder band. Joined cards have no rule; their rim
            // opens under the tab and this outline carries it around it.
            // A translucent fill can't hide the rule, which opens instead.
            if !joinsCard, surfaceFill?.style.isTranslucent != true {
                IntegratedTabEdgeOccluder(fill: IntegratedTabSurfaceFillView(fallback: selectedColor),
                                          position: position)
            }

            IntegratedTabOutlineView(
                palette: edgePalette,
                position: position,
                opacity: joinsCard && position == .bottom ? Double(PaneCardStyle.rimBottomFraction) : 1)
        }

        if let namespace {
            background
                .matchedGeometryEffect(id: "integratedSelectedTab", in: namespace)
        } else {
            background
        }
    }
}

// MARK: - Glass Effect Modifiers

/// Pre-iOS 26 glassmorphism fallback for tab backgrounds
/// Creates a frosted glass appearance with blur, gradient, stroke, and shadow
struct GlassedCapsule: View {
    let tintColor: Color
    let isLightTheme: Bool

    var body: some View {
        Capsule()
            // Base blur material
            .fill(.ultraThinMaterial)
            // Tint overlay
            .overlay(
                Capsule()
                    .fill(tintColor.opacity(0.35))
            )
            // Light refraction gradient
            .overlay(
                Capsule()
                    .fill(
                        .linearGradient(
                            colors: [
                                .white.opacity(isLightTheme ? 0.3 : 0.2),
                                .white.opacity(isLightTheme ? 0.1 : 0.05),
                                .clear,
                                .clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            // Edge stroke for definition
            .overlay(
                Capsule()
                    .strokeBorder(
                        .linearGradient(
                            colors: [
                                .white.opacity(isLightTheme ? 0.5 : 0.3),
                                .white.opacity(isLightTheme ? 0.2 : 0.1)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.5
                    )
            )
            // Drop shadow for depth
            .shadow(
                color: .black.opacity(isLightTheme ? 0.15 : 0.3),
                radius: 8,
                x: 0,
                y: 4
            )
    }
}

/// Applies glass effect on iOS 26+, falls back to glassmorphism on older versions
struct GlassTabBackgroundModifier: ViewModifier {
    let isSelected: Bool
    let selectedBackgroundColor: Color
    let unselectedBackgroundColor: Color
    let id: UUID
    let namespace: Namespace.ID?
    let isLightTheme: Bool
    let isHovered: Bool

    @Environment(\.avoidsMaterials) private var avoidsMaterials
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A stable, non-material hover fill for inactive tabs. Keeping this
    /// capsule in the view tree at zero opacity avoids replacing the content's
    /// Liquid Glass modifiers under the pointer, which can repeatedly
    /// invalidate the hover region and produce visible enter/exit flicker.
    private var inactiveHoverBackground: some View {
        Capsule()
            .fill(unselectedBackgroundColor)
            .opacity(TabMetrics.capsuleFillOpacity(hovered: isHovered, flat: avoidsMaterials))
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.12),
                value: isHovered
            )
    }

    func body(content: Content) -> some View {
        #if os(visionOS)
        // glassEffect is not available on visionOS
        // Both selected and unselected tabs get a background so they look targetable for gaze
        if isSelected {
            content
                .background(
                    Capsule()
                        .fill(selectedBackgroundColor)
                )
        } else {
            content
                .background(
                    Capsule()
                        .fill(unselectedBackgroundColor.opacity(
                            TabMetrics.capsuleFillOpacity(hovered: isHovered, flat: avoidsMaterials)))
                )
        }
        #else
        if avoidsMaterials {
            if isSelected, let ns = namespace {
                content
                    .background(
                        Capsule()
                            .fill(selectedBackgroundColor)
                            .matchedGeometryEffect(id: "selectedTab", in: ns)
                    )
            } else if isSelected {
                content
                    .background(
                        Capsule()
                            .fill(selectedBackgroundColor)
                    )
            } else {
                content
                    .background(inactiveHoverBackground)
            }
        } else if #available(iOS 26.0, macOS 26.0, *) {
            if isSelected {
                content
                    .glassEffect(
                        .regular.tint(selectedBackgroundColor),
                        in: Capsule()
                    )
                    .glassEffectTransition(.matchedGeometry)
                    .applyGlassEffectID(id: id, namespace: namespace)
                    .applyGlassEffectUnion(id: "selectedTab", namespace: namespace)
            } else {
                content
                    .background(inactiveHoverBackground)
                    .applyGlassEffectID(id: id, namespace: namespace)
            }
        } else {
            // Fallback for pre-iOS 26 - glassmorphism effect
            if isSelected, let ns = namespace {
                content
                    .background(
                        GlassedCapsule(
                            tintColor: selectedBackgroundColor,
                            isLightTheme: isLightTheme
                        )
                        .matchedGeometryEffect(id: "selectedTab", in: ns)
                    )
            } else {
                content
                    .background(inactiveHoverBackground)
            }
        }
        #endif
    }
}

/// UIKit 26 blurs scroll views under the Catalyst titlebar; tab strips opt out.
struct ScrollEdgeEffectHiddenModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(visionOS)
        content
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
        #endif
    }
}

/// Fades and blurs scroll content under bars instead of the platform's default edge.
struct SoftScrollEdgeEffectModifier: ViewModifier {
    @Setting(Settings.Theme.softScrollEdges) private var softScrollEdges

    func body(content: Content) -> some View {
        #if os(visionOS)
        content
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            content.scrollEdgeEffectStyle(softScrollEdges ? .soft : nil, for: .all)
        } else {
            content
        }
        #endif
    }
}

/// Wraps content in GlassEffectContainer on iOS 26+, passthrough on older versions
struct GlassEffectContainerModifier: ViewModifier {
    /// Glass-free tabs skip the container, whose group would also confine the
    /// Integrated tab's erase of the strip beneath it.
    var isEnabled = true

    func body(content: Content) -> some View {
        #if os(visionOS)
        // GlassEffectContainer is not available on visionOS
        content
        #else
        if isEnabled, #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer {
                content
            }
        } else {
            content
        }
        #endif
    }
}

extension View {
    /// Compensates for the iOS 27+ Light-appearance Liquid Glass vibrancy pass,
    /// which mutes saturated content drawn on the glass. When `enabled` (selected
    /// tab, iOS 27+, Light appearance only):
    ///   1. boosts saturation/brightness to approximate the brighter result the
    ///      glass produces for free in Dark appearance, then
    ///   2. rasterizes via `.drawingGroup()` so the badge reaches the glass as an
    ///      opaque bitmap the muting pass leaves alone (the boost is baked in).
    /// When disabled (Dark appearance / iOS 26 / visionOS) the view is returned
    /// unchanged so the system's own vibrancy boost is preserved.
    /// See `TabButton.badgeNeedsVibrancyEscape`.
    @ViewBuilder
    func badgeVibrancyCompensated(_ enabled: Bool) -> some View {
        if enabled {
            self
                .saturation(1.35)
                .brightness(0.06)
                .drawingGroup()
        } else {
            self
        }
    }

    @ViewBuilder
    func applyGlassEffectID(id: UUID, namespace: Namespace.ID?) -> some View {
        #if os(visionOS)
        // glassEffectID is not available on visionOS
        self
        #else
        if #available(iOS 26.0, macOS 26.0, *), let ns = namespace {
            self.glassEffectID("tab-\(id.uuidString)", in: ns)
        } else {
            self
        }
        #endif
    }

    @ViewBuilder
    func applyGlassEffectUnion(id: some Hashable & Sendable, namespace: Namespace.ID?) -> some View {
        #if os(visionOS)
        // glassEffectUnion is not available on visionOS
        self
        #else
        if #available(iOS 26.0, macOS 26.0, *), let ns = namespace {
            self.glassEffectUnion(id: id, namespace: ns)
        } else {
            self
        }
        #endif
    }
}

// MARK: - Tab Layout Context Menu

/// A native context-menu source for otherwise SwiftUI-owned tab chrome.
///
/// In this tab bar, SwiftUI's `.contextMenu` presentation reaches the root
/// UIHostingController. Runtime diagnostics show that path intermittently
/// installing private gravity-well views directly under the controller's root
/// view. Keeping the interaction and its UIActions on this local UIView avoids
/// that bridge.
struct TabStyleContextMenuRegion: UIViewRepresentable {
    @Binding var selectedStyleRawValue: String
    var primaryAction: (() -> Void)?
    var accessibilityLabel: String?

    init(
        selectedStyleRawValue: Binding<String>,
        primaryAction: (() -> Void)? = nil,
        accessibilityLabel: String? = nil
    ) {
        _selectedStyleRawValue = selectedStyleRawValue
        self.primaryAction = primaryAction
        self.accessibilityLabel = accessibilityLabel
    }

    func makeCoordinator() -> TabStyleContextMenuCoordinator {
        TabStyleContextMenuCoordinator()
    }

    func makeUIView(context: Context) -> UIControl {
        let control = UIControl()
        control.backgroundColor = .clear
        control.addTarget(
            context.coordinator,
            action: #selector(TabStyleContextMenuCoordinator.performPrimaryAction),
            for: .touchUpInside
        )
        context.coordinator.install(on: control)
        update(control, coordinator: context.coordinator)
        return control
    }

    func updateUIView(_ uiView: UIControl, context: Context) {
        update(uiView, coordinator: context.coordinator)
    }

    private func update(_ control: UIControl, coordinator: TabStyleContextMenuCoordinator) {
        coordinator.update(
            selectedStyleRawValue: $selectedStyleRawValue,
            primaryAction: primaryAction
        )
        control.isAccessibilityElement = accessibilityLabel != nil
        control.accessibilityLabel = accessibilityLabel
        control.accessibilityTraits = accessibilityLabel == nil ? [] : .button
        control.accessibilityElementsHidden = accessibilityLabel == nil
    }
}

@MainActor
final class TabStyleContextMenuCoordinator: NSObject, UIContextMenuInteractionDelegate {
    private var selectedStyleRawValue: Binding<String>?
    private var primaryAction: (() -> Void)?

    func update(
        selectedStyleRawValue: Binding<String>,
        primaryAction: (() -> Void)?
    ) {
        self.selectedStyleRawValue = selectedStyleRawValue
        self.primaryAction = primaryAction
    }

    func install(on view: UIView) {
        view.addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @objc func performPrimaryAction() {
        primaryAction?()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard selectedStyleRawValue != nil else { return nil }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let selectedLayout = self.selectedLayout
            let actions = [
                self.action(for: .pills, systemImage: "capsule", selectedLayout: selectedLayout),
                self.action(for: .compactPills, systemImage: "capsule.fill", selectedLayout: selectedLayout),
                self.action(
                    for: .integrated,
                    systemImage: "rectangle.topthird.inset.filled",
                    selectedLayout: selectedLayout
                ),
                self.action(for: .ledger, systemImage: "underline", selectedLayout: selectedLayout),
                self.action(for: .trough, systemImage: "rectangle.split.3x1", selectedLayout: selectedLayout),
            ]
            return UIMenu.contextMenuWithImages(children: [
                UIMenu(title: "", options: .displayInline, children: actions),
                UIMenu(title: String(localized: "Tab Bar Position"), options: .displayInline,
                       children: TabBarPosition.allCases.map { self.positionAction(for: $0) }),
            ])
        }
    }

    private func positionAction(for position: TabBarPosition) -> UIAction {
        UIAction(
            title: position.displayName,
            image: UIImage(systemName: position == .top ? "rectangle.topthird.inset.filled" : "rectangle.bottomthird.inset.filled"),
            attributes: SettingFileLock.isReadOnly(Settings.Tabs.barPosition.name) ? .disabled : [],
            state: SettingsStore.shared.get(Settings.Tabs.barPosition) == position ? .on : .off
        ) { _ in
            // Leave the menu callback before the bar moves out from under it.
            DispatchQueue.main.async {
                guard SettingsStore.shared.get(Settings.Tabs.barPosition) != position else { return }
                withTransaction(Transaction(animation: nil)) {
                    SettingsStore.shared.set(Settings.Tabs.barPosition, position)
                }
            }
        }
    }

    private var selectedLayout: TopTabLayout {
        TopTabLayout.resolve(
            style: TopTabStyle.resolve(selectedStyleRawValue?.wrappedValue ?? TopTabStyle.pills.rawValue),
            compactPills: SettingsStore.shared.get(Settings.Tabs.compactPillSpacing)
        )
    }

    private func action(
        for layout: TopTabLayout,
        systemImage: String,
        selectedLayout: TopTabLayout
    ) -> UIAction {
        UIAction(
            title: layout.displayName,
            image: UIImage(systemName: systemImage),
            state: selectedLayout == layout ? .on : .off
        ) { [weak self] _ in
            self?.apply(layout)
        }
    }

    private func apply(_ layout: TopTabLayout) {
        guard selectedLayout != layout else { return }

        // Leave the UIContextMenuInteraction callback before changing the tab
        // hierarchy that contains its source view.
        DispatchQueue.main.async { [weak self] in
            guard let self, let selectedStyleRawValue else { return }
            withTransaction(Transaction(animation: nil)) {
                if layout.style == .pills {
                    SettingsStore.shared.set(Settings.Tabs.compactPillSpacing, layout.usesCompactPillSpacing)
                }
                if selectedStyleRawValue.wrappedValue != layout.style.rawValue {
                    selectedStyleRawValue.wrappedValue = layout.style.rawValue
                }
            }
        }
    }
}

// MARK: - Tab Animation Constants

/// Shared animation parameters for tab transitions
enum TabAnimation {
    /// Spring animation for tab selection changes
    static var selection: Animation {
        .spring(response: 0.3, dampingFraction: 0.7)
    }

    /// Animation for tab bar appearance/count changes
    static var appearance: Animation {
        .spring(response: 0.3, dampingFraction: 0.8)
    }
}
