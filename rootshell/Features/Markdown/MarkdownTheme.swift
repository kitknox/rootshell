import SwiftUI

/// Use the same resolved tab/window overrides and contrast corrections as
/// the rest of the app. With Theme-Aware UI off WebKit follows UIKit.
struct MarkdownTheme: Equatable {
    let background: Color
    let foreground: Color
    let accent: Color
    let isDark: Bool
    let syntax: [String: String]

    init?(_ theme: ResolvedSheetTheme) {
        guard let sheet = theme.themeColors, let colors = sheet.terminal else { return nil }
        let bg = sheet.background
        background = bg
        isDark = theme.colorScheme == .dark
        let fg = Color(hex: colors.foreground) ?? (isDark ? Color.white : Color.black)
        foreground = ThemeContrast.ink(fg, on: bg)
        accent = ThemeContrast.ink(sheet.accentColor ?? fg, on: bg)
        var tokens: [String: String] = [:]
        for (name, index) in [
            "keyword": 1, "string": 2, "number": 3, "title": 4, "built_in": 5, "literal": 6, "comment": 8,
        ] {
            if colors.palette.indices.contains(index), let color = Color(hex: colors.palette[index]) {
                tokens[name] = ThemeContrast.ink(color, on: bg).hexString
            }
        }
        syntax = tokens
    }

    var css: [String: String] {
        var values = syntax
        values["bg"] = background.hexString
        values["fg"] = foreground.hexString
        values["accent"] = accent.hexString
        return values
    }
}
