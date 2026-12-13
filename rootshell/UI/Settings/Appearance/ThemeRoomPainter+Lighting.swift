//
//  ThemeRoomPainter+Lighting.swift
//  rootshell
//

import SwiftUI

/// A tap sends a ripple through the room, arriving at the nearest fixture first.
nonisolated struct ThemeRoomPulse {
    var location: CGPoint
    var age: Double

    func wave(at x: Double) -> Double {
        let t = age - abs(location.x - x) / 580
        guard t > 0, t < 0.8 else { return 0 }
        return sin(t * 18) * exp(-t * 5.5) * min(1, (0.8 - t) * 10)
    }
}

nonisolated extension ThemeRoomPainter {
    func spark(at center: CGPoint, size: Double) -> Path {
        var path = Path()
        for i in 0..<8 {
            let a = Double(i) * .pi / 4
            let r = i.isMultiple(of: 2) ? size : size * 0.3
            let point = pt(center.x + cos(a) * r * 0.78, center.y + sin(a) * r)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    func drawSparks(_ c: inout GraphicsContext) {
        guard let pulse, pulse.age > 0, pulse.age < 0.8 else { return }
        let t = pulse.age / 0.8
        let underwater = room.underwater
        glow(&c, pulse.location, 30, underwater ? windowLight : lampLight, 0.28 * pow(1 - t, 3))
        for index in 0..<12 {
            let a = Double(index) * .pi / 6 + hash(index, 4) * 0.5
            let reach = (12 + hash(index, 5) * 27) * (1 - pow(1 - t, 4))
            let rise = underwater ? -42 * t : 24 * t * t
            let center = pt(pulse.location.x + cos(a) * reach, pulse.location.y + sin(a) * reach + rise)
            let size = (2 + hash(index, 6) * 3.5) * sin(sqrt(t) * .pi)
            let color = p.ansi[1 + index % 6]
            if underwater {
                var bubble = c
                bubble.opacity *= 1 - t * t
                bubble.stroke(circle(center, size), with: solid(windowLight.mix(.white, 0.6)), lineWidth: 0.9)
                bubble.fill(circle(pt(center.x - size * 0.3, center.y - size * 0.4), size * 0.26), with: solid(.white))
            } else if room.feature == .vinyl && index.isMultiple(of: 2) {
                var note = c
                note.translateBy(x: center.x, y: center.y - t * 35)
                note.rotate(by: .degrees(15 * sin(a + t * 5)))
                note.fill(Path(ellipseIn: CGRect(x: -size, y: 0, width: size, height: size * 0.8)), with: solid(lampLight))
                note.fill(Path(CGRect(x: -size * 0.25, y: -size, width: size * 0.25, height: size * 1.5)), with: solid(lampLight))
                note.fill(poly([pt(0, -size), pt(size * 0.68, -size * 0.2), pt(0, -size * 0.54)]), with: solid(lampLight))
            } else if room.style == .garden {
                var petal = c
                petal.translateBy(x: center.x, y: center.y)
                petal.rotate(by: .radians(a + 4 * t))
                let dye = room.feature == .conservatory || room.feature == .bamboo ? p.green : p.red
                petal.fill(Path(ellipseIn: CGRect(x: -size * 0.55, y: -size, width: size * 1.1, height: size * 2)),
                           with: vertical([dye.mix(.white, 0.8), dye], -size, size))
            } else if room.style == .cafe && index.isMultiple(of: 2) {
                var heart = c
                heart.translateBy(x: center.x, y: center.y - t * 27)
                heart.scaleBy(x: size, y: size)
                var outline = Path()
                outline.move(to: pt(0, 1))
                outline.addCurve(to: pt(0, -0.54), control1: pt(-2.1, -0.45), control2: pt(-0.7, -1.55))
                outline.addCurve(to: pt(0, 1), control1: pt(0.7, -1.55), control2: pt(2.1, -0.45))
                heart.fill(outline, with: solid(p.red))
                heart.stroke(outline, with: solid(.white, 0.82), lineWidth: 0.16)
            } else if room.style == .arcade || room.style == .machineRoom {
                let pixel = CGRect(x: center.x - size * 0.6, y: center.y - size * 0.6, width: size * 1.2, height: size * 1.2)
                c.fill(Path(pixel), with: solid(color.mix(.white, 0.22)))
                glow(&c, center, size * 2.2, color, 0.48)
            } else {
                c.fill(spark(at: center, size: size), with: solid(color))
                c.fill(spark(at: center, size: size * 0.54), with: solid(.white, 0.92))
                if night { glow(&c, center, size * 2.2, color, 0.48) }
            }
        }
    }

    /// Six ANSI accents repeated along a pair of scallops. Each bulb hangs
    /// vertically from the wire, including on the steep ends of the curve.
    func drawGarland(_ c: inout GraphicsContext) {
        let colors = [p.red, p.yellow, p.green, p.cyan, p.blue, p.magenta]
        let top = ceiling + 3
        let sag = min(19, (8 - top) * 0.58)
        let wire = brass.mix(.black, 0.5)
        let hooks = [span.lowerBound - 2, 164, span.upperBound + 2]
        for (start, end) in zip(hooks, hooks.dropFirst()) {
            let width = end - start
            let count = max(1, Int(width / 16))
            var strand = Path()
            strand.move(to: pt(start, top))
            strand.addQuadCurve(to: pt(end, top), control: pt(start + width / 2, top + 2 * sag))
            c.stroke(strand.offsetBy(dx: 0, dy: 1), with: solid(.black, 0.15), lineWidth: 0.8)
            c.stroke(strand, with: solid(wire), lineWidth: 0.65)
            for index in 0..<count {
                let t = (Double(index) + 0.5) / Double(count)
                let x = start + width * t, y = top + 4 * sag * t * (1 - t)
                let light = colors[index % colors.count]
                let bulb = pt(x, y + 3.2)
                let wave = pulse?.wave(at: x) ?? 0
                let intensity = (reduceMotion ? 1 : 0.84 + 0.16 * sin(time * 1.7 + x / 27)) + abs(wave)
                c.fill(rounded(CGRect(x: x - 0.85, y: y - 0.3, width: 1.7, height: 2.4), 0.5), with: solid(wire))
                c.fill(circle(bulb, 1.75 + wave), with: solid(light))
                c.fill(circle(pt(x - 0.4, y + 2.8), 0.75), with: solid(.white, night ? 0.95 : 0.6))
                if night {
                    glow(&c, bulb, 10, light, 0.37 * intensity)
                    glow(&c, bulb, 4, light.mix(.white, 0.2), 0.54 * intensity)
                }
            }
        }
    }

    /// A ceramic hanging pot with three trailing vines of different lengths.
    func drawHangingPlant(_ c: inout GraphicsContext, x: Double = 337) {
        var basket = c
        let top = ceiling + 2
        let green = p.green.mix(PreviewRGB(0.13, 0.55, 0.32), 0.42)
        wallShade(&c, CGRect(x: x - 17, y: 25, width: 32, height: 30), opacity: 0.2)
        basket.translateBy(x: x, y: top)
        basket.rotate(by: .degrees(reduceMotion ? 0 : sin(time * 0.86) * 1.2 - impulse(at: x) * 4))
        basket.translateBy(x: 0, y: 33 - top)
        var cords = Path()
        cords.move(to: pt(0, top - 33))
        cords.addLine(to: pt(0, -22))
        cords.addLine(to: pt(-8, 1))
        cords.move(to: pt(0, -22))
        cords.addLine(to: pt(8, 1))
        basket.stroke(cords, with: solid(brass), lineWidth: 0.65)
        basket.stroke(circle(pt(0, -22), 1.4), with: solid(brass), lineWidth: 0.8)
        let pot = p.yellow.mix(PreviewRGB(0.93, 0.54, 0.34), 0.64)
        var bowl = Path()
        bowl.move(to: pt(-8.5, 0))
        bowl.addCurve(to: pt(8.5, 0), control1: pt(-8, 15), control2: pt(8, 15))
        bowl.closeSubpath()
        basket.fill(bowl, with: horizontal([pot.mix(.white, 0.4), pot, pot.mix(.black, 0.5)], -8, 8))
        basket.fill(rounded(CGRect(x: -9, y: -1, width: 18, height: 3.5), 1), with: horizontal([pot.mix(.white, 0.6), pot], -9, 9))
        for (index, count) in [8, 4, 11].enumerated() {
            var vine = basket
            vine.translateBy(x: Double(index - 1) * 6.6, y: -6 + Double(index % 2) * -2)
            let phase = Double(index) * 2
            var last = CGPoint.zero
            for step in 0..<count {
                let t = Double(step)
                let gust = reduceMotion ? 0 : sin(time * 1.3 + phase - t * 0.2) * t * 0.14
                let node = pt(1.5 * sin(t * 0.72 + phase) + gust, t * 3.2)
                var stem = Path()
                stem.move(to: last)
                stem.addLine(to: node)
                vine.stroke(stem, with: solid(green.mix(.black, 0.4)), lineWidth: 0.65)
                last = node
                var leaf = vine
                leaf.translateBy(x: node.x, y: node.y)
                leaf.rotate(by: .degrees((step.isMultiple(of: 2) ? 1 : -1) * (step < 2 ? 115 : 42)))
                let size = 1 - t * 0.043
                leaf.scaleBy(x: size, y: size)
                let color = green.mix(.black, hash(step, index) * 0.46)
                var blade = Path()
                blade.move(to: .zero)
                blade.addQuadCurve(to: pt(0, 7.4), control: pt(5.3, 1.2))
                blade.addQuadCurve(to: .zero, control: pt(-4.5, 2.2))
                leaf.fill(blade, with: horizontal([color.mix(.white, 0.22), color, color.mix(.black, 0.28)], -2, 2))
            }
        }
    }
}
