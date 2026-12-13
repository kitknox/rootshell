//
//  ThemeRoomPainter+SideBays.swift
//  rootshell
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    /// Extend the architecture beyond the central 360 points in landscape.
    func drawSideBays(_ c: inout GraphicsContext) {
        guard span.lowerBound < -26, room.style != .arcade, room.style != .machineRoom else { return }
        let count = Int((-span.lowerBound + 78) / 104)
        for side in [-1.0, 1.0] {
            if room.style == .loft {
                drawCityExtension(&c, side: side)
                continue
            }
            for bay in 0..<count {
                let x = 180 + side * (246 + Double(bay) * 104)
                guard visible.overlaps((x - 46)...(x + 46)) else { continue }
                if !bay.isMultiple(of: 2) {
                    drawSconce(&c, x: x)
                    continue
                }
                switch room.style {
                case .cafe:
                    drawBistroTable(&c, x: x)
                case .adobe:
                    drawPottery(&c, x: x)
                case .garden:
                    var alcove = c
                    alcove.translateBy(x: x, y: 85)
                    alcove.scaleBy(x: 1.55, y: 1.55)
                    drawBouquet(&alcove, CGRect(x: -26, y: -42, width: 52, height: 46))
                    c.fill(rounded(CGRect(x: x - 27, y: 85, width: 54, height: 5), 1.5), with: solid(p.wood))
                    for dx in [-22.0, 18.0] {
                        c.fill(Path(CGRect(x: x + dx, y: 90, width: 4, height: 23)), with: solid(p.wood))
                    }
                case .castle:
                    let cloth = poly([pt(x - 25, 18), pt(x + 25, 18), pt(x + 25, 96), pt(x, 81), pt(x - 25, 96)])
                    c.fill(cloth, with: horizontal([p.red.mix(.black, 0.38), p.red, p.red.mix(.black, 0.35)], x - 25, x + 25))
                    c.stroke(cloth, with: solid(brass), lineWidth: 1.5)
                    c.fill(rounded(CGRect(x: x - 32, y: 16, width: 64, height: 4), 2), with: solid(brass))
                    c.fill(spark(at: pt(x, 51), size: 19), with: solid(lampLight))
                    c.fill(spark(at: pt(x, 51), size: 11), with: solid(p.wood))
                case .seaside:
                    drawWheel(&c, x: x)
                case .station:
                    drawInstrumentPanel(&c, x: x)
                default:
                    drawLibraryBay(&c, at: x, seed: bay * 141 + Int(side) * 5)
                }
            }
        }
    }

    private func drawSconce(_ c: inout GraphicsContext, x: Double) {
        let light = room.style == .station ? p.cyan : lampLight
        let plate = CGRect(x: x - 11, y: 34, width: 22, height: 28)
        wallShadow(&c, plate, radius: 4)
        c.fill(rounded(plate, 4), with: solid(p.trim.mix(.black, 0.52)))
        c.fill(rounded(CGRect(x: x - 6, y: 26, width: 12, height: 44), 6),
               with: horizontal([brass, light, brass], x - 6, x + 6))
        for y in [31.0, 62.0] {
            c.fill(rounded(CGRect(x: x - 8, y: y, width: 16, height: 3), 1.5), with: solid(brass))
        }
        spill(&c, pt(x, 48), 47, light, 0.38)
        softEllipse(&c, CGRect(x: x - 42, y: 100, width: 84, height: 18), light, 0.18)
    }

    private func drawBistroTable(_ c: inout GraphicsContext, x: Double) {
        let wood = p.wood.mix(.black, 0.16)
        for side in [-1.0, 1.0] {
            let u = x + side * 30
            c.fill(rounded(CGRect(x: u - 12, y: 81, width: 24, height: 22), 5), with: solid(wood))
            c.fill(rounded(CGRect(x: u - 11, y: 82, width: 22, height: 16), 4), with: solid(cafeFabric))
            for dx in [-9.0, 7.0] {
                c.fill(Path(CGRect(x: u + dx, y: 100, width: 2, height: 13)), with: solid(wood))
            }
        }
        c.fill(Path(CGRect(x: x - 2, y: 83, width: 4, height: 30)), with: solid(brass))
        c.fill(rounded(CGRect(x: x - 13, y: 110, width: 26, height: 3), 1.5), with: solid(brass))
        c.fill(rounded(CGRect(x: x - 25, y: 84, width: 50, height: 5), 2), with: solid(wood))
        drawHouseDrink(&c, x: x, top: 84)
        var lamp = c
        lamp.translateBy(x: x - 164, y: 0)
        drawPendant(&lamp)
    }

    private func drawPottery(_ c: inout GraphicsContext, x: Double) {
        for i in 0...1 {
            let u = x + (i == 0 ? -12 : 14)
            var pot = c
            pot.translateBy(x: u, y: floorY)
            if i == 1 { pot.scaleBy(x: 0.72, y: 0.62) }
            let clay = p.wood.mix(i == 0 ? p.red : p.yellow, 0.52)
            let green = p.green.mix(PreviewRGB(0.15, 0.35, 0.26), 0.54)
            for j in -2...2 {
                let angle = Double(j) * 0.48
                let h = 30 + hash(j, 4) * 18
                var leaf = Path()
                leaf.move(to: pt(0, -42))
                leaf.addQuadCurve(to: pt(h * sin(angle), -42 - h * cos(angle)), control: pt(-7, -56))
                leaf.addQuadCurve(to: pt(0, -42), control: pt(9, -53))
                pot.fill(leaf, with: solid(green.mix(.black, Double(j + 2) * 0.09)))
            }
            var jar = Path()
            jar.move(to: pt(-10, 0))
            jar.addCurve(to: pt(-11, -42), control1: pt(-33, -26), control2: pt(-11, -30))
            jar.addLine(to: pt(11, -42))
            jar.addCurve(to: pt(10, 0), control1: pt(11, -30), control2: pt(33, -26))
            pot.fill(jar, with: horizontal([clay.mix(.white, 0.33), clay, clay.mix(.black, 0.55)], -21, 21))
            pot.fill(rounded(CGRect(x: -13, y: -44, width: 26, height: 5), 2), with: solid(clay))
            for y in [-23.0, -17] {
                pot.fill(Path(CGRect(x: -18, y: y, width: 36, height: 2)), with: solid(lampLight, 0.78))
            }
        }
    }

    private func drawWheel(_ c: inout GraphicsContext, x: Double) {
        var wheel = c
        wheel.translateBy(x: x, y: 55)
        wheel.rotate(by: .degrees(reduceMotion ? 0 : sin(time * 0.48) * 6))
        for _ in 0..<8 {
            wheel.rotate(by: .degrees(45))
            wheel.fill(rounded(CGRect(x: -2, y: -37, width: 4, height: 38), 2), with: solid(p.wood))
            wheel.fill(circle(pt(0, -35), 2.8), with: solid(brass))
        }
        wheel.stroke(circle(.zero, 25), with: solid(p.wood), lineWidth: 6)
        wheel.stroke(circle(.zero, 25), with: solid(brass), lineWidth: 1)
        wheel.fill(circle(.zero, 7), with: solid(brass))
        wheel.fill(circle(.zero, 4), with: solid(p.wood))
    }

    private func drawInstrumentPanel(_ c: inout GraphicsContext, x: Double) {
        let frame = CGRect(x: x - 35, y: 17, width: 70, height: 78)
        c.fill(rounded(frame, 8), with: solid(p.trim))
        c.fill(rounded(frame.insetBy(dx: 3, dy: 3), 5), with: solid(p.background.mix(.black, 0.68)))
        let center = pt(x, 48)
        for r in [8.0, 15, 22] {
            c.stroke(circle(center, r), with: solid(p.cyan, 0.6), lineWidth: 0.65)
        }
        let a = reduceMotion ? 1 : time * 0.86
        let tip = pt(x + 22 * cos(a), 48 + 22 * sin(a))
        c.fill(poly([center, tip, pt(x + 21 * cos(a - 0.53), 48 + 21 * sin(a - 0.53))]), with: solid(p.cyan, 0.42))
        c.fill(circle(tip, 1.3), with: solid(lampLight))
        for i in 0..<6 {
            c.fill(rounded(CGRect(x: x - 26 + Double(i) * 9, y: 78, width: 7, height: 6), 1), with: solid(p.ansi[1 + i]))
        }
    }

    private func drawCityExtension(_ c: inout GraphicsContext, side: Double) {
        let left = side < 0 ? span.lowerBound : 382
        let width = -span.lowerBound - 22
        guard visible.overlaps(left...(left + width)) else { return }
        let frame = CGRect(x: left, y: ceiling + 7, width: width, height: 94 - ceiling)
        let steel = p.trim.mix(.black, 0.72)
        let top = night ? PreviewRGB(0.03, 0.05, 0.14).mix(p.blue, 0.1) : PreviewRGB(0.36, 0.66, 0.96).mix(p.blue, 0.2)
        let haze = night ? PreviewRGB(0.14, 0.18, 0.36).mix(p.blue, 0.15) : PreviewRGB(0.84, 0.93, 1)
        c.fill(Path(frame), with: vertical([top, haze], frame.minY, frame.maxY))
        var skyline = c
        skyline.clip(to: Path(frame))
        let scale = frame.height / 62
        skyline.translateBy(x: left, y: frame.minY)
        skyline.scaleBy(x: scale, y: scale)
        let g = CGRect(x: 0, y: 0, width: width / scale, height: 62)
        if room.feature == .tokyoStorm {
            skyline.fill(Path(g), with: verticalFade(p.cyan, [0, 0.35, 0.12], g.minY, g.maxY))
        }
        drawCity(&skyline, g, haze: haze, showLandmark: false)
        if room.feature == .tokyoStorm { drawRainOnGlass(&skyline, g) }
        for x in stride(from: left, to: left + width, by: 48) {
            c.fill(Path(CGRect(x: x, y: frame.minY, width: 3, height: frame.height)), with: solid(steel))
        }
        c.fill(Path(CGRect(x: left, y: 22, width: width, height: 2.5)), with: solid(steel))
        c.stroke(Path(frame), with: solid(steel), lineWidth: 6)
    }
}
