//
//  ThemeRoomPainter+Lodge.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawHearth(_ c: inout GraphicsContext) {
        let stone = p.trim.mix(p.wood, 0.34)
        let column = CGRect(x: 229, y: ceiling, width: 62, height: 113 - ceiling)
        c.fill(Path(column), with: solid(stone.mix(.black, 0.54)))
        var blocks = c
        blocks.clip(to: Path(column))
        var courses = [Path(), Path(), Path()]
        for i in 0...Int(column.height / 9) {
            let offset = i.isMultiple(of: 2) ? 0.0 : -10
            for j in 0...3 {
                let x = column.minX + offset + Double(j) * 21
                let y = column.maxY - Double(i + 1) * 9
                let tone = Int(hash(i, 51 + j) * 3)
                courses[tone].addPath(rounded(CGRect(x: x, y: y, width: 20, height: 8), 1.6))
            }
        }
        for (index, path) in courses.enumerated() {
            let tone = stone.mix(.white, Double(index) * 0.045)
            blocks.fill(path, with: horizontal([tone, tone.mix(.black, 0.28)], column.minX, column.maxX))
            blocks.stroke(path, with: solid(.white, 0.09), lineWidth: 0.65)
        }
        let mantel = CGRect(x: 224, y: 58, width: 72, height: 5)
        wallShadow(&c, mantel, radius: 2)
        c.fill(rounded(mantel, 1), with: vertical([p.wood.mix(.white, 0.32), p.wood, p.wood.mix(.black, 0.4)], 58, 63))
        let opening = rounded(CGRect(x: 237, y: 68, width: 46, height: 45), 8)
        let coal = PreviewRGB(0.1, 0.05, 0.055)
        let orange = PreviewRGB(1, 0.31, 0.055)
        c.stroke(opening, with: solid(coal, 0.45), lineWidth: 3)
        c.fill(opening, with: vertical([coal.mix(.black, 0.72), coal, orange.mix(.black, 0.35)], 68, 109))
        let t = reduceMotion ? 0.0 : time
        let flare = impulse(at: 260)
        var hearth = c
        hearth.clip(to: opening)
        for i in 0..<8 {
            let phase = Double(i) * 2.4 + t * (3.1 + hash(i, 18) * 3.6)
            let x = 241.5 + Double(i) * 5.2
            let h = 13 + 11 * sin(Double(i) * 0.46) + 4 * cos(phase) + 9 * flare
            let tip = pt(x + 3 * sin(phase), 105 - h)
            var tongue = Path()
            tongue.move(to: pt(x - 3, 106))
            tongue.addCurve(to: tip, control1: pt(x - 11, 97), control2: pt(x + 1, tip.y + 7))
            tongue.addCurve(to: pt(x + 3, 106), control1: pt(x + 6, tip.y + 8), control2: pt(x + 10, 97))
            hearth.fill(tongue, with: vertical([orange, PreviewRGB(1, 0.67, 0.14), lampLight], tip.y, 104))
        }
        for i in 0..<10 {
            let f = fract(t * 0.51 + hash(i, 21))
            let spark = pt(243 + 34 * hash(i, 13) + 2 * sin(f * 10), 98 - 31 * f)
            hearth.fill(circle(spark, (1 - f) * 0.95), with: solid(lampLight))
        }
        for side in [-1.0, 1.0] {
            var log = hearth
            log.translateBy(x: 260 + 16 * side, y: 102)
            log.rotate(by: .degrees(side > 0 ? 190 : -10))
            log.fill(rounded(CGRect(x: -2, y: -3.6, width: 25, height: 7.2), 3),
                     with: vertical([orange, coal, coal.mix(.black, 0.8)], -3.6, 3.6))
            log.fill(circle(.zero, 3.6), with: solid(p.wood))
            log.stroke(circle(.zero, 2), with: solid(coal, 0.6), lineWidth: 0.8)
        }
        c.fill(rounded(CGRect(x: 233, y: 106, width: 54, height: 7), 2),
               with: vertical([stone.mix(orange, 0.44), stone, stone.mix(.black, 0.55)], 106, 113))
        let flicker = 0.04 * sin(t * 6) + 0.025 * cos(t * 9)
        glow(&c, pt(260, 97), 42, orange, 0.36 + flicker + 0.1 * flare)
        softEllipse(&c, CGRect(x: 210, y: 108, width: 100, height: 23), orange, 0.28 + flicker)
    }

    func drawNorthernLights(_ c: inout GraphicsContext, _ g: CGRect) {
        // Short vertical shafts follow a wandering, folded edge.
        let drift = reduceMotion ? 0.0 : time * 0.37
        var lights = [Path(), Path(), Path()]
        for i in 0...Int(g.width / 1.7) {
            let x = Double(i) * 1.7
            let wave = sin(x * 0.075 + drift) * 4 + sin(x * 0.17 - drift) * 2.6
            let y = g.minY + 14 + wave + hash(i, 82) * 0.95
            let index = Int(hash(i, 80) * 3)
            lights[index].move(to: pt(g.minX + x, y))
            lights[index].addLine(to: pt(g.minX + x + 3, y - 17))
        }
        var veil = Path()
        for i in 0...Int(g.width) + 1 {
            let u = Double(i)
            let y = 14 + sin(u * 0.075 + drift) * 4 + sin(u * 0.17 - drift) * 2.6
            let point = pt(g.minX + u, g.minY + y)
            if i == 0 { veil.move(to: point) } else { veil.addLine(to: point) }
        }
        c.stroke(veil, with: solid(p.cyan, 0.24), lineWidth: 1.4)
        for (i, path) in lights.enumerated() {
            let ice = p.cyan.mix(PreviewRGB(0.2, 1, 0.68), 0.62)
            c.stroke(path, with: verticalFade(ice, [0, 0.11, 0.26 + 0.07 * Double(i)], g.minY, g.minY + 19), lineWidth: 1.9)
        }
    }

    func drawLookout(_ c: inout GraphicsContext, _ g: CGRect) {
        let gold = PreviewRGB(1, 0.76, 0.39).mix(p.yellow, 0.24)
        let haze = PreviewRGB(0.94, 0.35, 0.19).mix(p.red, 0.22)
        let ink = p.background.mix(PreviewRGB(0.21, 0.075, 0.16), 0.65)
        c.fill(Path(g), with: vertical([haze, gold, haze], g.minY, g.maxY))
        let sun = pt(g.minX + g.width * 0.61, g.minY + 18)
        glow(&c, sun, 20, lampLight, 0.7)
        c.fill(circle(sun, 9), with: solid(lampLight))
        for i in 0..<4 {
            let f = Double(i)
            let hills = ridge(g, height: 35 - f * 6, roll: 5, wave: 2.6 + f * 0.7, phase: f * 2)
            c.fill(hills, with: solid(haze.mix(ink, 0.12 + f * 0.18)))
        }
        var tower = c
        tower.translateBy(x: g.minX + g.width * 0.36, y: g.maxY - 13)
        var lattice = Path()
        for side in [-1.0, 1.0] {
            lattice.move(to: pt(8 * side, 3))
            lattice.addLine(to: pt(5 * side, -24))
            lattice.move(to: pt(7 * side, -1))
            lattice.addLine(to: pt(-6 * side, -12))
            lattice.addLine(to: pt(5 * side, -23))
        }
        tower.stroke(lattice, with: solid(ink), lineWidth: 1.6)
        tower.fill(Path(CGRect(x: -10, y: -25, width: 20, height: 2)), with: solid(ink))
        tower.fill(Path(CGRect(x: -7, y: -33, width: 14, height: 8)), with: solid(ink))
        for i in -1...1 {
            tower.fill(Path(CGRect(x: Double(i) * 4 - 1.6, y: -31, width: 3.2, height: 4)), with: solid(gold))
        }
        tower.fill(poly([pt(-10, -33), pt(0, -37), pt(10, -33)]), with: solid(ink))
        tower.fill(Path(CGRect(x: 5, y: -41, width: 0.9, height: 10)), with: solid(ink))
        c.fill(ridge(g, height: 10, roll: 3, wave: 4, phase: 2), with: solid(ink))
        for i in 0..<17 {
            let x = g.minX + Double(i) * g.width / 16
            let height = 12 + hash(i, 2) * (abs(x - g.midX) * 0.58)
            fir(&c, x: x, base: g.maxY + 2, height: height, color: ink)
        }
    }

    func drawStereo(_ c: inout GraphicsContext) {
        let walnut = p.wood.mix(PreviewRGB(0.51, 0.29, 0.12), 0.5)
        let black = PreviewRGB(0.09, 0.075, 0.085)
        let metal = brass.mix(.white, 0.4)
        let deck = CGRect(x: 226, y: 12, width: 68, height: 52)
        wallShadow(&c, deck, radius: 5)
        c.fill(rounded(deck, 4), with: horizontal([walnut, walnut.mix(.black, 0.36)], 226, 294))
        c.stroke(rounded(deck.insetBy(dx: 2, dy: 2), 2.5), with: solid(brass), lineWidth: 0.85)
        var vinyl = c
        vinyl.translateBy(x: 253, y: 38)
        if !reduceMotion { vinyl.rotate(by: .degrees((time * 170).truncatingRemainder(dividingBy: 360))) }
        vinyl.fill(circle(.zero, 22), with: solid(black))
        for r in stride(from: 9.0, to: 22, by: 1.65) {
            vinyl.stroke(circle(.zero, r), with: solid(.white, 0.2), lineWidth: 0.45)
        }
        vinyl.fill(circle(.zero, 7.6), with: solid(p.red))
        vinyl.fill(circle(pt(0, 3.7), 2.1), with: solid(p.yellow))
        vinyl.fill(circle(.zero, 1.3), with: solid(black))
        for side in [-1.0, 1.0] {
            c.fill(poly([pt(253, 38), pt(253 + 8 * side, 38 + 20 * side), pt(253 + 15 * side, 38 + 16 * side)]),
                   with: solid(.white, 0.13))
        }
        var arm = c
        pivot(&arm, at: pt(284, 24), degrees: 9 * impulse(at: 260))
        arm.fill(circle(pt(284, 24), 4), with: solid(black))
        var needle = Path()
        needle.addLines([pt(284, 23), pt(280, 39), pt(269, 49)])
        arm.stroke(needle, with: solid(metal), style: StrokeStyle(lineWidth: 2.1, lineJoin: .round))
        arm.fill(rounded(CGRect(x: 266, y: 47, width: 6, height: 4), 1), with: solid(p.yellow))
        let cabinet = CGRect(x: 226, y: 67, width: 68, height: 48)
        c.fill(rounded(cabinet, 3), with: vertical([walnut.mix(.white, 0.25), walnut, black], 67, 115))
        let beat = reduceMotion ? 0.5 : pow(max(0, cos(time * 10)), 3)
        for x in [244.0, 276.0] {
            c.fill(rounded(CGRect(x: x - 14, y: 81, width: 28, height: 31), 2), with: solid(black))
            c.fill(circle(pt(x, 96), 11.5), with: solid(walnut, 0.5))
            c.fill(circle(pt(x, 96), 10 + beat), with: vertical([black, black.mix(.white, 0.24), black], 86, 108))
            c.fill(circle(pt(x, 96), 4.5), with: solid(brass))
            c.fill(circle(pt(x, 95), 3.8), with: solid(black))
        }
        c.fill(rounded(CGRect(x: 235, y: 70, width: 50, height: 8), 1), with: solid(black))
        for i in 0..<16 {
            let x = 237 + Double(i) * 2.9
            let height = reduceMotion ? 2.8 : 1.4 + 3.6 * abs(sin(time * 5 + Double(i) * 0.73))
            c.fill(Path(CGRect(x: x, y: 76.6 - height, width: 1.8, height: height)), with: solid(i < 12 ? p.yellow : p.red))
        }
    }
}
