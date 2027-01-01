//
//  ExtendedPaletteChoices.swift
//  rootshell
//
//  Settings → Colors: where the 256 colors come from, as three small
//  terminals printing the same thing.
//

import SwiftUI

extension TerminalPalette.Extended {
    var title: String {
        switch self {
        case .standard: String(localized: "Standard", comment: "256-Color Programs choice: the fixed xterm colors")
        case .theme: String(localized: "Match Theme", comment: "256-Color Programs choice: mixed from the theme's colors")
        case .themeLightAndDark: String(localized: "Match Theme, Light and Dark", comment: "256-Color Programs choice: mixed from the theme's colors, following light themes too")
        }
    }
}

struct ExtendedPaletteChoices: View {
    let selection: TerminalPalette.Extended
    let improves: Bool
    /// The theme's colors for a choice, and the other half of the light and dark one.
    let palette: (TerminalPalette.Extended) -> TerminalPalette
    let counterpart: TerminalPalette
    let isEnabled: (TerminalPalette.Extended) -> Bool
    let select: (TerminalPalette.Extended) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            ForEach(TerminalPalette.Extended.allCases, id: \.self) { choice in
                tile(choice)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func tile(_ choice: TerminalPalette.Extended) -> some View {
        let own = palette(choice)
        let pair = choice == .themeLightAndDark ? (own.isLight ? (own, counterpart) : (counterpart, own)) : nil
        let tile = ColorChoiceTile(title: choice.title, isSelected: selection == choice) {
            select(choice)
        } preview: {
            Canvas { context, size in
                ExtendedPalettePreview(palette: pair?.0 ?? own, improves: improves).draw(&context, size: size)
                if let dark = pair?.1 {
                    var half = context
                    half.clip(to: Path { p in
                        p.move(to: CGPoint(x: size.width * 0.66, y: 0)); p.addLine(to: CGPoint(x: size.width, y: 0))
                        p.addLine(to: CGPoint(x: size.width, y: size.height)); p.addLine(to: CGPoint(x: size.width * 0.34, y: size.height))
                        p.closeSubpath()
                    })
                    ExtendedPalettePreview(palette: dark, improves: improves).draw(&half, size: size)
                }
            }
        }
        .disabled(!isEnabled(choice))
        if choice == .themeLightAndDark { tile.settingContextMenu(Settings.Palette.harmonious) } else { tile }
    }
}

/// The same diff the header's terminal shows, over an editor's status bar.
nonisolated struct ExtendedPalettePreview {
    let palette: TerminalPalette
    let improves: Bool

    func draw(_ context: inout GraphicsContext, size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.background.color()))
        let line = size.height / 4, c = palette.colors
        func row(_ y: Double, _ text: String, ink: PreviewRGB, fill: PreviewRGB) {
            let rect = CGRect(x: 0, y: y, width: size.width, height: line)
            context.fill(Path(rect), with: .color(fill.color()))
            let color = improves ? TerminalPalette.readable(ink, on: fill) : ink
            context.draw(Text(verbatim: text).font(.system(size: line * 0.6, weight: .medium, design: .monospaced)).foregroundColor(color.color()),
                         at: CGPoint(x: 8, y: rect.midY), anchor: .leading)
        }
        row(line * 0.5, "- retry(30)", ink: palette.foreground, fill: c[52])
        row(line * 1.5, "+ retry(5)", ink: palette.foreground, fill: c[22])
        row(line * 3, "login.js", ink: c[252], fill: c[238])
    }
}

/// An illustration over its name, ringed when selected.
struct ColorChoiceTile<Preview: View>: View {
    let title: String
    let isSelected: Bool
    var height: CGFloat = 84
    let action: () -> Void
    @ViewBuilder let preview: Preview

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let accent = sheetThemeColors?.rowAccent ?? .accentColor
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(isSelected ? accent : Color.primary.opacity(0.14), lineWidth: isSelected ? 2.5 : 1)
                    }
                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(accent) : AnyShapeStyle(.primary))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CursorTilePressStyle())
        .hoverEffect(.lift)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
