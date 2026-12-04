//
//  ThemeRoomScene.swift
//  rootshell
//
//  The room at the top of Settings → Theme, painted in a theme's colors and
//  furnished from its name. Changing themes runs a paint roller across the
//  wall; old pieces drop out ahead of it and new ones pop in behind.
//

import SwiftUI

// MARK: - Palette

nonisolated struct ThemeRoomPalette: Equatable, Sendable {
    let background: PreviewRGB
    let foreground: PreviewRGB
    let cursor: PreviewRGB
    let ansi: [PreviewRGB]
    let isLight: Bool

    init(background: String, foreground: String, cursor: String, palette: [String]) {
        let bg = PreviewRGB(hex: background) ?? PreviewRGB(0.12, 0.12, 0.18)
        let fg = PreviewRGB(hex: foreground) ?? PreviewRGB(0.8, 0.84, 0.96)
        let fallback = [PreviewRGB(0.2, 0.2, 0.24), PreviewRGB(0.95, 0.45, 0.5), PreviewRGB(0.55, 0.85, 0.55),
                        PreviewRGB(0.98, 0.82, 0.5), PreviewRGB(0.5, 0.65, 0.98), PreviewRGB(0.85, 0.55, 0.95),
                        PreviewRGB(0.5, 0.85, 0.85), PreviewRGB(0.85, 0.85, 0.85)]
        self.background = bg
        self.foreground = fg
        self.cursor = PreviewRGB(hex: cursor) ?? fg
        self.ansi = (0..<8).map { index in
            index < palette.count ? (PreviewRGB(hex: palette[index]) ?? fallback[index]) : fallback[index]
        }
        self.isLight = bg.luminance > 0.5
    }

    var red: PreviewRGB { ansi[1] }
    var green: PreviewRGB { ansi[2] }
    var yellow: PreviewRGB { ansi[3] }
    var blue: PreviewRGB { ansi[4] }
    var magenta: PreviewRGB { ansi[5] }
    var cyan: PreviewRGB { ansi[6] }

    /// A step away from the wall, for trim and frames.
    var trim: PreviewRGB { isLight ? background.mix(.black, 0.12) : background.mix(foreground, 0.16) }
    var wood: PreviewRGB {
        yellow.mix(red, 0.35).mix(PreviewRGB(0.45, 0.3, 0.2), 0.5).mix(.black, isLight ? 0.05 : 0.3)
    }
}

/// One theme's room: its colors and its furnishings.
nonisolated struct ThemeRoomState: Equatable, Sendable {
    let palette: ThemeRoomPalette
    let room: ThemeRoom
}

// MARK: - Scene

