//
//  ThemeRoomPainter+Loft.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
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
