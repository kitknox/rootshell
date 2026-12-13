//
//  ThemeRoomPainter+Wallpaper.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawWallpaper(_ c: inout GraphicsContext, _ wall: CGRect) {
        switch room.feature {
        case .circuits:
            drawCircuitry(&c, wall)
        case .spectrum:
            // A wrap of diagonal screen-printed ribbons behind the monitor.
            for i in 0..<6 {
                let x = 146 + Double(i) * 13
                let stripe = poly([pt(x, ceiling), pt(x + 10, ceiling), pt(x - 90, 92), pt(x - 100, 92)])
                c.fill(stripe, with: verticalFade(p.ansi[1 + i], [0.14, 0.44, 0.19], ceiling, 92))
            }
        case .paper:
            var grid = Path()
            for x in stride(from: wall.minX, to: wall.maxX, by: 9) {
                grid.addRect(CGRect(x: x, y: ceiling, width: 0.6, height: 92 - ceiling))
            }
            for y in stride(from: 90.0, to: ceiling, by: -9) {
                grid.addRect(CGRect(x: wall.minX, y: y, width: wall.width, height: 0.6))
            }
            c.fill(grid, with: solid(p.blue, 0.28))
            c.fill(Path(CGRect(x: 63, y: ceiling, width: 1, height: 92 - ceiling)), with: solid(p.red, 0.42))
        case .damask:
            var leaves = Path()
            for row in 0...Int((90 - ceiling) / 18) {
                let y = 87 - Double(row) * 18
                for x in stride(from: wall.minX + (row.isMultiple(of: 2) ? 0 : 10), through: wall.maxX, by: 20) {
                    leaves.move(to: pt(x, y))
                    for side in [-1.0, 1.0] {
                        leaves.addQuadCurve(to: pt(x + 6 * side, y - 7), control: pt(x + 6 * side, y))
                        leaves.addQuadCurve(to: pt(x, y), control: pt(x, y - 6))
                    }
                    leaves.addEllipse(in: CGRect(x: x - 1.3, y: y - 11, width: 2.6, height: 4.8))
                }
            }
            c.fill(leaves, with: solid(p.magenta.mix(p.foreground, 0.37), 0.17))
        default:
            drawPinstripes(&c, wall)
        }
    }

    private func drawPinstripes(_ c: inout GraphicsContext, _ wall: CGRect) {
        let left = wall.minX, right = wall.maxX
        var stripes = Path(), pins = Path()
        var x = (left / 14).rounded(.down) * 14
        while x < right {
            stripes.addRect(CGRect(x: x, y: ceiling, width: 6, height: Self.wainscotTop - ceiling))
            pins.addRect(CGRect(x: x + 9.8, y: ceiling, width: 0.4, height: Self.wainscotTop - ceiling))
            x += 14
        }
        c.fill(stripes, with: solid(p.foreground, p.isLight ? 0.035 : 0.028))
        c.fill(pins, with: solid(p.foreground, p.isLight ? 0.05 : 0.04))
    }

    private func drawCircuitry(_ c: inout GraphicsContext, _ wall: CGRect) {
        let copper = p.cyan.mix(p.cursor, 0.54)
        let t = reduceMotion ? 0.0 : time
        for i in 0..<6 {
            let side = i.isMultiple(of: 2) ? 1.0 : -1.0
            let y = 27 + Double(i / 2) * 12
            let x = 96 + side * 42
            let end = side > 0 ? wall.maxX : wall.minX
            let height = Double(i / 2 - 1) * 15
            let start = pt(96 + 21 * side, y)
            let via = pt(x + 15 * side, y + height)
            var trace = Path()
            trace.addLines([start, pt(x, y), via, pt(end, via.y)])
            c.stroke(trace, with: solid(copper, 0.38), lineWidth: 1.25)
            c.fill(circle(via, 2.35), with: solid(p.background))
            c.stroke(circle(via, 2.35), with: solid(copper, 0.65), lineWidth: 1)
            let f = fract(t * 0.28 + hash(i, 25))
            let signal = trace.trimmedPath(from: max(0, f - 0.06), to: f)
            let tone = p.ansi[i + 1]
            c.stroke(signal, with: solid(tone, 0.26), lineWidth: 4)
            c.stroke(signal, with: solid(tone.mix(.white, 0.54)), lineWidth: 1.4)
        }
        let center = pt(96, 44)
        let radius = 31 + 4 * impulse(at: center.x)
        c.stroke(circle(center, radius), with: solid(copper, 0.42), style: StrokeStyle(lineWidth: 2.8, dash: [1, 3]))
    }
}
