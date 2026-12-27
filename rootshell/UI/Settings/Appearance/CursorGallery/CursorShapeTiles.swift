//
//  CursorShapeTiles.swift
//  rootshell
//
//  Settings → Cursor's shape and inactive cursor choices: a letter under a
//  magnified cursor, drawn with the user's theme and cursor settings.
//

import SwiftUI

/// Three letters with the cursor on the middle one.
private struct CursorMagnifier: View {
    let look: CursorStageLook
    /// Nil draws no cursor.
    let style: CursorStyle?
    var opacity = 1.0
    /// A faded block leaves its letter alone.
    var invertsText = true

    private static let letters = ["r", "s", "h"]
    private static let fontSize: CGFloat = 25

    var body: some View {
        let cell = CGSize(width: Self.fontSize * CursorStageLayout.advance, height: Self.fontSize * CursorStageLayout.lineHeight)
        let middle = CGRect(x: cell.width, y: 0, width: cell.width, height: cell.height)
        let colors = look.cursorColors(on: look.foreground)
        // A cell is about 40 pixels tall in the terminal, so the pixel
        // adjustments are magnified with it.
        let shape = style.map {
            var look = look
            look.style = $0
            return look.cursorShape(in: middle, displayScale: 40 / cell.height)
        }

        ZStack(alignment: .topLeading) {
            if look.shadow, let shape { CursorStageShadow(shape: shape, cursor: colors.cursor, opacity: opacity) }
            ForEach(Self.letters.indices, id: \.self) { index in
                letter(index, look.foreground, cell: cell)
            }
            if let shape {
                shape.path.fill(colors.cursor.color(opacity))
                if style == .block, invertsText {
                    letter(1, colors.text, cell: cell).mask(alignment: .topLeading) { shape.path }
                }
            }
        }
        .frame(width: cell.width * CGFloat(Self.letters.count), height: cell.height, alignment: .topLeading)
    }

    private func letter(_ index: Int, _ color: PreviewRGB, cell: CGSize) -> some View {
        Text(verbatim: Self.letters[index])
            .font(.system(size: Self.fontSize, design: .monospaced))
            .foregroundStyle(color.color())
            .fixedSize()
            .frame(width: cell.width, height: cell.height)
            .offset(x: CGFloat(index) * cell.width)
    }
}

/// A terminal swatch over its name, ringed when selected.
private struct CursorChoiceTile<Preview: View>: View {
    let title: String
    let look: CursorStageLook
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let preview: Preview

    @Environment(\.sheetThemeColors) private var sheetThemeColors

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: 62)
                    .background(look.background.color(), in: shape)
                    .overlay {
                        shape.strokeBorder(isSelected ? CursorTileChrome.accent(sheetThemeColors) : Color.primary.opacity(0.14),
                                           lineWidth: isSelected ? 2 : 1)
                    }
                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(CursorTileChrome.accent(sheetThemeColors)) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(CursorTilePressStyle())
        .hoverEffect(.lift)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct CursorShapeGrid: View {
    let look: CursorStageLook
    let selection: CursorStyle
    let select: (CursorStyle) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicTypeSize.isAccessibilitySize ? 2 : 3)
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(CursorStyle.allCases, id: \.self) { style in
                CursorChoiceTile(title: style.displayName, look: look, isSelected: selection == style) {
                    select(style)
                } preview: {
                    CursorMagnifier(look: look, style: style, opacity: look.cursorOpacity)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct CursorInactiveGrid: View {
    let look: CursorStageLook
    let selection: CursorInactiveStyle
    let select: (CursorInactiveStyle) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicTypeSize.isAccessibilitySize ? 2 : 4)
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(CursorInactiveStyle.allCases, id: \.self) { style in
                CursorChoiceTile(title: style.displayName, look: look, isSelected: selection == style) {
                    select(style)
                } preview: {
                    switch style {
                    case .hollow: CursorMagnifier(look: look, style: .blockHollow)
                    case .faded: CursorMagnifier(look: look, style: look.style, opacity: look.cursorOpacity * 0.45, invertsText: false)
                    case .underline: CursorMagnifier(look: look, style: .underline)
                    case .hidden: CursorMagnifier(look: look, style: nil)
                    }
                }
            }
        }
    }
}
