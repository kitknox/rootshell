//
//  ColorCubeArt.swift
//  rootshell
//
//  The flat artwork the Colors header is textured from: a terminal running
//  programs that use the theme's colors and the 256, and the theme's room.
//

import SwiftUI

nonisolated struct ColorCubeArtLayout: Equatable, Sendable {
    let terminal: CGRect
    let room: CGRect

    init(size: CGSize) {
        terminal = CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.84)
        room = CGRect(x: 0, y: size.height * 0.84, width: size.width, height: size.height * 0.16)
    }
}

nonisolated struct ColorCubeTerminal {
    enum Ink: Equatable { case background, foreground, index(Int) }

    struct Run {
        var text: String
        var ink: Ink
        var fill: Ink
        init(_ text: String, _ ink: Ink = .foreground, on fill: Ink = .background) { self.text = text; self.ink = ink; self.fill = fill }
    }

    struct State: Equatable, Sendable {
        /// Improve Text Contrast, and what it was before the light came across.
        var improves = true
        var improved = true
        /// How far the light has crossed, 0...1.
        var sweep = 1.0
        /// Falls to nothing behind the open chart, so no words show between its blocks.
        var brightness = 1.0
        /// The server whose tint is showing.
        var host: String?
    }

    static let columns = 28

    let palette: TerminalPalette
    let state: State

    /// A test run in the sixteen colors nearly every program uses, and a diff in two of the 256.
    /// White on a colored bar and gray asides are what most themes, dark or light, make hard to read.
    private var rows: [[Run]] {
        let prompt = state.host.map { [Run(" \($0) ", .index(15), on: .index(4))] }
            ?? [Run(" ~/site ", .index(15), on: .index(4)), Run(" main ", .index(15), on: .index(2))]
        return [
            prompt + [Run(" npm test")],
            [Run(" PASS ", .index(15), on: .index(2)), Run(" api.test", .index(6)), Run("   5 ms", .index(8))],
            [Run(" FAIL ", .index(15), on: .index(1)), Run(" login.test", .index(3)), Run(" 2 s", .index(8))],
            [Run("  // expected 200, got 500", .index(8))],
            [Run(" 13 -  retry(after: 30)", on: .index(52)), Run("", on: .index(52))],
            [Run(" 13 +  retry(after: 5)", on: .index(22)), Run("", on: .index(22))],
            prompt + [Run(" ls")],
            [Run(" EDIT ", .index(15), on: .index(5)), Run(" login.test ", .index(7), on: .index(8)), Run("", on: .index(8))],
        ]
    }

    private func color(_ ink: Ink) -> PreviewRGB {
        switch ink {
        case .background: palette.background
        case .foreground: palette.foreground
        case .index(let i): palette.colors[i]
        }
    }

    private static let inset = 11.0
    /// The screen's shape inside its frame.
    private static let aspect = ColorCubeScene.glassSize.width / ColorCubeScene.glassSize.height

    func draw(_ context: inout GraphicsContext, in rect: CGRect) {
        context.fill(Path(rect), with: .color(palette.background.color()))
        // Set at the screen's own shape, then stretched to fill the sheet.
        let width = 360.0, height = width / Self.aspect
        var sheet = context
        sheet.clip(to: Path(rect))
        sheet.translateBy(x: rect.minX, y: rect.minY)
        sheet.scaleBy(x: rect.width / width, y: rect.height / height)

        if state.improves == state.improved || state.sweep >= 1 {
            text(&sheet, width: width, height: height, improves: state.improves)
            return
        }
        // The light's edge leans the way the light does.
        let band = 46.0, lean = 60.0, x = -lean - band + (width + 2 * lean + 2 * band) * state.sweep
        func side(_ left: Double, _ right: Double) -> Path {
            Path { p in
                p.move(to: CGPoint(x: left + lean, y: 0)); p.addLine(to: CGPoint(x: right + lean, y: 0))
                p.addLine(to: CGPoint(x: right, y: height)); p.addLine(to: CGPoint(x: left, y: height)); p.closeSubpath()
            }
        }
        for (path, improves) in [(side(-900, x), state.improves), (side(x, 1400), state.improved)] {
            var half = sheet
            half.clip(to: path)
            text(&half, width: width, height: height, improves: improves)
        }
        let shine = palette.isLight ? PreviewRGB(1, 0.86, 0.55) : .white
        sheet.blendMode = palette.isLight ? .multiply : .plusLighter
        sheet.fill(side(x - band * 1.6, x + band * 0.4), with: .linearGradient(
            Gradient(stops: [.init(color: shine.color(0), location: 0), .init(color: shine.color(palette.isLight ? 0.75 : 0.42), location: 0.78), .init(color: shine.color(0), location: 1)]),
            startPoint: CGPoint(x: x + lean / 2 - band * 1.6, y: height / 2), endPoint: CGPoint(x: x + lean / 2 + band * 0.4, y: height / 2)))
    }

    private func text(_ sheet: inout GraphicsContext, width: Double, height: Double, improves: Bool) {
        sheet.fill(Path(CGRect(x: 0, y: 0, width: width, height: height)), with: .color(palette.background.color()))
        let rows = rows
        let probe = sheet.resolve(Text(verbatim: "M").font(.system(size: 100, weight: .medium, design: .monospaced))).measure(in: CGSize(width: 1000, height: 1000)).width / 100
        let fontSize = (width - 2 * Self.inset) / (Double(Self.columns) * probe)
        let font = Font.system(size: fontSize, weight: .medium, design: .monospaced)
        let advance = probe * fontSize
        let line = (height - 1.6 * Self.inset) / Double(rows.count)
        for (row, runs) in rows.enumerated() {
            let y = 0.8 * Self.inset + line * Double(row)
            var column = 0
            for run in runs {
                let x = Self.inset + Double(column) * advance
                let fill = color(run.fill)
                // An empty run fills the rest of the line, edge to edge.
                let end = run.text.isEmpty ? width : x + Double(run.text.count) * advance
                if run.fill != .background {
                    sheet.fill(Path(CGRect(x: column == 0 ? 0 : x, y: y, width: end - (column == 0 ? 0 : x), height: line)), with: .color(palette.background.mix(fill, state.brightness).color()))
                }
                if !run.text.isEmpty {
                    let ink = improves ? TerminalPalette.readable(color(run.ink), on: fill) : color(run.ink)
                    sheet.draw(Text(verbatim: run.text).font(font).foregroundColor(palette.background.mix(ink, state.brightness).color()), at: CGPoint(x: x, y: y + line / 2), anchor: .leading)
                }
                column += run.text.count
            }
        }
    }
}
