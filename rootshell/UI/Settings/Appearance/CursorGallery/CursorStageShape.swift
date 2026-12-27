//
//  CursorStageShape.swift
//  rootshell
//
//  Where a cursor is drawn in its cell. Mirrors GhosttyKit's
//  cursor_shape.zig, so previews match the terminal to the pixel.
//

import SwiftUI

struct CursorStageShape: Equatable {
    var style: CursorStyle
    var rect: CGRect
    var radius: CGFloat
    var thickness: CGFloat
    var cell: CGSize

    /// `thickness` and `height` are the user's pixel adjustments.
    init(style: CursorStyle, cell: CGRect, roundness: Double, thickness adjust: Int, height: Int, displayScale: CGFloat) {
        let scale = max(displayScale, 1)
        let pixel = 1 / scale
        self.style = style
        self.cell = cell.size

        // One pixel is too thin to round, so rounded and shaped cursors get more.
        let shaped = roundness > 0 || style == .corners || style == .ibeam
        var stroke = max(1, 1 + CGFloat(adjust))
        if shaped {
            // Outlines cross the letter in the cell, so they stay finer.
            let share: CGFloat = style == .blockHollow || style == .corners ? 0.06 : 0.09
            let base = max(2, (cell.height * scale * share).rounded())
            stroke = min(max(base + CGFloat(adjust), 1), max(1, (cell.width * scale / 2).rounded(.down)))
        }
        thickness = stroke * pixel

        let grow = CGFloat(height) * pixel
        let tall = CGRect(x: cell.minX, y: cell.minY - grow / 2, width: cell.width, height: max(cell.height + grow, pixel))
        switch style {
        case .block, .blockHollow, .corners:
            rect = tall
        case .bar, .ibeam:
            let serif = max(1, (cell.width * scale / 5).rounded(.down)) * pixel
            let width = style == .ibeam ? thickness + serif * 2 : thickness
            let shift = ((width * scale + 1) / 2).rounded(.down) * pixel
            rect = CGRect(x: tall.minX - shift, y: tall.minY, width: width, height: tall.height)
        case .underline:
            rect = CGRect(x: cell.minX, y: cell.maxY - thickness, width: cell.width, height: thickness)
        }

        let side = style == .ibeam ? thickness : min(rect.width, rect.height)
        radius = roundness * side / 2
    }

    var path: Path {
        let outer = Path(roundedRect: rect, cornerRadius: radius, style: .circular)
        switch style {
        case .block, .bar, .underline:
            return outer
        case .blockHollow, .corners:
            // A stroke thicker than half the cell leaves no hole.
            let hole = rect.insetBy(dx: thickness, dy: thickness)
            let outline = hole.isEmpty ? outer : outer.subtracting(
                Path(roundedRect: hole, cornerRadius: max(radius - thickness, 0), style: .circular))
            guard style == .corners else { return outline }
            let arm = CGSize(width: max(thickness * 1.75, cell.width * 0.32), height: max(thickness * 1.75, cell.height * 0.22))
            let gapX = max(rect.width / 2 - arm.width, 0.5) * 2
            let gapY = max(rect.height / 2 - arm.height, 0.5) * 2
            var cut = Path(CGRect(x: rect.midX - gapX / 2, y: rect.minY - 1, width: gapX, height: rect.height + 2))
            cut.addRect(CGRect(x: rect.minX - 1, y: rect.midY - gapY / 2, width: rect.width + 2, height: gapY))
            return outline.subtracting(cut)
        case .ibeam:
            var path = Path(roundedRect: CGRect(x: rect.midX - thickness / 2, y: rect.minY, width: thickness, height: rect.height),
                            cornerRadius: radius, style: .circular)
            for y in [rect.minY, rect.maxY - thickness] {
                path = path.union(Path(roundedRect: CGRect(x: rect.minX, y: y, width: rect.width, height: thickness),
                                       cornerRadius: radius, style: .circular))
            }
            return path
        }
    }
}

/// A cursor and its shadow, for drawing under or over a stage's text.
struct CursorStageShadow: View {
    let shape: CursorStageShape
    let cursor: PreviewRGB
    let opacity: Double

    var body: some View {
        let dark = cursor.luminance > 0.5
        let reach = max(shape.cell.height / 6, 1)
        ZStack {
            shape.path
                .fill((dark ? PreviewRGB.black : .white).color(opacity * 0.7))
                .blur(radius: reach / 2)
            // Left out under the cursor, or it would tint a translucent one.
            shape.path.fill(.black).blendMode(.destinationOut)
        }
        .compositingGroup()
    }
}
