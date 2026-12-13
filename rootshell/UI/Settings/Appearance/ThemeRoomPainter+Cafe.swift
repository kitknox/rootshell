//
//  ThemeRoomPainter+Cafe.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    var cafeFabric: PreviewRGB {
        switch room.feature {
        case .mocha: p.magenta.mix(p.red, 0.18)
        case .frappe: p.cyan
        case .macchiato: p.yellow.mix(p.red, 0.45)
        default: p.green.mix(p.cyan, 0.28)
        }
    }

    private var enamel: PreviewRGB {
        switch room.feature {
        case .frappe: p.blue
        case .latte: p.cyan
        case .macchiato: p.magenta
        default: p.red
        }
    }

    private var cream: PreviewRGB { PreviewRGB(1, 0.94, 0.83) }
    private var roast: PreviewRGB { PreviewRGB(0.29, 0.14, 0.08) }

    func drawCafeFront(_ c: inout GraphicsContext) {
        // A chalk drawing that matches the house special.
        let sign = CGRect(x: 68, y: 14, width: 64, height: 38)
        wallShadow(&c, sign, radius: 4)
        c.fill(rounded(sign, 3), with: vertical([p.wood.mix(.white, 0.2), p.wood], 14, 52))
        c.fill(rounded(sign.insetBy(dx: 2.4, dy: 2.4), 1), with: solid(PreviewRGB(0.09, 0.17, 0.16)))
        c.stroke(rounded(sign.insetBy(dx: 4.5, dy: 4.5), 1), with: solid(cream, 0.48),
                 style: StrokeStyle(lineWidth: 0.6, dash: [2, 1.6]))
        var logo = c
        logo.translateBy(x: 100, y: 45)
        logo.scaleBy(x: 1.36, y: 1.36)
        drawHouseDrink(&logo, x: 0, top: 0, sign: true)
        for side in [-1.0, 1.0] {
            let x = 100 + 19 * side
            let size = reduceMotion ? 3 : 3 + 0.75 * sin(time * 2.2 + side)
            c.fill(spark(at: pt(x, 31), size: size), with: solid(cream))
            c.fill(spark(at: pt(x - side * 2, 39), size: 1.6), with: solid(enamel))
        }

        // Woven scallops, piping, and a rolled seam where the fabric turns.
        let trim = enamel.mix(p.wood, 0.28)
        for i in Int(floor(span.lowerBound / 21))...Int(ceil(span.upperBound / 21)) {
            let x = Double(i) * 21
            let tone = i.isMultiple(of: 2) ? trim : cream.mix(p.wood, 0.12)
            let stripe = rounded(CGRect(x: x - 0.1, y: ceiling - 12, width: 21.2, height: 21 - ceiling), 9)
            c.fill(stripe.offsetBy(dx: 0, dy: 2.8), with: solid(.black, 0.25))
            c.fill(stripe, with: vertical([tone.mix(.black, 0.35), tone, tone.mix(.black, 0.22)], ceiling, 9))
            c.stroke(stripe.offsetBy(dx: 0, dy: -2), with: solid(cream, 0.38), lineWidth: 0.6)
        }
        c.fill(Path(CGRect(x: span.lowerBound, y: -6, width: span.upperBound - span.lowerBound, height: 4)),
               with: verticalFade(.black, [0, 0.19, 0], -6, -2))
    }

    func drawCoffeeBar(_ c: inout GraphicsContext) {
        let wood = p.wood.mix(roast, 0.38)
        groundShadow(&c, x: 56, y: 120, width: 110, height: 9)
        c.fill(rounded(CGRect(x: 11, y: 83, width: 91, height: 37), 2),
               with: vertical([wood.mix(.black, 0.58), wood, wood.mix(.black, 0.44)], 83, 120))
        var grooves = Path()
        for i in 0..<22 {
            grooves.addRect(CGRect(x: 13 + Double(i) * 4, y: 87, width: 1.4, height: 29))
        }
        c.fill(grooves, with: solid(.black, 0.32))
        c.fill(grooves.offsetBy(dx: 1.4, dy: 0), with: solid(cream, 0.12))
        c.fill(Path(CGRect(x: 11, y: 116, width: 91, height: 2)), with: solid(brass))
        guard !isReflection else { return }
        let counter = CGRect(x: 8, y: 80, width: 97, height: 6)
        c.fill(rounded(counter, 1.8), with: vertical([cream, cream.mix(wood, 0.44), wood], 80, 86))
        c.fill(Path(CGRect(x: 11, y: 86, width: 91, height: 8)), with: verticalFade(lampLight, [0.38, 0], 86, 94))
        if room.feature == .bakery || room.feature == .latte {
            drawBouquet(&c, CGRect(x: 12, y: 39, width: 45, height: 44))
            drawPastries(&c, x: 57, y: 55, width: 44)
        } else if room.feature == .frappe {
            drawBlender(&c)
            drawCupStack(&c, x: 81, y: 80)
        } else {
            drawEspressoMachine(&c)
        }
        drawPastries(&c, x: 54, y: 89, width: 44)
    }

    private func drawBlender(_ c: inout GraphicsContext) {
        let base = CGRect(x: 21, y: 62, width: 29, height: 18)
        c.fill(rounded(base, 4), with: horizontal([enamel, enamel.mix(.black, 0.4)], 21, 50))
        volume(&c, rounded(base, 4), in: base)
        c.fill(circle(pt(35.5, 71), 5), with: solid(cream))
        var dial = c
        pivot(&dial, at: pt(35.5, 71), degrees: 25 + impulse(at: 35) * 60)
        dial.fill(rounded(CGRect(x: 34.5, y: 67, width: 2, height: 5), 1), with: solid(roast))
        let jar = poly([pt(19, 31), pt(52, 31), pt(45, 62), pt(26, 62)])
        c.stroke(rounded(CGRect(x: 44, y: 36, width: 15, height: 17), 5), with: solid(cream, 0.7), lineWidth: 3)
        c.fill(jar, with: solid(p.cyan, 0.22))
        var liquid = c
        liquid.clip(to: jar)
        let spin = reduceMotion ? 0 : 2 * cos(time * 4)
        liquid.fill(poly([pt(18, 39 + spin), pt(35, 44), pt(53, 39 - spin), pt(53, 63), pt(18, 63)]),
                    with: vertical([cream, cream.mix(roast, 0.49), roast], 39, 66))
        for i in 0..<8 {
            let angle = Double(i) * 2.4 + (reduceMotion ? 0 : time * 3)
            liquid.fill(circle(pt(35 + 11 * cos(angle), 44 + 2 * Double(i) + sin(angle)), 1.3), with: solid(cream, 0.66))
        }
        c.stroke(jar, with: solid(cream, 0.86), lineWidth: 1.7)
        c.fill(rounded(CGRect(x: 17, y: 27, width: 37, height: 5), 2), with: solid(enamel))
        c.fill(rounded(CGRect(x: 30, y: 24, width: 11, height: 4), 1.8), with: solid(enamel))
    }

    private func drawCupStack(_ c: inout GraphicsContext, x: Double, y: Double) {
        for i in 0..<3 {
            let u = x + [0.0, -6, 6][i], v = y - (i == 0 ? 10 : 3)
            let glaze = i == 0 ? enamel : cream
            c.stroke(circle(pt(u + 5, v - 3), 2.5), with: solid(glaze), lineWidth: 1.2)
            c.fill(rounded(CGRect(x: u - 5, y: v - 7, width: 10, height: 7), 2),
                   with: horizontal([glaze, glaze.mix(.black, 0.27)], u - 5, u + 5))
            c.fill(Path(ellipseIn: CGRect(x: u - 5, y: v - 8, width: 10, height: 2)), with: solid(glaze.mix(.black, 0.4)))
        }
        c.fill(rounded(CGRect(x: x - 14, y: y - 3, width: 28, height: 3), 1.4), with: solid(cream))
    }

    private func drawEspressoMachine(_ c: inout GraphicsContext) {
        let body = CGRect(x: 14, y: 45, width: 44, height: 35)
        wallShadow(&c, body, radius: 5)
        c.fill(rounded(body, 5), with: horizontal([enamel.mix(.black, 0.34), enamel, enamel.mix(.black, 0.35)], 14, 58))
        volume(&c, rounded(body, 5), in: body)
        let steel = [cream, p.trim, cream.mix(.black, 0.45), cream]
        c.fill(rounded(CGRect(x: 17, y: 57, width: 38, height: 19), 2), with: solid(roast.mix(.black, 0.6)))
        c.fill(rounded(CGRect(x: 16, y: 75, width: 40, height: 3), 1), with: horizontal(steel, 16, 56))
        // Pressure gauge, its needle responding to the handle.
        c.fill(circle(pt(36, 51), 4.8), with: solid(brass))
        c.fill(circle(pt(36, 51), 3.7), with: solid(cream))
        var gauge = c
        pivot(&gauge, at: pt(36, 51), degrees: reduceMotion ? 0 : 20 * sin(time * 2) + impulse(at: 36) * 48)
        gauge.fill(poly([pt(35, 52), pt(37.4, 48), pt(37, 52)]), with: solid(roast))
        for x in [25.0, 47.0] {
            c.fill(circle(pt(x, 51), 1.8), with: solid(lampLight))
            c.fill(rounded(CGRect(x: x - 4, y: 57, width: 8, height: 5), 1), with: horizontal(steel, x - 4, x + 4))
            let u = x < 36 ? x - 12 : x + 1
            c.fill(rounded(CGRect(x: u, y: 59, width: 11, height: 2.6), 1.3), with: solid(brass))
            let pour = reduceMotion ? 0 : sin(time * 1.8 + x)
            if pour > 0 {
                c.fill(Path(CGRect(x: x - 0.7, y: 62, width: 1.4, height: 7)), with: solid(PreviewRGB(0.96, 0.55, 0.22), min(1, pour * 4)))
            }
            c.stroke(circle(pt(x + 5, 71), 2.5), with: solid(cream), lineWidth: 1.1)
            c.fill(rounded(CGRect(x: x - 5, y: 68, width: 10, height: 7), 2),
                   with: vertical([cream, cream.mix(brass, 0.45)], 68, 75))
        }
        if room.feature == .macchiato {
            // Bean hopper with a polished brass collar.
            let hopper = poly([pt(20, 22), pt(52, 22), pt(44, 44), pt(28, 44)])
            c.fill(hopper, with: vertical([p.cyan.mix(.black, 0.4), roast, roast], 22, 32))
            for i in 0..<20 {
                let y = 27 + hash(i, 41) * 15
                let x = 36 + (hash(i, 42) - 0.5) * (22 - (y - 27) * 0.7)
                c.fill(Path(ellipseIn: CGRect(x: x - 2, y: y, width: 4, height: 2.8)), with: solid(brass, 0.57))
            }
            c.stroke(hopper, with: solid(cream, 0.55), lineWidth: 1.5)
            c.fill(rounded(CGRect(x: 18, y: 20, width: 36, height: 4), 1.5), with: solid(brass))
        } else {
            drawCupStack(&c, x: 35, y: 45)
        }
        drawCupStack(&c, x: 81, y: 80)
    }

    private func drawPastries(_ c: inout GraphicsContext, x: Double, y: Double, width: Double) {
        let box = CGRect(x: x, y: y, width: width, height: 25)
        let shape = rounded(box, 2)
        c.fill(shape, with: vertical([roast, roast.mix(.black, 0.65)], y, y + 25))
        for row in 0...1 {
            let v = y + 11 + Double(row) * 11
            c.fill(Path(CGRect(x: x + 1, y: v - 9, width: width - 2, height: 9)),
                   with: verticalFade(lampLight, [0.66, 0.09, 0], v - 9, v))
            c.fill(Path(CGRect(x: x + 1, y: v, width: width - 2, height: 1.3)), with: solid(brass))
            for i in 0...2 {
                let u = x + 9 + Double(i) * 13
                let dough = PreviewRGB(0.91, 0.55, 0.2)
                if (y < 80) == (row == 0) {
                    let icing = [p.red, p.magenta, p.cyan][i].mix(cream, 0.47)
                    c.fill(rounded(CGRect(x: u - 5, y: v - 5, width: 10, height: 5), 1), with: solid(dough))
                    c.fill(rounded(CGRect(x: u - 5, y: v - 6, width: 10, height: 2.5), 1), with: solid(icing))
                    c.fill(circle(pt(u, v - 6.4), 1.7), with: solid(p.red))
                } else {
                    for j in -1...1 {
                        let cx = u + Double(j) * 3
                        let r = CGRect(x: cx - 2.6, y: v - (j == 0 ? 6 : 4.5), width: 5.2, height: 5)
                        c.fill(rounded(r, 2), with: horizontal([dough.mix(cream, 0.61), dough, dough.mix(roast, 0.45)], r.minX, r.maxX))
                    }
                }
            }
        }
        c.stroke(shape, with: solid(brass), lineWidth: 1.6)
        c.fill(poly([pt(x + 4, y + 1), pt(x + 16, y + 1), pt(x + 9, y + 24), pt(x + 1, y + 24)]), with: solid(.white, 0.14))
    }

    func drawHouseDrink(_ c: inout GraphicsContext, x: Double, top: Double, sign: Bool = false) {
        let glaze = sign ? cream : enamel
        let iced = room.feature == .frappe
        let rim = top - (iced ? 14 : 11)
        let bowl = CGRect(x: x - 7, y: rim, width: 14, height: top - rim)
        if !sign {
            softEllipse(&c, CGRect(x: x - 11, y: top - 2, width: 23, height: 5), .black, 0.55)
        }
        if iced || room.feature == .macchiato {
            let glass = poly([pt(x - 6, rim), pt(x + 6, rim), pt(x + 4.5, top), pt(x - 4.5, top)])
            c.fill(glass, with: vertical([roast, brass, cream, cream, roast], rim, top))
            c.stroke(glass, with: solid(cream), lineWidth: 1.1)
            if !iced {
                var drizzle = Path()
                drizzle.addLines([pt(x - 4, rim + 4), pt(x + 4, rim + 3), pt(x - 3, rim + 7), pt(x + 3, rim + 6)])
                c.stroke(drizzle, with: solid(roast, 0.75), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            }
            if iced {
                c.fill(poly([pt(x + 1, rim + 1), pt(x + 5, rim - 5), pt(x + 7, rim - 5), pt(x + 3, rim + 1)]), with: solid(p.red))
            }
        } else {
            c.stroke(circle(pt(x + 7.5, rim + 5), 3.5), with: solid(glaze), lineWidth: 1.6)
            c.fill(rounded(bowl, 4.5), with: horizontal([glaze.mix(.white, 0.36), glaze, glaze.mix(.black, 0.3)], x - 7, x + 7))
            c.fill(Path(ellipseIn: CGRect(x: x - 10, y: top - 1, width: 20, height: 2.2)), with: solid(cream))
            // Eyes and ears on the porcelain.
            let ink = sign ? roast : cream
            for side in [-1.0, 1.0] {
                c.fill(circle(pt(x + side * 2.3, rim + 5.5), 0.85), with: solid(ink))
                c.fill(poly([pt(x + side * 6.8, rim + 3), pt(x + side * 6.5, rim - 2), pt(x + side * 3, rim + 1)]), with: solid(glaze))
            }
            c.fill(poly([pt(x - 1, rim + 7), pt(x + 1, rim + 7), pt(x, rim + 8.3)]), with: solid(ink))
        }
        c.fill(Path(ellipseIn: CGRect(x: x - 5.5, y: rim - 1.2, width: 11, height: 2.8)), with: solid(roast))
        if iced || room.feature == .mocha {
            for i in 0...2 {
                let w = 12.0 - Double(i) * 3
                let y = rim - 2 - Double(i) * 1.9
                c.fill(rounded(CGRect(x: x - w / 2, y: y, width: w, height: 3), 1.5),
                       with: vertical([cream, cream.mix(brass, 0.5)], y, y + 3))
            }
        } else {
            c.fill(Path(ellipseIn: CGRect(x: x - 3, y: rim - 0.7, width: 6, height: 1.4)), with: solid(cream))
        }
        if !iced && !sign { steam(&c, from: pt(x, rim - 3)) }
    }
}
