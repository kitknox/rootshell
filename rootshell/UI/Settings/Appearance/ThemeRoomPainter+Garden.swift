//
//  ThemeRoomPainter+Garden.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawBlossomBranch(_ c: inout GraphicsContext, wood: PreviewRGB) {
        let blossom = p.red.mix(.white, 0.63)
        var branch = Path()
        branch.move(to: pt(0, 57))
        branch.addQuadCurve(to: pt(114, 10), control: pt(37, 6))
        branch.move(to: pt(39, 25))
        branch.addQuadCurve(to: pt(73, 45), control: pt(61, 26))
        c.stroke(branch, with: solid(wood), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        for i in 0..<80 {
            let t = hash(i, 16)
            let x = 14 + t * 98
            let y = 12 + pow(1 - t, 2) * 24 + (hash(i, 17) - 0.5) * 15
            c.fill(circle(pt(x, y), 1 + hash(i, 18) * 3), with: solid(blossom.mix(p.magenta, hash(i, 19) * 0.44)))
        }
        for i in 0..<12 {
            let fall = fract(time * 0.11 + hash(i, 20))
            let x = 34 + 87 * hash(i, 22) + 6 * sin(fall * 8 + Double(i))
            c.fill(Path(ellipseIn: CGRect(x: x, y: 18 + 72 * fall, width: 3, height: 1.7)), with: solid(blossom, 1 - fall))
        }
    }

    func drawGreenhouse(_ c: inout GraphicsContext, _ window: CGRect) {
        let frame = p.green.mix(.black, 0.73)
        var glazing = Path()
        for x in stride(from: 4.0, through: 191, by: 46) {
            glazing.addRect(CGRect(x: x, y: window.minY, width: 2.8, height: window.height))
        }
        glazing.addRect(CGRect(x: window.minX, y: 7, width: window.width, height: 3))
        glazing.addRect(CGRect(x: window.minX, y: 65, width: window.width, height: 2.5))
        c.fill(glazing.offsetBy(dx: 0.8, dy: 1), with: solid(lampLight, 0.32))
        c.fill(glazing, with: solid(frame))
        c.fill(Path(CGRect(x: window.minX, y: 89, width: window.width + 6, height: 6)),
               with: vertical([p.wood.mix(.white, 0.26), p.wood, frame], 89, 95))
        drawHangingPlant(&c, x: 32)
        drawHangingPlant(&c, x: 165)
        for i in 0...8 {
            let x = Double(i) * 22
            var frond = c
            frond.translateBy(x: x, y: 89)
            let bend = reduceMotion ? 0 : 4 * sin(time + Double(i))
            for j in 0...2 {
                var blade = frond
                blade.rotate(by: .degrees(bend + Double(j - 1) * 35))
                let h = 7 + hash(i, j) * 14
                var leaf = Path()
                leaf.move(to: .zero)
                leaf.addQuadCurve(to: pt(0, -h), control: pt(-6, -h * 0.7))
                leaf.addQuadCurve(to: .zero, control: pt(5, -h * 0.36))
                blade.fill(leaf, with: vertical([p.green.mix(p.yellow, hash(i, j) * 0.45), frame], -h, 0))
            }
        }
    }

    func drawRoseVines(_ c: inout GraphicsContext, window: CGRect) {
        let green = p.green.mix(PreviewRGB(0.08, 0.41, 0.24), 0.46)
        let rose = p.red.mix(PreviewRGB(0.98, 0.3, 0.42), 0.35)
        let origin = pt(window.midX, window.midY)
        c.stroke(circle(origin, 54), with: solid(green.mix(.black, 0.36)), lineWidth: 2)
        for i in 0..<33 {
            let a = 2.77 + 3.97 * Double(i) / 32
            let radial = 52 + 8 * hash(i, 20)
            var sprig = c
            sprig.translateBy(x: origin.x + radial * cos(a), y: origin.y + radial * sin(a))
            let breeze = reduceMotion ? 0 : 0.09 * sin(time * 1.1 + a * 3)
            sprig.rotate(by: .radians(a + breeze + hash(i, 26) * 2))
            for side in [-1.0, 1.0] {
                let leaf = Path(ellipseIn: CGRect(x: side * 5 - 6, y: -2.8, width: 12, height: 5.6))
                sprig.fill(leaf, with: solid(green.mix(.black, 0.22 + 0.15 * side)))
            }
            if [0, 1, 5, 8, 9, 11, 15, 19, 20, 26, 27, 30].contains(i) {
                let r = 3.4 + hash(i, 18) * 4.7
                sprig.fill(circle(.zero, r), with: vertical([rose.mix(.white, 0.42), rose.mix(.black, 0.35)], -r, r))
                for j in 0...3 {
                    sprig.rotate(by: .degrees(86))
                    var petal = Path()
                    let w = r * (0.94 - 0.18 * Double(j))
                    petal.move(to: pt(-w, 0))
                    petal.addCurve(to: pt(w * 0.63, -1), control1: pt(-w * 0.8, w * 1.6), control2: pt(w, w))
                    sprig.fill(petal, with: solid(rose.mix(.white, 0.13 * Double(j))))
                    sprig.stroke(petal, with: solid(.white, 0.55), lineWidth: 0.68)
                }
            }
        }
    }

    func drawBamboo(_ c: inout GraphicsContext) {
        let green = p.green.mix(PreviewRGB(0.24, 0.35, 0.15), 0.5)
        for i in 0...2 {
            var stalk = c
            stalk.translateBy(x: 6 + Double(i) * 11, y: floorY)
            let sway = reduceMotion ? 0 : sin(time * 0.8 + Double(i)) * 0.6
            stalk.rotate(by: .degrees(6 * Double(i - 1) + sway))
            let h = floorY - ceiling + 9
            stalk.fill(Path(CGRect(x: -3, y: -h, width: 6, height: h)),
                       with: horizontal([green.mix(.black, 0.48), green, green.mix(.black, 0.26)], -3, 3))
            for j in 0...Int(h / 23) {
                let y = -Double(j) * 23 - Double(i) * 9
                stalk.fill(rounded(CGRect(x: -3.6, y: y, width: 7.2, height: 2.5), 1), with: solid(green.mix(.black, 0.41)))
                if i == 2 || j.isMultiple(of: 2) {
                    for k in 0...2 {
                        var leaf = stalk
                        leaf.translateBy(x: 1, y: y)
                        leaf.rotate(by: .degrees(Double(k) * 32 - 35))
                        let w = 12 + hash(j, k) * 11
                        var blade = Path()
                        blade.move(to: .zero)
                        blade.addQuadCurve(to: pt(w, 0), control: pt(w * 0.6, -8))
                        blade.addQuadCurve(to: .zero, control: pt(w * 0.5, 0.7))
                        leaf.fill(blade, with: solid(green.mix(.black, 0.13 * Double(k))))
                    }
                }
            }
        }
    }

    func drawSurf(_ c: inout GraphicsContext, _ g: CGRect) {
        let blue = p.blue.mix(PreviewRGB(0.05, 0.26, 0.5), 0.6)
        let foam = p.cyan.mix(.white, 0.78)
        var crest = c
        let t = reduceMotion ? 0.0 : time
        crest.translateBy(x: g.minX + sin(t * 0.8) * 2, y: g.maxY + 2 * cos(t * 1.3))
        var swell = Path()
        swell.move(to: pt(-4, 6))
        swell.addCurve(to: pt(38, -31), control1: pt(12, -4), control2: pt(20, -44))
        swell.addQuadCurve(to: pt(24, -13), control: pt(17, -32))
        swell.addCurve(to: pt(70, -11), control1: pt(36, 0), control2: pt(50, -18))
        swell.addLine(to: pt(70, 6))
        crest.fill(swell, with: vertical([foam, blue, blue.mix(.black, 0.62)], -33, -4))
        crest.stroke(swell, with: solid(foam), lineWidth: 1.2)
        for i in 0..<3 {
            var rip = Path()
            let offset = Double(i) * 3.2
            rip.move(to: pt(-1 + offset, 1))
            rip.addCurve(to: pt(31 - offset, -31 + offset), control1: pt(15 + offset, -6),
                         control2: pt(18 + offset * 0.6, -35 + offset))
            crest.stroke(rip, with: solid(foam, 0.58), lineWidth: 0.85)
        }
        for i in 0..<18 {
            let f = fract(t * 0.55 + hash(i, 31))
            let x = 30 + hash(i, 32) * 8 + 10 * f
            let y = -32 - 8 * sin(f * .pi) + 12 * f + 4 * hash(i, 33)
            crest.fill(circle(pt(x, y), (1 - f) * 1.4), with: solid(foam, 1 - f))
        }
    }
}
