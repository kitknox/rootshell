//
//  ThemeRoomPainter+Loft.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawObservationTower(_ c: inout GraphicsContext, x: Double, base: Double) {
        let orange = PreviewRGB(1, 0.34, 0.1).mix(p.red, 0.26)
        let steel = night ? orange : orange.mix(.black, 0.24)
        let deck = night ? lampLight : p.trim.mix(.black, 0.5)
        if night { glow(&c, pt(x, base - 27), 22, orange, 0.37) }

        // Tapering trusses with a narrower waist above the main deck.
        let truss = [(13.0, 0.0), (8, 10), (5, 18), (3.4, 26), (2.2, 32), (1.2, 39)]
        var rails = Path(), braces = Path()
        for (a, b) in zip(truss, truss.dropFirst()) {
            for side in [-1.0, 1.0] {
                let foot = pt(x + side * a.0, base - a.1)
                rails.move(to: foot)
                rails.addLine(to: pt(x + side * b.0, base - b.1))
                braces.move(to: foot)
                braces.addLine(to: pt(x - side * b.0, base - b.1))
            }
            braces.move(to: pt(x - b.0, base - b.1))
            braces.addLine(to: pt(x + b.0, base - b.1))
        }
        c.stroke(rails, with: solid(steel), lineWidth: 1.3)
        c.stroke(braces, with: solid(steel), lineWidth: 0.75)
        c.fill(Path(CGRect(x: x - 0.72, y: base - 51, width: 1.44, height: 12)), with: solid(steel))
        for (h, width) in [(25.0, 12.0), (39, 6), (45, 1.6)] {
            let band = CGRect(x: x - width / 2, y: base - h, width: width, height: 2.5)
            c.fill(rounded(band, 0.4), with: vertical([deck, .white, steel], band.minY, band.maxY))
        }
        if night {
            let beacon = pt(x, base - 51)
            let brightness = reduceMotion ? 0.6 : 0.5 + 0.44 * cos(time * 3)
            glow(&c, beacon, 4, orange, brightness)
            c.fill(circle(beacon, 0.8), with: solid(lampLight))
            let lift = reduceMotion ? 0 : cos(time * 0.52)
            c.fill(circle(pt(x, base - 31 - 5 * lift), 0.85), with: solid(.white))
        }
    }

    func drawGitPoster(_ art: inout GraphicsContext, _ frame: CGRect) {
        let base = p.background.mix(.black, night ? 0.2 : 0.05)
        art.fill(Path(frame), with: solid(base))
        art.translateBy(x: frame.midX, y: frame.midY)
        if room.feature == .github {
            // Seven rows, with the latest activity scanning across the week.
            let active = reduceMotion ? 8 : Int(fract(time / 8) * 77)
            var cells = Array(repeating: Path(), count: 5)
            for column in 0..<11 {
                for day in 0..<7 {
                    let i = column * 7 + day
                    let level = active == i ? 4 : max(0, Int(hash(i, 4) * 6) - 2)
                    let r = CGRect(x: Double(column) * 4.2 - 22.7, y: Double(day) * 4.2 - 14.3, width: 3.4, height: 3.4)
                    cells[level].addPath(rounded(r, 0.65))
                }
            }
            for (index, cell) in cells.enumerated() {
                let tone = index == 4 ? p.yellow : p.green
                art.fill(cell, with: solid(tone, [0.14, 0.46, 0.7, 1, 1][index]))
            }
        } else {
            drawCommitGraph(&art, base: base)
        }
    }

    func drawCommitGraph(_ art: inout GraphicsContext, base: PreviewRGB) {
        var branch = Path()
        branch.move(to: pt(-16, 6))
        branch.addCurve(to: pt(-6, -7), control1: pt(-10, 6), control2: pt(-13, -7))
        branch.addLine(to: pt(6, -7))
        branch.addCurve(to: pt(16, 6), control1: pt(13, -7), control2: pt(10, 6))
        let stroke = StrokeStyle(lineWidth: 2.2, lineCap: .round)
        art.stroke(branch, with: solid(p.magenta), style: stroke)
        art.fill(rounded(CGRect(x: -21, y: 5, width: 42, height: 2.2), 1), with: solid(p.green))
        let points = [pt(-16, 6), pt(-6, -7), pt(0, 6), pt(6, -7), pt(16, 6)]
        for (i, point) in points.enumerated() {
            let tone = i.isMultiple(of: 2) ? p.green : p.magenta
            art.fill(circle(point, 3), with: solid(base))
            art.stroke(circle(point, 3), with: solid(tone), lineWidth: 1.8)
            if reduceMotion ? i == 4 : Int(fract(time / 5) * 5) == i {
                art.fill(circle(point, 1.6), with: solid(p.foreground))
            }
        }
    }

    func drawBlueprint(_ art: inout GraphicsContext, _ frame: CGRect) {
        let paper = p.blue.mix(PreviewRGB(0.05, 0.28, 0.67), 0.65)
        art.fill(Path(frame), with: vertical([paper, paper.mix(.black, 0.36)], frame.minY, frame.maxY))
        var grid = Path()
        for i in 0...12 {
            let n = Double(i) * 4
            grid.move(to: pt(frame.minX + n, frame.minY))
            grid.addLine(to: pt(frame.minX + n, frame.maxY))
            grid.move(to: pt(frame.minX, frame.minY + n))
            grid.addLine(to: pt(frame.maxX, frame.minY + n))
        }
        art.stroke(grid, with: solid(.white, 0.35), lineWidth: 0.55)
        let center = pt(frame.midX, frame.midY)
        art.stroke(circle(center, 15), with: solid(.white, 0.8), lineWidth: 0.6)
        art.stroke(rounded(frame.insetBy(dx: 11, dy: 5), 7), with: solid(.white), lineWidth: 1.2)
        let hash = hashPath(center: center, size: 15)
        art.stroke(hash, with: solid(.white, 0.38), lineWidth: 1.4)
        let built = reduceMotion ? 1 : min(1, fract(time / 9) * 4)
        art.stroke(hash.trimmedPath(from: 0, to: built), with: solid(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}
