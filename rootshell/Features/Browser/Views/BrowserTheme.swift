//
//  BrowserTheme.swift
//  rootshell
//
//  The browser pane's chrome and overlays take the tab's theme, as Rex and
//  herdr gateway screens do, and pass it to the sheets they present. Pages
//  get the theme's light or dark appearance for prefers-color-scheme.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct BrowserThemeModifier: ViewModifier {
    let pane: BrowserPaneView

    @Setting(Settings.Theme.themedUI) private var themedUIEnabled
    @Environment(\.colorScheme) private var systemColorScheme

    func body(content: Content) -> some View {
        let theme = themedUIEnabled
            ? HerdrTheme.resolve(tabID: pane.containingTabID, windowID: pane.windowId)
            : .none
        content
            .environment(\.sheetThemeColors, theme.themeColors)
            .environment(\.browserChromeColors, BrowserChromeColors(theme: theme))
            .tint(theme.accentColor)
            .environment(\.colorScheme, theme.colorScheme ?? systemColorScheme)
            .onAppear { pane.applyAppearance(theme.colorScheme) }
            .onChange(of: theme.colorScheme) { _, scheme in pane.applyAppearance(scheme) }
    }
}

/// Surface colours for the toolbar and overlays, themed or system.
struct BrowserChromeColors {
    var bar: Color
    var field: Color
    var page: Color
    var accent: Color
    var text: Color
    var failure: Color

    init(theme: ResolvedSheetTheme) {
        bar = theme.themeColors?.background ?? Color(uiColor: .secondarySystemBackground)
        field = theme.themeColors?.rowBackground ?? Color(uiColor: .tertiarySystemFill)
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
