//
//  ThemeRoomPainter+Seaside.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawCabinLighting(_ c: inout GraphicsContext) {
        let steel = p.trim.mix(p.cyan, 0.21)
        for y in [ceiling + 7, ceiling + 14] where y < -14 {
            let pipe = CGRect(x: span.lowerBound, y: y, width: span.upperBound - span.lowerBound, height: 5)
            c.fill(Path(pipe), with: vertical([steel, steel.mix(.white, 0.34), steel.mix(.black, 0.66)], y, y + 5))
            for x in stride(from: span.lowerBound + 8, through: span.upperBound, by: 58) {
                c.fill(rounded(CGRect(x: x, y: y - 1, width: 5, height: 7), 1), with: solid(brass))
            }
        }
        for x in [192.0, 298] {
            let lamp = CGRect(x: x - 6, y: 7, width: 12, height: 6)
            c.fill(rounded(lamp.insetBy(dx: -2, dy: -2), 4), with: solid(steel))
            c.fill(rounded(lamp, 3), with: solid(windowLight))
            glow(&c, pt(x, 10), 17, windowLight, 0.57)
        }
        softEllipse(&c, CGRect(x: 143, y: 109, width: 206, height: 31), windowLight, 0.24)
    }

    func drawUnderwater(_ c: inout GraphicsContext, _ g: CGRect) {
        let deep = room.feature == .abyss
        let ink = PreviewRGB(0.01, 0.045, 0.13).mix(p.background, 0.15)
        let water = PreviewRGB(0.02, 0.45, 0.64).mix(p.blue, 0.24)
        let light = windowLight.mix(.white, 0.4)
        let t = reduceMotion ? 0.0 : time
        c.fill(Path(g), with: vertical([deep ? water : light, water.mix(ink, deep ? 0.78 : 0.16), ink], g.minY, g.maxY))
        for i in 0...5 {
            let u = g.minX + 13 * Double(i) + 4 * sin(0.45 * t + Double(i))
            let shaft = poly([pt(u, 0), pt(u + 6, 0), pt(u - 3, 52), pt(u - 17, 52)])
            c.fill(shaft, with: verticalFade(light, [0.26, 0], 0, 52))
        }
        if deep {
            for i in 0..<3 {
                let a = 1.32 * t + Double(i) * 2.3
                var jelly = c
                jelly.translateBy(x: 15 + Double(i) * 16 + 3 * sin(a * 0.37), y: [33, 16, 27][i] + 2 * cos(a))
                let size = [0.5, 0.76, 1.0][i]
                jelly.scaleBy(x: size, y: size)
                let violet = i == 1 ? p.magenta.mix(.white, 0.45) : light
                glow(&jelly, .zero, 17, violet, 0.48)
                for k in -2...2 {
                    let x = Double(k) * 2.5
                    var ribbon = Path()
                    ribbon.move(to: pt(x, 1))
                    ribbon.addCurve(to: pt(x + 2.5 * sin(a + x), 19 - abs(x)), control1: pt(x + 4 * cos(a), 5),
                                    control2: pt(x - 4 * sin(a), 10))
                    jelly.stroke(ribbon, with: verticalFade(violet, [1, 0.2], 0, 19), lineWidth: 1.1)
                }
                jelly.scaleBy(x: 1 + 0.12 * sin(a), y: 1 - 0.1 * sin(a))
                var bell = Path()
                bell.move(to: pt(-8, 2))
                bell.addCurve(to: pt(8, 2), control1: pt(-8, -12), control2: pt(8, -12))
                bell.addQuadCurve(to: pt(-8, 2), control: pt(0, -1))
                jelly.fill(bell, with: verticalFade(violet, [0.9, 0.26], -8, 2))
                jelly.stroke(bell, with: solid(violet, 0.9), lineWidth: 0.85)
            }
        } else {
            // Swim as a school. A tail beats more quickly than the body rises.
            for i in 0..<9 {
                let a = t * 1.3 + Double(i) * 1.7
                let lane = Double(i % 3)
                let offset = Double(i / 3) / 3 + lane * 0.15 + 0.04 * hash(i, 21)
                let x = g.minX + fract(offset + t * (0.049 + 0.004 * lane)) * (g.width + 20) - 10
                let y = g.minY + 15 + lane * 11 + 2 * sin(a)
                var fish = c
                fish.translateBy(x: x, y: y)
                let size = 0.47 + hash(i, 25) * 0.52
                fish.scaleBy(x: size, y: size)
                let tone = i.isMultiple(of: 3) ? p.red.mix(.white, 0.15) : lampLight
                let tail = -9 + sin(5 * a)
                fish.fill(poly([pt(tail, -3), pt(-3, 0), pt(tail, 3)]), with: solid(tone))
                fish.fill(Path(ellipseIn: CGRect(x: -5, y: -3, width: 10, height: 6)),
                          with: vertical([tone.mix(.white, 0.5), tone, tone.mix(water, 0.3)], -3, 3))
                fish.fill(circle(pt(2.6, -0.55), 0.79), with: solid(ink))
            }
        }
        c.fill(ridge(g, height: 7, roll: 4, wave: 3, phase: 4), with: solid(ink))
        for i in 0..<17 {
            let x = g.minX + 4 * Double(i)
            let y = g.maxY - 8 - 15 * hash(i, 36)
            let bend = 3 * sin(0.82 * t + Double(i) * 0.5)
            var kelp = Path()
            kelp.move(to: pt(x, g.maxY))
            kelp.addQuadCurve(to: pt(x + bend, y), control: pt(x - 4, y + 4))
            kelp.addQuadCurve(to: pt(x, g.maxY), control: pt(x + 2, y + 4))
            c.fill(kelp, with: solid(deep ? ink : p.green.mix(ink, 0.52)))
        }
        for i in 0..<16 {
            let f = fract(hash(i, 19) + t * 0.095)
            let u = g.minX + hash(i, 45) * g.width + sin(f * 15) * 2
            c.stroke(circle(pt(u, g.maxY - f * g.height), hash(i, 47) + 0.35), with: solid(light, 0.62), lineWidth: 0.48)
        }
    }
}
