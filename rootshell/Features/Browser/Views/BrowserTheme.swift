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
            .tint(theme.accentColor)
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
