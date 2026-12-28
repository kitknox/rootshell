//
//  BrowserTheme.swift
//  rootshell
//
//  The browser's controls, sheets and WebKit pages share one appearance.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct BrowserThemeModifier: ViewModifier {
    let pane: BrowserPaneView

    @Setting(Settings.Browser.appearanceMode) private var mode
    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @State private var systemIsDark = SystemAppearanceProbe.currentSceneIsDark()

    func body(content: Content) -> some View {
        let tabTheme = mode == .theme
            ? HerdrTheme.resolve(tabID: pane.containingTabID, windowID: pane.windowId)
            : .none
        let dark = mode.isDark(themeIsDark: tabTheme.colorScheme.map { $0 == .dark }, systemIsDark: systemIsDark)
        let scheme: ColorScheme = dark ? .dark : .light
        // Theme-Aware UI controls the palette separately from the light/dark preference.
        let theme = themedUIEnabled ? tabTheme : .none
        content
            .environment(\.sheetThemeColors, theme.themeColors)
            .environment(\.browserChromeColors, BrowserChromeColors(theme: theme))
            .themeTint(theme.accentColor)
            .environment(\.colorScheme, scheme)
            .background {
                if mode == .system || (mode == .theme && tabTheme.colorScheme == nil) {
                    SystemAppearanceProbe(isDark: $systemIsDark)
                }
            }
            .onChange(of: scheme, initial: true) { _, scheme in pane.applyAppearance(scheme) }
    }
}

/// Surface colours for the toolbar and overlays, themed or system.
struct BrowserChromeColors {
    var bar: Color
    var page: Color
    var accent: Color
    var text: Color
    var failure: Color

    init(theme: ResolvedSheetTheme) {
        bar = theme.themeColors?.background ?? Color(uiColor: .secondarySystemBackground)
        page = theme.themeColors?.background ?? Color(uiColor: .systemGroupedBackground)
        let terminal = theme.themeColors?.terminal
        text = terminal.flatMap { Color(hex: $0.foreground) } ?? .primary
        accent = theme.accentColor ?? .accentColor
        failure = terminal?.palette.dropFirst().first.flatMap { Color(hex: $0) } ?? .red
    }

    static let system = BrowserChromeColors(theme: .none)
}

private struct BrowserChromeColorsKey: EnvironmentKey {
    static let defaultValue = BrowserChromeColors.system
}

extension EnvironmentValues {
    var browserChromeColors: BrowserChromeColors {
        get { self[BrowserChromeColorsKey.self] }
        set { self[BrowserChromeColorsKey.self] = newValue }
    }
}

extension View {
    func browserThemed(_ pane: BrowserPaneView) -> some View { modifier(BrowserThemeModifier(pane: pane)) }
}

/// The Settings row look for browser lists: a tinted glyph in a fixed
/// column beside readable text, so action rows don't read as all accent.
/// Titles use Color.primary: the hierarchical .primary resolves to a button's tint.
struct BrowserRowLabelStyle: LabelStyle {
    var role: ButtonRole?

    func makeBody(configuration: Configuration) -> some View {
        BrowserRowLabel(configuration: configuration, destructive: role == .destructive)
    }
}

private struct BrowserRowLabel: View {
    let configuration: LabelStyleConfiguration
    let destructive: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 12) {
            configuration.icon
                .font(.system(size: 17))
                .imageScale(.medium)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            configuration.title
                .foregroundStyle(destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(Color.primary))
        }
        // Explicit styles replace the button's own disabled dimming.
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// A popover becomes a sheet in compact width, where it needs its own way out.
private struct BrowserPopoverDoneButton: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.toolbar {
            if sizeClass == .compact {
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm(title: String(localized: "Done", comment: "Button")) { dismiss() }
                }
            }
        }
    }
}

extension View {
    func browserPopoverDoneButton() -> some View { modifier(BrowserPopoverDoneButton()) }
}

/// Presents a sheet in the theme `browserThemed` put in the environment.
struct BrowserSheetTheme: ViewModifier {
    @Environment(\.sheetThemeColors) private var sheetColors
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.themedSubSheet(sheetColors, fallbackScheme: colorScheme)
    }
}

extension EnvironmentValues {
    /// Set by `browserGlassSheet()`, so shared rows such as the route picker's
    /// stay opaque in Settings and turn translucent in the page's own sheets.
    @Entry var browserGlassSheet = false
}

private struct BrowserGlassSheet: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .environment(\.browserGlassSheet, true)
    }
}

private struct BrowserRowBackground: ViewModifier {
    @Environment(\.browserGlassSheet) private var glass

    func body(content: Content) -> some View {
        // Theme fills look muddy inside glass: keep the system's neutral rows
        // there, and the theme only as the accent on glyphs and controls.
        if glass { content } else { content.themedRow() }
    }
}

extension View {
    /// Short-lived sheets over the page float in the system glass, like the bar.
    func browserGlassSheet() -> some View { modifier(BrowserGlassSheet()) }
    func browserRow() -> some View { modifier(BrowserRowBackground()) }
}