nonisolated enum ThemeRoomScene {
    static let designWidth = 360.0
    static let designHeight = 150.0
    static let floorY = 113.0

    /// The wall art hanging above the sofa.
    static let artFrame = CGRect(x: 70, y: 24, width: 52, height: 40)
    /// The window's glass, inside its sash.
    static let windowGlass = CGRect(x: 208, y: 20, width: 80, height: 62)
    /// The header's theme name chip covers this much of the top-leading corner.
    static let chipClearance = CGSize(width: 180, height: 44)
    /// The art's top edge, picture frame included.
    private static let artTop = artFrame.minY - 3.4

    /// Design units to points: fills the height, trimming at most 15% off the sides.
    /// Shrinks further when that would hang the wall art under the name chip.
    static func scale(for size: CGSize) -> Double {
        let k = min(size.width / designWidth * 1.15, size.height / designHeight)
        let extra = (size.width / k - designWidth) / 2
        let artX = (artFrame.minX + extra) * k
        let artY = size.height - (designHeight - artTop) * k
        guard artX < chipClearance.width, artY < chipClearance.height else { return k }
        return max(0.1, min(k, (size.height - chipClearance.height) / (designHeight - artTop)))
    }

    /// The height at which a room `width` wide clears the name chip at full scale.
    static func heightClearingChip(width: Double) -> Double {
        width / designWidth * 1.15 * (designHeight - artTop) + chipClearance.height
    }

    /// How far to shift a frame of `size` up so a band of `band` points shows
    /// the middle of the room: the window, the art, and the top of the sofa.
    static func bandOffset(size: CGSize, band: Double) -> Double {
        guard size.width > 1, size.height > 1 else { return 0 }
        let k = scale(for: size)
        let focus = size.height - (designHeight - 62) * k
        return min(max(focus - band / 2, 0), size.height - band)
    }

    /// Draws `to`, with `from` still showing ahead of the roller while
    /// `progress` runs from 0 to 1.
    static func draw(_ context: inout GraphicsContext, size: CGSize, from: ThemeRoomState?, to: ThemeRoomState,
                     progress: Double, time: Double, reduceMotion: Bool) {
        guard size.width > 1, size.height > 1 else { return }
        // Tall frames trim a little off the sides and raise the ceiling; the
        // headroom above the original wall gets its own decor.
        let k = scale(for: size)
        let extra = (size.width / k - designWidth) / 2
        let ceiling = -(size.height / k - designHeight)
        var c = context
        c.translateBy(x: extra * k, y: size.height - designHeight * k)
        c.scaleBy(x: k, y: k)
        let span = (-extra - 2)...(designWidth + extra + 2)

        let painting = from != nil && progress < 1
        // The roller travels a little past both edges so it enters and leaves.
        let roller = span.lowerBound - 30 + (span.upperBound - span.lowerBound + 60) * progress

        if painting, let from {
            let old = ThemeRoomPainter(state: from, time: time, reduceMotion: reduceMotion, span: span, ceiling: ceiling) { x in
                PreviewKit.ease((x - roller) / 30)
            }
            let new = ThemeRoomPainter(state: to, time: time, reduceMotion: reduceMotion, span: span, ceiling: ceiling) { x in
                let t = min(max((roller - x) / 34, 0), 1)
                // A pop with a little overshoot.
                return t <= 0 ? 0 : 1 - pow(1 - t, 3) + 0.22 * sin(.pi * t)
            }
            // Walls, floor, and light split at the roller; furniture swaps whole.
            var oldSide = c
            oldSide.clip(to: Path(CGRect(x: roller, y: ceiling - 10, width: 2000, height: 400 - ceiling)))
            var newSide = c
            newSide.clip(to: Path(CGRect(x: -2000, y: ceiling - 10, width: roller + 2000, height: 400 - ceiling)))
            old.drawShell(&oldSide)
            new.drawShell(&newSide)
            old.drawPieces(&c)
            new.drawPieces(&c)
            old.drawLight(&oldSide)
            new.drawLight(&newSide)

            drawRoller(&c, x: roller, color: to.palette.background, span: span)
        } else {
            ThemeRoomPainter(state: to, time: time, reduceMotion: reduceMotion, span: span, ceiling: ceiling) { _ in 1 }.draw(&c)
        }
    }

    private static func drawRoller(_ c: inout GraphicsContext, x: Double, color: PreviewRGB, span: ClosedRange<Double>) {
        // Fresh paint just behind the roller, a touch glossier than dry.
        c.fill(Path(CGRect(x: x - 16, y: 0, width: 16, height: floorY)),
               with: .linearGradient(Gradient(colors: [.clear, color.mix(.white, 0.12).color(0.6)]),
                                     startPoint: CGPoint(x: x - 16, y: 0), endPoint: CGPoint(x: x, y: 0)))
        for (offset, length) in [(18.0, 10.0), (46.0, 16.0), (77.0, 7.0)] {
            let drip = CGRect(x: x - 9 - offset.truncatingRemainder(dividingBy: 7), y: offset, width: 2.2, height: length)
            c.fill(Path(roundedRect: drip, cornerRadius: 1.1), with: .color(color.mix(.white, 0.08).color()))
        }
        let sleeve = CGRect(x: x - 4, y: 6, width: 11, height: 100)
        c.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(0.35), radius: 3, x: 2, y: 1))
            layer.fill(Path(roundedRect: sleeve, cornerRadius: 5), with: .linearGradient(
                Gradient(colors: [color.mix(.white, 0.3).color(), color.color(), color.mix(.black, 0.25).color()]),
                startPoint: CGPoint(x: sleeve.minX, y: 0), endPoint: CGPoint(x: sleeve.maxX, y: 0)))
        }
        var frame = Path()
        frame.move(to: CGPoint(x: x + 7, y: 12))
        frame.addLine(to: CGPoint(x: x + 13, y: 12))
        frame.addLine(to: CGPoint(x: x + 13, y: 100))
        frame.addLine(to: CGPoint(x: x + 7, y: 100))
        frame.move(to: CGPoint(x: x + 13, y: 56))
        frame.addCurve(to: CGPoint(x: x + 30, y: 150), control1: CGPoint(x: x + 24, y: 70), control2: CGPoint(x: x + 22, y: 120))
        c.stroke(frame, with: .color(PreviewRGB(0.75, 0.77, 0.8).color()), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        var grip = Path()
        grip.move(to: CGPoint(x: x + 25, y: 118))
        grip.addLine(to: CGPoint(x: x + 31, y: 150))
        c.stroke(grip, with: .color(PreviewRGB(0.85, 0.3, 0.25).color()), style: StrokeStyle(lineWidth: 6, lineCap: .round))
    }
}
