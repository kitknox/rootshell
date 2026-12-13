//
//  ThemeRoomPainter+Electronics.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawDigitalRain(_ c: inout GraphicsContext, _ wall: CGRect) {
        // Batch the strokes into four depths. Resolving text per character
        // here would cost hundreds of font lookups on a wide preview.
        let phosphor = p.green.mix(p.cyan, 0.16)
        var streams = Array(repeating: Path(), count: 4)
        for column in 0..<Int(wall.width / 8) {
            let x = wall.minX + Double(column) * 8
            let speed = 0.09 + hash(column, 6) * 0.14
            let y = ceiling + fract(time * speed + hash(column, 7)) * (wall.height + 66)
            for row in 0..<11 {
                let v = y - Double(row) * 6
                guard v < floorY - 4, v > ceiling else { continue }
                let depth = row == 0 ? 0 : 1 + row / 4
                switch Int(hash(column, row) * 4) {
                case 0: streams[depth].addRect(CGRect(x: x, y: v, width: 2.5, height: 3.6))
                case 1:
                    streams[depth].move(to: pt(x, v + 1))
                    streams[depth].addLine(to: pt(x + 1.6, v))
                    streams[depth].addLine(to: pt(x + 1.6, v + 3.6))
                case 2:
                    streams[depth].move(to: pt(x, v))
                    streams[depth].addLine(to: pt(x + 2.6, v))
                    streams[depth].addLine(to: pt(x + 0.8, v + 3.6))
                default:
                    streams[depth].move(to: pt(x, v + 0.4))
                    streams[depth].addLine(to: pt(x + 2.5, v + 3.6))
                    streams[depth].move(to: pt(x + 2.5, v + 0.4))
                    streams[depth].addLine(to: pt(x, v + 3.6))
                }
            }
        }
        for (i, path) in streams.enumerated() {
            let tone = i == 0 ? phosphor.mix(.white, 0.52) : phosphor
            c.stroke(path, with: solid(tone, [1, 0.62, 0.36, 0.18][i]), lineWidth: i == 0 ? 1 : 0.7)
        }
    }

    func drawTapeDrives(_ c: inout GraphicsContext, _ wall: CGRect) {
        let steel = p.trim.mix(PreviewRGB(0.45, 0.48, 0.5), 0.52)
        let panel = steel.mix(.black, 0.72)
        let metal = steel.mix(.white, 0.6)
        let t = reduceMotion ? 0.0 : time
        for i in 0...1 {
            let x = 136 + Double(i) * 106
            let housing = CGRect(x: x, y: 1, width: 102, height: wall.maxY)
            c.fill(rounded(housing, 4), with: horizontal([metal, steel, steel.mix(.black, 0.5)], x, x + 102))
            c.fill(rounded(housing.insetBy(dx: 4, dy: 5), 3), with: solid(panel))
            for j in 0...1 {
                let u = x + 29 + Double(j) * 44
                var reel = c
                reel.translateBy(x: u, y: 31)
                let speed = 0.9 + Double(i) * 0.5
                reel.rotate(by: .radians((t * speed).truncatingRemainder(dividingBy: 2 * .pi)))
                reel.fill(circle(.zero, 20), with: solid(metal))
                reel.fill(circle(.zero, 18.5), with: solid(steel))
                for k in 0...5 {
                    let a = Double(k) * .pi / 3
                    reel.fill(circle(pt(12 * cos(a), 12 * sin(a)), 4.3), with: solid(panel))
                }
                reel.fill(circle(.zero, 6), with: solid(metal))
                reel.fill(circle(.zero, 3), with: solid(p.wood))
            }
            let strip = CGRect(x: x + 7, y: 56, width: 88, height: 13)
            c.fill(rounded(strip, 1), with: solid(steel))
            for j in 0..<10 {
                let bulb = pt(x + 13 + Double(j) * 8.4, 62)
                let on = sin(t * 3 + Double(j + i) * 2.6) > 0
                let light = j < 3 ? p.red : p.green
                c.fill(circle(bulb, 2.45), with: solid(on ? light : panel))
                if on { glow(&c, bulb, 6, light, 0.5) }
            }
            for j in 0..<5 {
                c.fill(rounded(CGRect(x: x + 11, y: 76 + Double(j) * 5, width: 80, height: 2), 1), with: solid(.black))
            }
        }
    }

    func drawNeonCity(_ c: inout GraphicsContext, _ wall: CGRect) {
        c.fill(Path(wall), with: vertical([p.background, p.magenta.mix(.black, 0.36), p.blue], ceiling, 108))
        var skyline = c
        let scale = wall.height / 62
        skyline.translateBy(x: wall.minX, y: wall.minY)
        skyline.scaleBy(x: scale, y: scale)
        let g = CGRect(x: 0, y: 0, width: wall.width / scale, height: 62)
        drawStars(&skyline, g, count: 38)
        drawCity(&skyline, g, haze: p.magenta)
        // Backlit strips and two signs extend above the near skyline.
        for (x, sign, tone) in [(232.0, "▶▶", p.cyan), (307, "01", p.magenta)] {
            let top = x == 232 ? 12.0 : 31
            let tower = CGRect(x: x - 18, y: top, width: 36, height: 109 - top)
            c.fill(Path(tower), with: solid(p.background.mix(.black, 0.76)))
            for u in [tower.minX + 2, tower.maxX - 3] {
                c.fill(Path(CGRect(x: u, y: top, width: 1.3, height: tower.height)), with: solid(tone))
            }
            let box = CGRect(x: x - 15, y: top + 4, width: 30, height: 18)
            c.stroke(rounded(box, 2), with: solid(tone), lineWidth: 1.4)
            glow(&c, pt(x, box.midY), 29, tone, 0.4)
            label(&c, sign, at: pt(x, box.midY), size: 11, weight: .heavy, color: tone.mix(.white, 0.45), design: .monospaced)
            for y in stride(from: top + 28, to: 104, by: 6) {
                c.fill(Path(CGRect(x: x - 11, y: y, width: 22, height: 2)), with: solid(tone, 0.5))
            }
        }
        drawRainOnGlass(&skyline, g)
    }
}
