//
//  ThemeRoomPainter+Arches.swift
//  rootshell
//
//  The three arched windows share one continuous view.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawGothicSky(_ c: inout GraphicsContext, _ g: CGRect) {
        let ink = p.background.mix(.black, 0.58)
        let dusk = p.magenta.mix(PreviewRGB(0.51, 0.14, 0.34), 0.58)
        c.fill(Path(g), with: vertical([ink, dusk, p.red], g.minY, g.maxY))
        drawStars(&c, g, count: 22)
        // The upper half of the right arch stays clear of the desk.
        let moon = pt(g.minX + g.width * 5 / 6, g.minY + 20)
        glow(&c, moon, 25, p.red, 0.65)
        c.fill(circle(moon, 10.5), with: vertical([p.red.mix(lampLight, 0.66), p.red], moon.y - 11, moon.y + 11))
        c.fill(ridge(g, height: 16, roll: 6, wave: 4, phase: 2), with: solid(ink, 0.6))
        let base = g.maxY - 4
        for (x, height, w) in [(-11.0, 24.0, 6.0), (0, 34, 9), (11, 20, 7)] {
            let u = g.midX + x, y = base - height
            c.fill(Path(CGRect(x: u - w / 2, y: y, width: w, height: height)), with: solid(ink))
            c.fill(poly([pt(u - w * 0.72, y), pt(u, y - w * 1.68), pt(u + w * 0.72, y)]), with: solid(ink))
            for j in 0...2 {
                let slit = CGRect(x: u - 0.9, y: y + Double(j) * 5 + 2, width: 1.8, height: 3.2)
                c.fill(rounded(slit, 0.9), with: solid(lampLight))
            }
        }
        c.fill(ridge(g, height: 8, roll: 4, wave: 2, phase: 4), with: solid(ink))
        for i in 0..<7 {
            let t = reduceMotion ? 0.0 : time
            let x = g.minX - 8 + (g.width + 16) * fract(t * 0.058 + hash(i, 82))
            let y = g.minY + 13 + hash(i, 81) * 22 + 3 * sin(t * 2.2 + Double(i))
            bat(&c, pt(x, y), 1.25 + hash(i, 83) * 1.9)
        }
        for i in 0...3 {
            let x = g.width * hash(i, 12) + (reduceMotion ? 0 : 14 * cos(time * 0.3 + Double(i)))
            softEllipse(&c, CGRect(x: x - 49, y: 31 + 4 * Double(i), width: 98, height: 8), .white, 0.14)
        }
    }

    func drawStainedGlass(_ c: inout GraphicsContext, _ g: CGRect, petals: Int) {
        let lead = p.background.mix(.black, 0.58)
        let tint = p.red.mix(p.magenta, 0.28)
        let glass = p.blue.mix(p.cyan, 0.36)
        c.fill(Path(g), with: vertical([lead, glass.mix(lead, 0.56), lead], g.minY, g.maxY))
        for i in 0...2 {
            var pane = c
            let x = g.minX + g.width * (Double(i) + 0.5) / 3
            let center = pt(x, g.minY + 23)
            pane.translateBy(x: center.x, y: center.y)
            let shine = reduceMotion ? 0.7 : 0.65 + 0.12 * sin(time * 0.86 + Double(i))
            glow(&pane, .zero, 24, tint, shine)
            for j in -3...3 {
                let u = Double(j) * 5
                let slit = rounded(CGRect(x: u - 2, y: 16, width: 4, height: 26), 2)
                pane.fill(slit, with: vertical([glass, tint.mix(lead, 0.48)], 16, 42))
                pane.stroke(slit, with: solid(lead), lineWidth: 0.7)
            }
            pane.fill(circle(.zero, 15), with: vertical([lead.mix(tint, 0.24), lead], -15, 15))
            pane.stroke(circle(.zero, 15), with: solid(lampLight, 0.5), lineWidth: 0.6)
            for j in 0..<petals {
                let w = 47 / Double(petals)
                let lobe = Path(ellipseIn: CGRect(x: -w / 2, y: -14, width: w, height: 11))
                let tone = (i + j).isMultiple(of: 2) ? glass : tint
                pane.fill(lobe, with: vertical([tone.mix(.white, 0.28), tone, tone.mix(lead, 0.6)], -14, -3))
                pane.stroke(lobe, with: solid(lead), lineWidth: 0.85)
                pane.fill(poly([pt(0, -13), pt(w * 0.24, -8), pt(0, -5), pt(-w * 0.24, -8)]),
                          with: solid(lead, 0.7))
                pane.rotate(by: .degrees(360 / Double(petals)))
            }
            pane.fill(circle(.zero, 3.1), with: solid(lampLight))
            pane.fill(spark(at: .zero, size: 2.8), with: solid(tint))
        }
    }

    func drawEclipse(_ c: inout GraphicsContext, _ g: CGRect, sky: PreviewRGB) {
        let sun = pt(g.midX, g.minY + 15.5)
        let gold = PreviewRGB(1, 0.76, 0.32).mix(p.yellow, 0.2)
        glow(&c, sun, 38, gold, 0.66)
        var corona = c
        corona.translateBy(x: sun.x, y: sun.y)
        let t = reduceMotion ? 0.0 : time
        corona.rotate(by: .degrees((t * 3).truncatingRemainder(dividingBy: 360)))
        var rays = Path()
        for i in 0..<32 {
            let a = Double(i) * .pi / 16
            let r = (i.isMultiple(of: 2) ? 17.0 : 13.0) + 1.5 * sin(Double(i) + t * 0.72)
            rays.move(to: pt(cos(a) * 10.8, sin(a) * 10.8))
            rays.addLine(to: pt(cos(a) * r, sin(a) * r))
        }
        corona.stroke(rays, with: solid(lampLight, 0.7), lineWidth: 0.75)
        c.fill(circle(sun, 10), with: vertical([lampLight, gold], sun.y - 10, sun.y + 10))
        let shadow = pt(sun.x - 1 - 1.8 * sin(t * 0.34), sun.y - 0.5)
        c.fill(circle(shadow, night ? 8.9 : 7.4), with: solid(sky.mix(.black, night ? 0.24 : 0.4)))
        c.fill(spark(at: pt(sun.x + 7.1, sun.y + 6.4), size: 3.8 + sin(t * 1.8)), with: solid(.white))
    }

    func drawOasis(_ c: inout GraphicsContext, _ g: CGRect) {
        let lake = CGRect(x: g.midX - 47, y: g.maxY - 14, width: 106, height: 21)
        c.fill(Path(ellipseIn: lake), with: vertical([p.cyan, p.blue.mix(.black, 0.28)], lake.minY, lake.maxY))
        for i in 0..<18 {
            let drift = reduceMotion ? 0 : sin(time + Double(i)) * 2.1
            let x = lake.midX + (hash(i, 17) - 0.5) * 78 + drift
            c.fill(rounded(CGRect(x: x, y: lake.minY + 3 + hash(i, 18) * 10, width: 6, height: 0.8), 0.4),
                   with: solid(lampLight, 0.57))
        }
        let green = p.green.mix(PreviewRGB(0.04, 0.16, 0.12), night ? 0.78 : 0.52)
        for side in [-1.0, 1.0] {
            var palm = c
            palm.translateBy(x: g.midX + 61 * side, y: g.maxY + 2)
            let k = side > 0 ? 1.0 : 0.75
            palm.scaleBy(x: -k * side, y: k)
            var trunk = Path()
            trunk.move(to: pt(-3, 0))
            trunk.addQuadCurve(to: pt(9, -39), control: pt(-3, -22))
            trunk.addQuadCurve(to: pt(3, 0), control: pt(1, -22))
            palm.fill(trunk, with: solid(p.wood.mix(.black, 0.5)))
            palm.translateBy(x: 9, y: -38)
            for i in 0..<8 {
                var frond = palm
                let breeze = reduceMotion ? 0 : sin(time * 1.3 + Double(i)) * 3
                let length = 0.7 + 0.35 * hash(i, 7)
                frond.scaleBy(x: i < 4 ? length : -length, y: length)
                frond.rotate(by: .degrees(Double(i % 4) * 32 - 45 + breeze))
                var leaf = Path()
                leaf.move(to: .zero)
                leaf.addQuadCurve(to: pt(18, 4), control: pt(9, -13))
                leaf.addLine(to: pt(12, 0))
                leaf.addLine(to: pt(11, -2.5))
                leaf.addLine(to: pt(10.6, -0.6))
                leaf.addQuadCurve(to: .zero, control: pt(4, -2.5))
                frond.fill(leaf, with: solid(green.mix(.black, 0.05 * Double(i))))
            }
        }
    }
}
