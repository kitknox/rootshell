//
//  ThemeRoomPainter+Furniture.swift
//  rootshell
//
//  The sofa or desk in the middle of the room, and the side table.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    func drawCenter(_ c: inout GraphicsContext) {
        switch room.center {
        case .sofa:
            if room.style == .garden {
                drawDaybed(&c)
            } else {
                drawSofa(&c)
            }
        case .desk: drawDesk(&c, retro: false)
        case .retroDesk: drawDesk(&c, retro: true)
        }
    }

    // MARK: Sofa

    /// A low platform with a futon and loose cushions for the garden room.
    private func drawDaybed(_ c: inout GraphicsContext) {
        let wood = p.wood.mix(.black, 0.24)
        groundShadow(&c, x: 180, y: 120, width: 155, height: 8)
        for x in [122.0, 230.0] {
            c.fill(Path(CGRect(x: x, y: 112, width: 8, height: 8)), with: vertical([wood.mix(.black, 0.5), wood], 112, 120))
        }
        c.fill(rounded(CGRect(x: 113, y: 106, width: 134, height: 8), 1.4),
               with: vertical([wood.mix(.white, 0.28), wood, wood.mix(.black, 0.35)], 106, 114))
        guard !isReflection else { return }
        for (y, height, tone) in [(82.0, 21.0, p.blue), (97.0, 11.0, p.cyan)] {
            let r = CGRect(x: 117, y: y, width: 126, height: height)
            c.fill(rounded(r, 5), with: vertical([tone.mix(.white, 0.28), tone, tone.mix(.black, 0.38)], y, r.maxY))
            c.stroke(rounded(r.insetBy(dx: 1.2, dy: 1.2), 4), with: solid(.white, 0.4), style: StrokeStyle(lineWidth: 0.5, dash: [2, 1]))
        }
        for (x, color) in [(140.0, p.magenta), (161.0, p.yellow), (216.0, p.red)] {
            var cushion = c
            cushion.translateBy(x: x, y: 90 - impulse(at: x) * 4)
            cushion.rotate(by: .degrees(x == 140 ? -15 : 10))
            drawPillow(&cushion, color: color, striped: x == 161)
        }
    }

    private func drawSofa(_ c: inout GraphicsContext) {
        let dye = switch room.style {
        case .lodge: p.red.mix(p.wood, 0.46)
        case .cafe: cafeFabric
        case .castle: p.red.mix(p.magenta, 0.25)
        default: p.blue
        }
        let fabric = dye.mix(p.background, night ? 0.14 : 0.22).mix(.black, night ? 0.16 : 0.04)
        let hi = fabric.mix(.white, 0.28), lo = fabric.mix(.black, 0.42), deep = fabric.mix(.black, 0.68)
        let sheen = Color.white.opacity(night ? 0.08 : 0.24)
        let piping = Color.white.opacity(night ? 0.07 : 0.18)
        wallShade(&c, CGRect(x: 104, y: 64, width: 148, height: 54), opacity: night ? 0.26 : 0.13, core: 0.6)
        groundShadow(&c, x: 180, y: 119.8, width: 158, height: 9, opacity: 0.46)

        for x in [131.0, 226.8] {
            c.fill(Path(CGRect(x: x, y: 112, width: 2.2, height: 6.4)), with: solid(p.wood.mix(.black, 0.58)))
        }
        for x in [120.6, 236.0] {
            c.fill(poly([pt(x, 112.6), pt(x + 3.4, 112.6), pt(x + 2.6, 120), pt(x + 0.8, 120)]),
                   with: lit([p.wood.mix(.white, 0.06), p.wood.mix(.black, 0.45)], x, x + 3.4))
            c.fill(Path(CGRect(x: x + 0.75, y: 118.7, width: 1.9, height: 1.3)), with: solid(brass))
        }
        // The apron under the seat, in the cushions' shade.
        let apron = CGRect(x: 119, y: 104, width: 122, height: 10.6)
        c.fill(rounded(apron, 2.8), with: vertical([lo, deep], apron.minY, apron.maxY))
        c.fill(Path(CGRect(x: apron.minX + 3, y: apron.maxY - 1.3, width: apron.width - 6, height: 0.4)), with: .color(piping))
        // Nothing higher sits low enough to show in the floor.
        guard !isReflection else { return }

        // The back, then its three tufted cushions.
        let back = CGRect(x: 124, y: 74, width: 112, height: 32)
        c.fill(rounded(back, 9), with: vertical([fabric.mix(.white, 0.1), lo], back.minY, back.maxY))
        c.fill(rounded(CGRect(x: back.minX + 9, y: back.minY + 0.5, width: back.width - 18, height: 0.8), 0.4), with: .color(sheen))
        for index in 0..<3 {
            let cushion = CGRect(x: back.minX + 2.2 + Double(index) * 36, y: back.minY + 2.2, width: 35.6, height: 28)
            let shape = rounded(cushion, 7)
            c.fill(shape, with: vertical([hi, fabric, fabric.mix(.black, 0.14)], cushion.minY, cushion.maxY))
            volume(&c, shape, in: cushion, highlight: 0.26, shadow: 0.34)
            c.stroke(rounded(cushion.insetBy(dx: 1.1, dy: 1.1), 6), with: .color(piping), lineWidth: 0.35)
            // The button dimples the cover.
            let button = pt(cushion.midX, cushion.minY + 11)
            softEllipse(&c, CGRect(x: button.x - 4.4, y: button.y - 2.8, width: 8.8, height: 6.4), .black, 0.17)
            var folds = Path()
            for side in [-1.0, 1.0] {
                for dy in [-1.0, 1.0] {
                    folds.move(to: button)
                    folds.addQuadCurve(to: pt(button.x + side * 4.5, button.y + dy * 3),
                                       control: pt(button.x + side * 2, button.y + dy * 2.6))
                }
            }
            c.stroke(folds, with: solid(deep, 0.14), lineWidth: 0.55)
            c.stroke(folds.offsetBy(dx: 0, dy: 0.6), with: solid(hi, 0.23), lineWidth: 0.5)
            c.fill(circle(button, 0.95), with: solid(fabric.mix(.black, 0.22)))
            c.fill(circle(pt(button.x - 0.25, button.y - 0.3), 0.42), with: .color(sheen))
        }
        for gap in 1..<3 {
            let x = back.minX + 2 + Double(gap) * 36
            c.fill(Path(CGRect(x: x - 1.8, y: back.minY + 6, width: 3.6, height: 23)), with: horizontalFade(.black, [0, 0.2, 0], x - 1.8, x + 1.8))
        }

        // Two seat cushions: a lit top face rolling over a welt into the front.
        for index in 0..<2 {
            let seat = CGRect(x: 126.4 + Double(index) * 53.8, y: 97.4, width: 53.4, height: 12.8)
            let shape = rounded(seat, 4.2)
            c.fill(shape, with: .linearGradient(
                Gradient(stops: [.init(color: fabric.mix(.white, 0.3).color(), location: 0), .init(color: fabric.mix(.white, 0.15).color(), location: 0.3),
                                 .init(color: fabric.mix(.white, 0.02).color(), location: 0.38), .init(color: lo.color(), location: 1)]),
                startPoint: pt(0, seat.minY), endPoint: pt(0, seat.maxY)))
            volume(&c, shape, in: seat, highlight: 0.1, shadow: 0.14)
            var welt = Path()
            welt.move(to: pt(seat.minX + 2.6, seat.minY + 4.5))
            welt.addQuadCurve(to: pt(seat.maxX - 2.6, seat.minY + 4.5), control: pt(seat.midX, seat.minY + 5.4))
            c.stroke(welt, with: .color(.black.opacity(night ? 0.26 : 0.16)), style: StrokeStyle(lineWidth: 0.45, lineCap: .round))
            c.stroke(welt.offsetBy(dx: 0, dy: 0.5), with: .color(piping), style: StrokeStyle(lineWidth: 0.35, lineCap: .round))
            c.fill(rounded(CGRect(x: seat.minX + 4, y: seat.minY + 0.8, width: seat.width - 8, height: 1), 0.5), with: .color(sheen))
        }
        c.fill(Path(CGRect(x: 127, y: 97.4, width: 106, height: 4.2)), with: verticalFade(.black, [0.2, 0], 97.4, 101.6))
        c.fill(Path(CGRect(x: 178.2, y: 99, width: 3.6, height: 10.6)), with: horizontalFade(.black, [0, 0.2, 0], 178.2, 181.8))

        // Rolled arms with piped fronts, each shading the seat beside it.
        var upholstery = rounded(back, 9)
        upholstery.addPath(rounded(apron, 2.8))
        for (x, inner) in [(113.0, 127.0), (233.0, 233.0)] {
            let arm = CGRect(x: x, y: 86.4, width: 14, height: 28.6)
            let shape = rounded(arm, 6.6)
            let reach = inner < 180 ? 4.0 : -4.0
            c.fill(Path(CGRect(x: min(inner, inner + reach), y: 91, width: 4, height: 21)),
                   with: horizontalFade(.black, reach > 0 ? [0.22, 0] : [0, 0.22], min(inner, inner + reach), max(inner, inner + reach)))
            c.fill(shape, with: vertical([hi, fabric, lo], arm.minY, arm.maxY))
            volume(&c, shape, in: arm, highlight: 0.24, shadow: 0.4)
            c.stroke(rounded(arm.insetBy(dx: 2.2, dy: 2.2), 4.6), with: .color(piping), lineWidth: 0.45)
            c.stroke(rounded(arm.insetBy(dx: 2.75, dy: 2.75), 4.1), with: .color(.black.opacity(0.1)), lineWidth: 0.4)
            c.fill(rounded(CGRect(x: arm.minX + 3.6, y: arm.minY + 0.9, width: arm.width - 7.2, height: 1), 0.5), with: .color(sheen))
            upholstery.addPath(shape)
        }

        // The cloth's weave, fine enough to read as texture rather than lines.
        var cloth = c
        cloth.clip(to: upholstery)
        var warp = Path(), weft = Path()
        for x in stride(from: 112.0, to: 248, by: 1) {
            warp.move(to: pt(x, 74))
            warp.addLine(to: pt(x, 115))
        }
        for y in stride(from: 74.0, to: 115, by: 1) {
            weft.move(to: pt(112, y))
            weft.addLine(to: pt(248, y))
        }
        cloth.stroke(warp, with: .color(.white.opacity(night ? 0.014 : 0.03)), lineWidth: 0.3)
        cloth.stroke(weft, with: .color(.black.opacity(0.024)), lineWidth: 0.3)

        // Velvet catches a warm pool from above and a sliver of light from the window.
        cloth.fill(Path(CGRect(x: 112, y: 74, width: 136, height: 42)),
                   with: verticalFade(.black, [0, 0.04, 0.31], 74, 116))
        softEllipse(&cloth, CGRect(x: 213, y: 52, width: 58, height: 64), windowLight, 0.34)
        cloth.stroke(rounded(back, 9), with: verticalFade(windowLight, [0.54, 0], 74, 88), lineWidth: 1.7)
        for (index, x) in [144.0, 215.0].enumerated() {
            let left = index == 0
            let color = (left ? p.yellow : p.red).mix(p.background, 0.09)
            let tilt = (left ? -13.0 : 12.0) + 7 * impulse(at: x)
            softEllipse(&c, CGRect(x: x - 15, y: 96, width: 30, height: 8), .black, 0.52)
            var cushion = c
            cushion.translateBy(x: x, y: 89 - 2.4 * impulse(at: x))
            cushion.rotate(by: .degrees(tilt))
            drawPillow(&cushion, color: color, striped: left)
        }

        // A throw over the near arm, fringed.
        let wool = p.green.mix(p.cyan, 0.35).mix(p.background, 0.3)
        var throwPath = Path()
        throwPath.move(to: pt(115.6, 107.6))
        throwPath.addLine(to: pt(115.6, 91.4))
        throwPath.addCurve(to: pt(127.8, 92.6), control1: pt(115.8, 84.4), control2: pt(127.6, 83.6))
        throwPath.addLine(to: pt(127.8, 110.4))
        throwPath.closeSubpath()
        c.fill(throwPath.offsetBy(dx: 0.5, dy: 0.9), with: .color(.black.opacity(0.16)))
        c.fill(throwPath, with: vertical([wool.mix(.white, 0.22), wool, wool.mix(.black, 0.18)], 85.6, 110.4))
        var bands = c
        bands.clip(to: throwPath)
        for y in [90.4, 94.6, 102.4, 105.4] {
            bands.fill(Path(CGRect(x: 110, y: y, width: 20, height: 1.2)), with: .color(.white.opacity(0.26)))
        }
        bands.fill(Path(CGRect(x: 124.4, y: 84, width: 3.6, height: 27)), with: horizontalFade(.black, [0, 0.16], 124.4, 128))
        for i in 0..<5 {
            let x = 116 + Double(i) * 2.5
            bands.fill(Path(CGRect(x: x, y: 85, width: 2.5, height: 26)),
                       with: horizontalFade(.black, [0.23, 0, 0.12], x, x + 2.5))
        }
        var fringe = Path()
        for strand in 0..<8 {
            let fx = 116.4 + Double(strand) * 1.55
            let fy = 107.6 + (fx - 115.6) / 12.2 * 2.8
            fringe.move(to: pt(fx, fy))
            fringe.addLine(to: pt(fx - 0.3, fy + 2.4))
        }
        c.stroke(fringe, with: solid(wool.mix(.white, 0.25)), style: StrokeStyle(lineWidth: 0.6, lineCap: .round))
    }

    /// A plump cushion with turned corners and a stitched, patterned face.
    private func drawPillow(_ c: inout GraphicsContext, color: PreviewRGB, striped: Bool) {
        var seam = Path()
        seam.move(to: pt(-11, -10))
        seam.addQuadCurve(to: pt(11, -10), control: pt(0, -12))
        seam.addCurve(to: pt(11, 10), control1: pt(9, -6), control2: pt(14, 4))
        seam.addQuadCurve(to: pt(-11, 10), control: pt(0, 12))
        seam.addCurve(to: pt(-11, -10), control1: pt(-9, 6), control2: pt(-14, -4))
        seam.closeSubpath()
        c.fill(seam.offsetBy(dx: striped ? 2 : -2, dy: 1.8), with: solid(.black, 0.26))
        c.fill(seam, with: vertical([color.mix(.white, 0.34), color, color.mix(.black, 0.35)], -11, 11))
        var print = c
        print.clip(to: seam)
        var pattern = Path()
        for i in -2...2 {
            let f = Double(i) * 5
            if striped {
                pattern.move(to: pt(f, -11))
                pattern.addQuadCurve(to: pt(f, 11), control: pt(f * 1.35, 0))
            } else {
                for j in -2...2 {
                    let at = pt(f + (j.isMultiple(of: 2) ? 0 : 2.5), Double(j) * 4.4)
                    pattern.addPath(spark(at: at, size: 1.65))
                }
            }
        }
        if striped {
            print.stroke(pattern, with: solid(.white, 0.52), lineWidth: 2.1)
        } else {
            print.fill(pattern, with: solid(.white, 0.64))
        }
        volume(&c, seam, in: seam.boundingRect, highlight: 0.38, shadow: 0.35)
        c.stroke(seam, with: solid(color.mix(.black, 0.4)), lineWidth: 0.65)
        c.scaleBy(x: 0.91, y: 0.91)
        c.stroke(seam, with: solid(.white, 0.5), style: StrokeStyle(lineWidth: 0.5, dash: [1.1, 0.8]))
    }

    // MARK: Desk

    private func drawDesk(_ c: inout GraphicsContext, retro: Bool) {
        let wood = p.wood
        groundShadow(&c, x: 180, y: 119.6, width: 132, height: 8, opacity: 0.38)
        for x in [130.4, 226.0] {
            c.fill(poly([pt(x, 96), pt(x + 3.6, 96), pt(x + 2.8, 119.6), pt(x + 0.8, 119.6)]),
                   with: lit([wood.mix(.white, 0.04), wood.mix(.black, 0.44)], x, x + 3.6))
            c.fill(Path(CGRect(x: x + 0.8, y: 118.4, width: 2, height: 1.2)), with: solid(brass))
        }
        c.fill(Path(CGRect(x: 133, y: 96, width: 94, height: 2.6)), with: solid(wood.mix(.black, 0.38)))
        // Of the rest, only the chair sits low enough to show in the floor.
        if isReflection { return drawTaskChair(&c) }
        let drawer = CGRect(x: 196, y: 96, width: 29, height: 13)
        c.fill(rounded(drawer, 1), with: vertical([wood.mix(.black, 0.08), wood.mix(.black, 0.26)], drawer.minY, drawer.maxY))
        c.stroke(rounded(drawer.insetBy(dx: 1.7, dy: 1.7), 0.6), with: .color(.black.opacity(0.24)), lineWidth: 0.4)
        c.stroke(rounded(drawer.insetBy(dx: 2.2, dy: 2.2), 0.4), with: .color(.white.opacity(night ? 0.04 : 0.1)), lineWidth: 0.3)
        c.fill(Path(CGRect(x: drawer.minX, y: drawer.maxY, width: drawer.width, height: 2.4)), with: verticalFade(.black, [0.2, 0], drawer.maxY, drawer.maxY + 2.4))
        c.fill(rounded(CGRect(x: 206.5, y: 101.7, width: 8, height: 1.6), 0.8), with: vertical([brass.mix(.white, 0.4), brass.mix(.black, 0.2)], 101.7, 103.3))

        if retro { drawBeigeBox(&c) } else { drawFlatPanel(&c) }

        // The desktop, edge-on, shading what sits under it.
        let top = CGRect(x: 126, y: 91, width: 108, height: 5)
        c.fill(Path(CGRect(x: top.minX + 3, y: top.maxY, width: top.width - 6, height: 3.4)), with: verticalFade(.black, [0.32, 0], top.maxY, top.maxY + 3.4))
        c.fill(rounded(top, 1.4), with: vertical([wood.mix(.white, 0.22), wood.mix(.white, 0.04), wood.mix(.black, 0.16)], top.minY, top.maxY))
        c.fill(Path(CGRect(x: top.minX + 1, y: top.minY, width: top.width - 2, height: 0.5)), with: .color(.white.opacity(night ? 0.14 : 0.42)))
        // Grain along the edge, and the light catching it under the window side.
        var grain = Path()
        for line in 0..<5 {
            let from = top.minX + 4 + hash(line, 81) * 60
            grain.move(to: pt(from, top.minY + 1.2 + Double(line) * 0.7))
            grain.addLine(to: pt(from + 18 + hash(line, 82) * 30, top.minY + 1.2 + Double(line) * 0.7))
        }
        c.stroke(grain, with: .color(.black.opacity(0.1)), lineWidth: 0.3)
        volume(&c, rounded(top, 1.4), in: top, highlight: 0.14, shadow: 0.12)

        // A cup of pens at the far end.
        for (index, color) in [p.red, p.yellow, p.blue].enumerated() {
            var pen = c
            pen.translateBy(x: 135.4 + Double(index) * 1.4, y: 85.6)
            pen.rotate(by: .degrees(-14 + Double(index) * 13))
            pen.fill(rounded(CGRect(x: -0.45, y: -7, width: 0.9, height: 7.4), 0.4), with: solid(color.mix(p.background, 0.1)))
        }
        let cup = CGRect(x: 133.6, y: 85, width: 5.6, height: 6.2)
        c.fill(rounded(cup, 0.9), with: horizontal([p.cyan.mix(p.background, 0.25).mix(.white, 0.2), p.cyan.mix(p.background, 0.25).mix(.black, 0.25)], cup.minX, cup.maxX))

        // A near-field monitor with a dancing level meter.
        let speaker = CGRect(x: 214, y: 73, width: 12, height: 18)
        c.fill(rounded(speaker, 1.6), with: horizontal([p.trim, p.trim.mix(.black, 0.6)], 214, 226))
        for (y, r) in [(77.5, 2.2), (85.0, 4.2)] {
            let cone = circle(pt(220, y), r)
            c.fill(cone, with: vertical([.black, p.trim.mix(.black, 0.3)], y - r, y + r))
            c.stroke(cone, with: solid(p.yellow, 0.8), lineWidth: 0.6)
            c.fill(circle(pt(220, y), r * 0.42), with: solid(.black, 0.8))
        }
        for i in 0..<4 {
            let h = reduceMotion ? 2 : 2.4 + sin(time * 4 + Double(i) * 2) * 1.8
            c.fill(rounded(CGRect(x: 227 + Double(i) * 1.4, y: 91 - h, width: 1, height: h), 0.4), with: solid(p.green))
        }
        drawTaskChair(&c)
    }

    /// A tiny system report. The CRT uses a single green phosphor. On the
    /// modern screen the swatches are the terminal's actual palette.
    private func drawSession(_ c: inout GraphicsContext, screen: CGRect, phosphor: PreviewRGB?) {
        var term = c
        term.translateBy(x: screen.minX, y: screen.minY)
        term.scaleBy(x: screen.width / 60, y: screen.height / 32)
        let ink = phosphor ?? p.foreground
        let accent = phosphor ?? p.cyan
        let cycle = reduceMotion ? 3 : fract(time / 8) * 8
        let reveal = min(1, cycle / 0.8)
        let command = switch room.feature {
        case .github, .gitlab: "git log --graph"
        case .xcode: "swift build"
        default: "rootshell"
        }
        let typed = Int(Double(command.count) * reveal)
        label(&term, "❯", at: pt(4, 4.5), size: 4, weight: .heavy, color: phosphor ?? p.green, design: .monospaced)
        label(&term, String(command.prefix(typed)), at: pt(7, 4.5), size: 4.2,
              weight: .semibold, color: ink, design: .monospaced, anchor: .leading)
        if reduceMotion || sin(time * 5) > -0.3 {
            term.fill(Path(CGRect(x: 8 + 2.53 * Double(typed), y: 2.5, width: 2.2, height: 4)), with: solid(phosphor ?? p.cursor))
        }
        guard reveal == 1 else { return }
        if room.feature == .github || room.feature == .gitlab {
            var graph = term
            graph.translateBy(x: 12, y: 19)
            graph.rotate(by: .degrees(-90))
            graph.scaleBy(x: 0.48, y: 0.62)
            drawCommitGraph(&graph, base: p.background)
        } else {
            let logo = hashPath(center: pt(13, 18.8), size: 15)
            glow(&term, pt(13, 19), 12, accent, 0.18)
            term.stroke(logo, with: solid(accent), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
        }
        for i in 0..<4 where cycle > 0.8 + 0.07 * Double(i) {
            let y = 10.2 + Double(i) * 3.3
            let key = phosphor ?? p.ansi[1 + i]
            term.fill(rounded(CGRect(x: 26, y: y, width: 6, height: 1.5), 0.7), with: solid(key))
            term.fill(rounded(CGRect(x: 34, y: y, width: [18, 12, 21, 9][i], height: 1.5), 0.7), with: solid(ink, 0.84))
        }
        for i in 0..<8 where cycle > 1.1 {
            term.fill(Path(CGRect(x: 26 + Double(i) * 3.6, y: 24, width: 3.6, height: 3.6)),
                      with: solid(phosphor?.mix(.black, Double(i) * 0.1) ?? p.ansi[i]))
        }
    }

    /// A flat panel showing the theme itself.
    private func drawFlatPanel(_ c: inout GraphicsContext) {
        let body = CGRect(x: 146, y: 47.6, width: 64, height: 40.4)
        let screen = body.insetBy(dx: 2, dy: 2)
        let aluminum = PreviewRGB(0.66, 0.68, 0.72).mix(.black, night ? 0.25 : 0)
        if night { glow(&c, pt(screen.midX, screen.midY), 50, p.foreground.mix(p.blue, 0.4), 0.1) }
        wallShade(&c, CGRect(x: body.minX - 6, y: body.minY - 2, width: body.width + 6, height: body.height + 8), opacity: night ? 0.2 : 0.1, core: 0.7)
        c.fill(poly([pt(175.2, 87), pt(180.8, 87), pt(182, 90.6), pt(174, 90.6)]), with: horizontal([aluminum.mix(.white, 0.2), aluminum.mix(.black, 0.25)], 174, 182))
        c.fill(rounded(CGRect(x: 166.5, y: 89.8, width: 23, height: 1.9), 0.9), with: vertical([aluminum.mix(.white, 0.3), aluminum.mix(.black, 0.2)], 89.8, 91.7))
        c.fill(rounded(body, 3), with: vertical([PreviewRGB(0.2, 0.2, 0.23), PreviewRGB(0.1, 0.1, 0.12)], body.minY, body.maxY))

        var display = c
        display.clip(to: rounded(screen, 1.4))
        // A very slight glass tint keeps a pure-black screen from flashing
        // white when SwiftUI switches to a cropped Canvas.
        let screenFill = vertical([p.background.mix(p.foreground, 0.025), p.background], screen.minY, screen.maxY)
        display.fill(Path(screen), with: screenFill)
        // The tab bar, then a few lines of a session.
        display.fill(Path(CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 4)), with: solid(p.background.mix(p.foreground, 0.1)))
        display.fill(rounded(CGRect(x: screen.minX + 2, y: screen.minY + 0.9, width: 15, height: 3.1), 0.9), with: screenFill)
        display.fill(rounded(CGRect(x: screen.minX + 4, y: screen.minY + 2, width: 7, height: 0.9), 0.45), with: solid(p.foreground, 0.7))
        for tab in 0..<2 {
            display.fill(rounded(CGRect(x: screen.minX + 21 + Double(tab) * 15, y: screen.minY + 2, width: 8, height: 0.9), 0.45), with: solid(p.foreground, 0.3))
        }
        drawSession(&display, screen: CGRect(x: screen.minX, y: screen.minY + 4, width: screen.width,
                                             height: screen.height - 4), phosphor: nil)
        display.fill(poly([pt(screen.minX + 8, screen.minY), pt(screen.minX + 26, screen.minY), pt(screen.minX + 6, screen.maxY), pt(screen.minX - 12, screen.maxY)]),
                     with: .color(.white.opacity(night ? 0.04 : 0.09)))
        display.fill(Path(screen), with: verticalFade(.black, [0.16, 0], screen.minY, screen.minY + 3))

        // Keyboard and mouse.
        let keys = CGRect(x: 157, y: 88.3, width: 36, height: 3)
        c.fill(rounded(keys, 1), with: vertical([PreviewRGB(0.3, 0.3, 0.34), PreviewRGB(0.16, 0.16, 0.19)], keys.minY, keys.maxY))
        var caps = Path()
        for key in 0..<11 {
            caps.addRect(CGRect(x: keys.minX + 1.4 + Double(key) * 3.05, y: keys.minY + 0.7, width: 2.2, height: 0.8))
        }
        c.fill(caps, with: .color(.white.opacity(0.26)))
        c.fill(Path(ellipseIn: CGRect(x: 196, y: 89, width: 4.6, height: 2.4)), with: vertical([PreviewRGB(0.34, 0.34, 0.38), PreviewRGB(0.16, 0.16, 0.19)], 89, 91.4))
        if night {
            var lit = c
            lit.blendMode = .plusLighter
            softEllipse(&lit, CGRect(x: 148, y: 88.6, width: 60, height: 5), p.foreground.mix(p.blue, 0.3), 0.16)
        }
    }

    /// A tube monitor on its system unit, green on black whatever the theme.
    private func drawBeigeBox(_ c: inout GraphicsContext) {
        let beige = PreviewRGB(0.87, 0.84, 0.75).mix(.black, night ? 0.16 : 0)
        let phosphor = p.green.mix(PreviewRGB(0.3, 1, 0.4), 0.35)
        let body = CGRect(x: 151, y: 45.6, width: 54, height: 39)
        let screen = CGRect(x: 156.4, y: 50, width: 43.2, height: 27)
        if night { glow(&c, pt(screen.midX, screen.midY), 46, phosphor, 0.13) }
        wallShade(&c, CGRect(x: body.minX - 7, y: body.minY - 2, width: body.width + 8, height: body.height + 10), opacity: night ? 0.2 : 0.1, core: 0.7)

        // System unit: floppy slot, badge, power light.
        let unit = CGRect(x: 147, y: 84, width: 62, height: 7.2)
        c.fill(rounded(unit, 1.2), with: vertical([beige.mix(.white, 0.1), beige.mix(.black, 0.2)], unit.minY, unit.maxY))
        c.fill(rounded(CGRect(x: 180, y: 86.2, width: 19, height: 1.2), 0.5), with: .color(.black.opacity(0.6)))
        c.fill(Path(CGRect(x: 200.6, y: 86, width: 2.2, height: 1.6)), with: solid(beige.mix(.black, 0.3)))
        for (index, color) in [p.red, p.yellow, p.green, p.blue].enumerated() {
            c.fill(Path(CGRect(x: 151 + Double(index) * 1.1, y: 86, width: 1.1, height: 2.4)), with: solid(color.mix(.white, 0.1)))
        }
        if night { glow(&c, pt(205.4, 87), 2.6, phosphor, 0.7) }
        c.fill(circle(pt(205.4, 87), 0.7), with: solid(phosphor.mix(.white, 0.3)))

        c.fill(rounded(body, 4), with: vertical([beige.mix(.white, 0.14), beige, beige.mix(.black, 0.2)], body.minY, body.maxY))
        c.fill(Path(CGRect(x: body.maxX - 2.2, y: body.minY + 3, width: 2.2, height: body.height - 6)), with: horizontalFade(.black, [0, 0.12], body.maxX - 2.2, body.maxX))
        var slots = Path()
        for slot in 0..<10 {
            slots.addRect(CGRect(x: body.minX + 9 + Double(slot) * 3.7, y: body.minY + 1.4, width: 2.2, height: 0.7))
        }
        c.fill(slots, with: .color(.black.opacity(0.28)))
        c.fill(rounded(screen.insetBy(dx: -2.2, dy: -2), 4.6), with: vertical([PreviewRGB(0.36, 0.35, 0.31), PreviewRGB(0.24, 0.23, 0.2)], screen.minY - 2, screen.maxY + 2))
        for knob in 0..<2 {
            c.fill(circle(pt(196.4 + Double(knob) * 3.4, 81.6), 1), with: solid(beige.mix(.black, 0.32)))
        }

        var display = c
        display.clip(to: rounded(screen, 4.6))
        display.fill(Path(screen), with: .radialGradient(Gradient(colors: [PreviewRGB(0.03, 0.09, 0.04).color(), PreviewRGB(0.01, 0.025, 0.012).color()]),
                                                         center: pt(screen.midX, screen.midY), startRadius: 3, endRadius: 28))
        drawSession(&display, screen: screen, phosphor: phosphor)
        let sweep = screen.minY + (reduceMotion ? 0.3 : fract(time * 0.36)) * screen.height
        display.fill(Path(screen), with: verticalFade(phosphor, [0, 0.12, 0], sweep - 3, sweep + 1))
        var scan = Path()
        for y in stride(from: screen.minY, to: screen.maxY, by: 1.4) {
            scan.addRect(CGRect(x: screen.minX, y: y, width: screen.width, height: 0.5))
        }
        display.fill(scan, with: .color(.black.opacity(0.26)))
        display.fill(Path(ellipseIn: CGRect(x: screen.minX + 3, y: screen.minY + 1.6, width: 18, height: 8)), with: .color(.white.opacity(0.07)))

        // A chunky keyboard on a coiled lead.
        let keys = CGRect(x: 153, y: 88, width: 46, height: 3.6)
        c.fill(rounded(keys, 0.9), with: vertical([beige.mix(.white, 0.1), beige.mix(.black, 0.24)], keys.minY, keys.maxY))
        var caps = Path()
        for key in 0..<13 {
            caps.addRect(CGRect(x: keys.minX + 1.6 + Double(key) * 3.3, y: keys.minY + 0.8, width: 2.5, height: 1))
        }
        c.fill(caps, with: solid(beige.mix(.black, 0.36)))
    }

    /// An office chair, seen from behind.
    private func drawTaskChair(_ c: inout GraphicsContext) {
        let cloth = p.background.mix(.black, 0.5).mix(p.blue, 0.15)
        let steel = PreviewRGB(0.34, 0.35, 0.38)
        var spokes = Path()
        for end in [pt(167.5, 120.2), pt(190.5, 120.2), pt(179, 120.8)] {
            spokes.move(to: pt(179, 118))
            spokes.addLine(to: end)
            c.fill(circle(pt(end.x, end.y + 0.5), 1.1), with: solid(PreviewRGB(0.08, 0.08, 0.1)))
        }
        c.stroke(spokes, with: solid(steel), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        c.fill(Path(CGRect(x: 177.7, y: 113.6, width: 2.6, height: 4.8)), with: horizontal([steel.mix(.white, 0.35), steel.mix(.black, 0.2)], 177.7, 180.3))
        c.fill(rounded(CGRect(x: 165, y: 110.6, width: 28, height: 4), 2), with: vertical([cloth.mix(.white, 0.08), cloth.mix(.black, 0.3)], 110.6, 114.6))
        for x in [160.2, 194.2] {
            c.fill(Path(CGRect(x: x + 1.5, y: 104.6, width: 1.2, height: 7)), with: solid(steel.mix(.black, 0.3)))
            c.fill(rounded(CGRect(x: x, y: 103.4, width: 4.2, height: 2), 1), with: solid(PreviewRGB(0.12, 0.12, 0.14)))
        }
        let back = CGRect(x: 163.6, y: 93.4, width: 30.8, height: 19)
        c.fill(rounded(back, 7), with: vertical([cloth.mix(.white, 0.16), cloth, cloth.mix(.black, 0.25)], back.minY, back.maxY))
        var mesh = c
        mesh.clip(to: rounded(back.insetBy(dx: 2.6, dy: 2.6), 4.6))
        var weave = Path()
        for line in 0..<7 {
            weave.addRect(CGRect(x: back.minX, y: back.minY + 3.6 + Double(line) * 2, width: back.width, height: 0.4))
        }
        mesh.fill(Path(back), with: .color(.white.opacity(p.isLight ? 0.1 : 0.05)))
        mesh.fill(weave, with: .color(.black.opacity(0.24)))
        let brace = poly([pt(166, 99), pt(179, 107), pt(192, 99), pt(181, 110), pt(181, 114), pt(177, 114), pt(177, 110)])
        c.fill(brace, with: horizontal([steel, steel.mix(.black, 0.6), steel], 166, 192))
        c.stroke(rounded(back, 7), with: verticalFade(p.cyan, [0.9, 0.15], 94, 112), lineWidth: 0.9)
        c.fill(circle(pt(179, 109), 1.2), with: solid(p.cyan, 0.75))
        c.fill(rounded(CGRect(x: back.minX + 6, y: back.minY + 0.9, width: back.width - 12, height: 0.9), 0.45), with: .color(.white.opacity(night ? 0.1 : 0.24)))
    }

    // MARK: Side table

    func drawSideTable(_ c: inout GraphicsContext) {
        let x = 320.0, top = 94.0
        let wood = p.wood
        groundShadow(&c, x: x, y: 119.8, width: 36, height: 5)
        for x in [307.0, 330.0] {
            c.fill(poly([pt(x, 100), pt(x + 3.5, 100), pt(x + 2.5, 120), pt(x + 0.6, 120)]),
                   with: horizontal([wood.mix(.white, 0.22), wood.mix(.black, 0.48)], x, x + 3.5))
            c.fill(Path(CGRect(x: x + 0.6, y: 118, width: 2, height: 2)), with: solid(brass))
        }
        c.fill(rounded(CGRect(x: 305, y: 96, width: 30, height: 13), 2.4), with: vertical([wood.mix(.black, 0.55), wood], 96, 109))
        c.fill(rounded(CGRect(x: 307, y: 98, width: 26, height: 9), 1.5), with: lit([wood.mix(.white, 0.14), wood.mix(.black, 0.16)], 307, 333))
        for i in 0..<12 {
            let groove = CGRect(x: 308 + Double(i) * 2, y: 98.6, width: 1.1, height: 7.8)
            c.fill(rounded(groove, 0.55), with: solid(.black, 0.26))
        }
        c.fill(circle(pt(320, 103), 2.1), with: solid(.black, 0.3))
        c.fill(circle(pt(320, 102), 1.6), with: vertical([brass.mix(.white, 0.5), brass], 100, 104))
        // The top: a disc seen nearly edge-on.
        c.fill(rounded(CGRect(x: x - 16, y: top + 0.4, width: 32, height: 3.4), 1.7), with: vertical([wood.mix(.black, 0.14), wood.mix(.black, 0.36)], top + 0.4, top + 3.8))
        c.fill(Path(ellipseIn: CGRect(x: x - 16, y: top - 2, width: 32, height: 5)),
               with: lit([wood.mix(.white, 0.26), wood.mix(.white, 0.08), wood.mix(.black, 0.08)], x - 16, x + 16))
        // A polished top: a ring of grain and the window in the finish.
        c.stroke(Path(ellipseIn: CGRect(x: x - 11, y: top - 1.2, width: 22, height: 3.4)), with: .color(.black.opacity(0.07)), lineWidth: 0.3)
        c.fill(Path(ellipseIn: CGRect(x: x - 12.5, y: top - 1.5, width: 9, height: 1.5)), with: .color(.white.opacity(night ? 0.07 : 0.22)))
        guard !isReflection else { return }

        var item = c
        pivot(&item, at: pt(x, top), degrees: 9 * impulse(at: reversedPlan ? 34 : x))
        switch room.table {
        case .succulent: drawSucculent(&item, x: x, top: top)
        case .mug where room.style == .cafe: drawHouseDrink(&item, x: x, top: top)
        case .mug: drawMug(&item, x: x, top: top)
        case .candle: drawCandle(&item, x: x, top: top)
        case .duck: drawDuck(&item, x: x, top: top)
        case .teapot: drawTeapot(&item, x: x, top: top)
        case .fruit: drawFruit(&item, x: x, top: top)
        case .books: drawBookStack(&item, x: x, top: top)
        case .keycap: drawKeycap(&item, x: x, top: top)
        case .floppy: drawFloppy(&item, x: x, top: top)
        case .alarmClock: drawAlarmClock(&item, base: pt(x, top))
        }
    }

    /// The small shadow an object leaves on the tabletop.
    private func tableShadow(_ c: inout GraphicsContext, x: Double, top: Double, width: Double) {
        softEllipse(&c, CGRect(x: x - width / 2, y: top - 1.2, width: width, height: 3), .black, 0.3, core: 0.5)
    }

    private func drawSucculent(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 16)
        let green = p.green.mix(p.cyan, 0.3)
        for (angle, length) in [(-72.0, 7.5), (72.0, 7.5), (-44.0, 9.0), (44.0, 9.0), (-18.0, 10.0), (18.0, 10.0), (0.0, 8.5)] {
            var leaf = c
            leaf.translateBy(x: x, y: top - 8.4)
            leaf.rotate(by: .degrees(angle))
            leaf.fill(Path(ellipseIn: CGRect(x: -2.1, y: -length, width: 4.2, height: length + 0.6)),
                      with: vertical([green.mix(.white, 0.3), green.mix(.black, abs(angle) > 50 ? 0.22 : 0.06)], -length, 0))
            leaf.fill(circle(pt(0, -length + 0.7), 0.5), with: solid(p.red.mix(green, 0.4)))
        }
        drawPot(&c, CGRect(x: x - 6, y: top - 9, width: 12, height: 9))
    }

    private func drawMug(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x + 1, top: top, width: 17)
        let mug = CGRect(x: x - 6, y: top - 11, width: 11, height: 11)
        let glaze = p.red
        c.stroke(Path(ellipseIn: CGRect(x: mug.maxX - 2.2, y: mug.minY + 2.4, width: 6.4, height: 6.2)), with: solid(glaze.mix(.black, 0.12)), lineWidth: 1.7)
        c.fill(rounded(mug, 2), with: horizontal([glaze.mix(.white, 0.2), glaze, glaze.mix(.black, 0.26)], mug.minX, mug.maxX))
        c.fill(Path(ellipseIn: CGRect(x: mug.minX + 0.6, y: mug.minY - 0.9, width: mug.width - 1.2, height: 2.4)), with: solid(glaze.mix(.white, 0.3)))
        c.fill(Path(ellipseIn: CGRect(x: mug.minX + 1.4, y: mug.minY - 0.5, width: mug.width - 2.8, height: 1.7)), with: solid(PreviewRGB(0.33, 0.19, 0.11)))
        c.fill(rounded(CGRect(x: mug.minX + 1.3, y: mug.minY + 2.4, width: 1, height: 6), 0.5), with: .color(.white.opacity(0.3)))
        c.fill(Path(ellipseIn: CGRect(x: x - 8, y: top - 0.6, width: 16, height: 1.7)), with: solid(glaze.mix(.white, 0.45)))
        if room.hashMark {
            label(&c, "#", at: pt(mug.midX + 0.2, mug.midY + 0.7), size: 7, weight: .heavy, color: PreviewRGB.white.mix(glaze, 0.15), design: .rounded)
        } else {
            let heart = pt(mug.midX + 0.3, mug.midY + 0.6)
            var stamp = Path()
            stamp.move(to: pt(heart.x, heart.y + 2.4))
            for side in [-1.0, 1.0] {
                stamp.addCurve(to: pt(heart.x, heart.y - 1), control1: pt(heart.x + 5 * side, heart.y - 1),
                               control2: pt(heart.x + side, heart.y - 3.4))
                stamp.move(to: pt(heart.x, heart.y + 2.4))
            }
            c.fill(stamp, with: solid(.white, 0.85))
        }
        steam(&c, from: pt(mug.midX, mug.minY - 1))
    }

    private func drawCandle(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 18)
        let flicker = reduceMotion ? 0 : sin(time * 13) * 0.6 + sin(time * 7.3) * 0.4
        let wick = pt(x, top - 18.4)
        glow(&c, pt(x, top - 22), 20, lampLight, (night ? 0.4 : 0.14) + 0.04 * flicker)
        // A brass chamberstick with a finger loop.
        c.stroke(circle(pt(x + 8.4, top - 2.2), 1.8), with: solid(brass.mix(.black, 0.1)), lineWidth: 0.8)
        c.fill(Path(ellipseIn: CGRect(x: x - 8, y: top - 2.8, width: 16, height: 3.6)), with: horizontal([brass.mix(.white, 0.4), brass, brass.mix(.black, 0.3)], x - 8, x + 8))
        c.fill(rounded(CGRect(x: x - 3.2, y: top - 4.4, width: 6.4, height: 2.6), 1), with: horizontal([brass.mix(.white, 0.3), brass.mix(.black, 0.3)], x - 3.2, x + 3.2))
        let wax = PreviewRGB(0.97, 0.95, 0.88)
        c.fill(rounded(CGRect(x: x - 2.5, y: top - 18, width: 5, height: 14.4), 1), with: horizontal([wax, wax.mix(PreviewRGB(0.8, 0.72, 0.55), 0.45)], x - 2.5, x + 2.5))
        c.fill(rounded(CGRect(x: x + 0.9, y: top - 17.6, width: 1.3, height: 5), 0.65), with: solid(wax.mix(.white, 0.5)))
        c.fill(Path(CGRect(x: wick.x - 0.2, y: wick.y - 1.6, width: 0.4, height: 2)), with: solid(PreviewRGB(0.2, 0.16, 0.14)))
        var flame = Path()
        let tip = pt(x + flicker * 0.7, top - 27.4)
        flame.move(to: tip)
        flame.addQuadCurve(to: pt(x, top - 19), control: pt(x + 3.4, top - 21.4))
        flame.addQuadCurve(to: tip, control: pt(x - 3.4, top - 21.4))
        c.fill(flame, with: vertical([lampLight.mix(.white, 0.5), PreviewRGB(1, 0.62, 0.2), PreviewRGB(0.95, 0.4, 0.15)], tip.y, top - 19))
        c.fill(Path(ellipseIn: CGRect(x: x - 1, y: top - 22.6, width: 2, height: 3.4)), with: .color(.white.opacity(0.85)))
    }

    private func drawDuck(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 18)
        let bob = reduceMotion ? 0 : sin(time * 2) * 0.4
        let duck = p.yellow.mix(PreviewRGB(1, 0.85, 0.2), 0.5)
        let y = top + bob
        var body = Path()
        body.move(to: pt(x - 7.4, y - 5.4))
        body.addQuadCurve(to: pt(x - 9, y - 8.6), control: pt(x - 9.6, y - 6))
        body.addQuadCurve(to: pt(x - 1, y - 6.8), control: pt(x - 5, y - 6.4))
        body.addQuadCurve(to: pt(x + 7.4, y - 4.6), control: pt(x + 6.6, y - 7.4))
        body.addQuadCurve(to: pt(x - 7.4, y - 5.4), control: pt(x + 1, y + 2.4))
        c.fill(body, with: vertical([duck.mix(.white, 0.2), duck, duck.mix(PreviewRGB(0.9, 0.55, 0.1), 0.4)], y - 9, y))
        c.fill(circle(pt(x + 3.4, y - 10.4), 4.3), with: .radialGradient(
            Gradient(colors: [duck.mix(.white, 0.35).color(), duck.color()]), center: pt(x + 2.2, y - 11.8), startRadius: 0, endRadius: 5))
        var wing = Path()
        wing.move(to: pt(x - 4.4, y - 5.2))
        wing.addQuadCurve(to: pt(x + 2.4, y - 4.6), control: pt(x - 0.6, y - 7.8))
        wing.addQuadCurve(to: pt(x - 4.4, y - 5.2), control: pt(x - 0.6, y - 2.2))
        c.fill(wing, with: solid(duck.mix(PreviewRGB(0.9, 0.55, 0.1), 0.35)))
        c.fill(Path(ellipseIn: CGRect(x: x + 6.2, y: y - 10.6, width: 4.6, height: 2.2)), with: solid(PreviewRGB(1, 0.5, 0.15)))
        c.fill(Path(ellipseIn: CGRect(x: x + 6.4, y: y - 9.6, width: 3.6, height: 1.2)), with: solid(PreviewRGB(0.9, 0.38, 0.1)))
        c.fill(circle(pt(x + 4.6, y - 11.4), 0.8), with: .color(.black))
        c.fill(circle(pt(x + 4.3, y - 11.7), 0.28), with: .color(.white))
    }

    private func drawTeapot(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x - 1, top: top, width: 22)
        let glaze = p.cyan.mix(p.background, 0.2)
        let pot = CGRect(x: x - 9, y: top - 12, width: 14, height: 12)
        c.stroke(Path(ellipseIn: CGRect(x: pot.minX - 4.4, y: pot.minY + 2.6, width: 6.4, height: 6.6)), with: solid(glaze.mix(.black, 0.1)), lineWidth: 1.5)
        var spout = Path()
        spout.move(to: pt(pot.maxX - 1.4, pot.midY + 2.4))
        spout.addQuadCurve(to: pt(pot.maxX + 5, pot.minY + 1.6), control: pt(pot.maxX + 4, pot.midY + 2.4))
        c.stroke(spout, with: solid(glaze.mix(.black, 0.08)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        c.fill(Path(ellipseIn: pot), with: .radialGradient(Gradient(colors: [glaze.mix(.white, 0.35).color(), glaze.color(), glaze.mix(.black, 0.3).color()]),
                                                           center: pt(pot.minX + 4, pot.minY + 3.4), startRadius: 0, endRadius: 13))
        c.fill(Path(ellipseIn: CGRect(x: pot.midX - 4.4, y: pot.minY - 0.8, width: 8.8, height: 2.6)), with: solid(glaze.mix(.black, 0.16)))
        c.fill(circle(pt(pot.midX, pot.minY - 1.2), 1.4), with: solid(glaze.mix(.white, 0.15)))
        c.fill(Path(ellipseIn: CGRect(x: pot.minX + 2.4, y: pot.minY + 2.4, width: 2.4, height: 3.6)), with: .color(.white.opacity(0.35)))
        // A cup on its saucer.
        let china = PreviewRGB(0.96, 0.95, 0.91).mix(.black, night ? 0.1 : 0)
        c.fill(Path(ellipseIn: CGRect(x: x + 5.6, y: top - 1.6, width: 9.6, height: 2.2)), with: solid(china.mix(.black, 0.12)))
        c.fill(poly([pt(x + 7, top - 5.6), pt(x + 13.8, top - 5.6), pt(x + 12.6, top - 0.8), pt(x + 8.2, top - 0.8)]),
               with: horizontal([china, china.mix(.black, 0.16)], x + 7, x + 13.8))
        steam(&c, from: pt(pot.maxX + 5, pot.minY))
    }

    private func drawFruit(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 26)
        for (dx, dy, radius, color) in [(-5.2, -8.2, 3.8, p.red), (2.4, -9.0, 3.8, p.green), (7.0, -7.0, 3.3, p.yellow), (-0.8, -12.4, 3.1, p.magenta)] {
            let at = pt(x + dx, top + dy)
            c.fill(circle(at, radius), with: .radialGradient(Gradient(colors: [color.mix(.white, 0.35).color(), color.color(), color.mix(.black, 0.3).color()]),
                                                              center: pt(at.x - radius * 0.35, at.y - radius * 0.4), startRadius: 0, endRadius: radius * 1.5))
            c.fill(Path(CGRect(x: at.x - 0.2, y: at.y - radius - 0.9, width: 0.45, height: 1.4)), with: solid(PreviewRGB(0.32, 0.22, 0.14)))
        }
        // The bowl, footed.
        let china = p.foreground.mix(p.background, 0.4)
        var bowl = Path()
        bowl.move(to: pt(x - 11.4, top - 6.4))
        bowl.addLine(to: pt(x + 11.4, top - 6.4))
        bowl.addQuadCurve(to: pt(x + 4, top - 0.9), control: pt(x + 10.4, top - 1.4))
        bowl.addLine(to: pt(x - 4, top - 0.9))
        bowl.addQuadCurve(to: pt(x - 11.4, top - 6.4), control: pt(x - 10.4, top - 1.4))
        c.fill(bowl, with: horizontal([china.mix(.white, 0.25), china, china.mix(.black, 0.25)], x - 11.4, x + 11.4))
        c.fill(rounded(CGRect(x: x - 11.8, y: top - 7, width: 23.6, height: 1.2), 0.6), with: solid(china.mix(.white, 0.35)))
        c.fill(Path(CGRect(x: x - 4.2, y: top - 1, width: 8.4, height: 1)), with: solid(china.mix(.black, 0.3)))
    }

    private func drawBookStack(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 26)
        for (index, color) in [p.blue, p.red, p.yellow].enumerated() {
            let width = 21 - Double(index) * 3
            let book = CGRect(x: x - width / 2 + Double(index) * 1.2 - 0.6, y: top - 3.7 * Double(index + 1), width: width, height: 3.5)
            let cover = color.mix(p.background, 0.15)
            c.fill(rounded(book, 0.7), with: vertical([cover.mix(.white, 0.16), cover.mix(.black, 0.16)], book.minY, book.maxY))
            // Page edges at the fore edge, and a band on the spine.
            c.fill(Path(CGRect(x: book.maxX - 3, y: book.minY + 0.7, width: 3, height: book.height - 1.4)), with: solid(PreviewRGB(0.96, 0.94, 0.88)))
            c.fill(Path(CGRect(x: book.minX + 2.4, y: book.minY, width: 0.7, height: book.height)), with: .color(.white.opacity(0.35)))
        }
        // Reading glasses left on top.
        var glasses = Path()
        glasses.addEllipse(in: CGRect(x: x - 4.6, y: top - 13.6, width: 4, height: 2.6))
        glasses.addEllipse(in: CGRect(x: x + 0.6, y: top - 13.6, width: 4, height: 2.6))
        glasses.move(to: pt(x - 0.6, top - 12.6))
        glasses.addLine(to: pt(x + 0.6, top - 12.6))
        c.stroke(glasses, with: solid(PreviewRGB(0.14, 0.14, 0.17).mix(p.foreground, night ? 0.4 : 0)), lineWidth: 0.5)
    }

    /// An oversized esc key, the one every vim user wears out.
    private func drawKeycap(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 24)
        let plastic = p.isLight ? PreviewRGB(0.32, 0.33, 0.37) : PreviewRGB(0.9, 0.9, 0.88)
        c.fill(poly([pt(x - 10, top), pt(x + 10, top), pt(x + 8, top - 12), pt(x - 8, top - 12)]),
               with: horizontal([plastic.mix(.black, 0.16), plastic.mix(.black, 0.24), plastic.mix(.black, 0.42)], x - 10, x + 10))
        let cap = CGRect(x: x - 7.2, y: top - 14, width: 14.4, height: 10.4)
        c.fill(rounded(cap, 2.4), with: vertical([plastic.mix(.white, 0.22), plastic, plastic.mix(.black, 0.08)], cap.minY, cap.maxY))
        c.stroke(rounded(cap.insetBy(dx: 0.4, dy: 0.4), 2), with: .color(.white.opacity(p.isLight ? 0.14 : 0.5)), lineWidth: 0.4)
        label(&c, "esc", at: pt(x, cap.midY), size: 4.6, weight: .bold, color: p.red.mix(plastic, 0.1), design: .rounded)
    }

    private func drawFloppy(_ c: inout GraphicsContext, x: Double, top: Double) {
        tableShadow(&c, x: x, top: top, width: 22)
        var layer = c
        layer.translateBy(x: x, y: top - 7.6)
        layer.rotate(by: .degrees(-8))
        let shell = p.blue.mix(.black, 0.35)
        let disk = CGRect(x: -8, y: -7, width: 16, height: 14.6)
        layer.fill(poly([pt(disk.minX, disk.minY), pt(disk.maxX - 1.6, disk.minY), pt(disk.maxX, disk.minY + 1.6), pt(disk.maxX, disk.maxY), pt(disk.minX, disk.maxY)]),
                   with: vertical([shell.mix(.white, 0.14), shell.mix(.black, 0.12)], disk.minY, disk.maxY))
        layer.fill(Path(CGRect(x: -4.6, y: -7, width: 9.2, height: 5)), with: vertical([PreviewRGB(0.86, 0.88, 0.92), PreviewRGB(0.66, 0.68, 0.73)], -7, -2))
        layer.fill(Path(CGRect(x: 0.8, y: -6.2, width: 2, height: 3.4)), with: vertical([shell, shell.mix(.white, 0.1)], -6, -3))
        layer.fill(rounded(CGRect(x: -6, y: -0.2, width: 12, height: 7), 0.6), with: solid(PreviewRGB(0.97, 0.96, 0.92)))
        for line in 0..<3 {
            layer.fill(Path(CGRect(x: -4.6, y: 1.4 + Double(line) * 1.7, width: [9, 6, 7.5][line], height: 0.5)), with: solid(line == 0 ? p.red : p.blue, 0.65))
        }
    }

    /// A twin-bell alarm clock: a sweeping second hand, and a little rattle
    /// of the bells once a minute.
    private func drawAlarmClock(_ c: inout GraphicsContext, base: CGPoint) {
        tableShadow(&c, x: base.x, top: base.y, width: 18)
        let center = pt(base.x, base.y - 10)
        let radius = 7.5
        let body = p.red.mix(p.background, 0.1)
        let ring = PreviewRGB(0.82, 0.84, 0.87)
        let rattle = reduceMotion ? 0 : (time.truncatingRemainder(dividingBy: 60) < 1.2 ? sin(time * 70) * 0.6 : 0)
        var clock = c
        clock.translateBy(x: rattle, y: 0)

        // Legs, then the bells and their hammer behind the case.
        for side in [-1.0, 1.0] {
            var leg = Path()
            leg.move(to: pt(center.x + side * 4, center.y + 5.5))
            leg.addLine(to: pt(center.x + side * 6, base.y))
            clock.stroke(leg, with: solid(ring.mix(.black, 0.3)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            let bell = pt(center.x + side * 5.2, center.y - 6.6)
            var dome = Path()
            dome.addArc(center: bell, radius: 3.4, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
            dome.closeSubpath()
            var bellLayer = clock
            bellLayer.translateBy(x: bell.x, y: bell.y)
            bellLayer.rotate(by: .degrees(side * 28))
            bellLayer.translateBy(x: -bell.x, y: -bell.y)
            bellLayer.fill(dome, with: .linearGradient(Gradient(colors: [ring.mix(.white, 0.4).color(), ring.mix(.black, 0.2).color()]),
                                                       startPoint: pt(bell.x - 3, bell.y - 3), endPoint: pt(bell.x + 3, bell.y)))
        }
        clock.fill(Path(CGRect(x: center.x - 0.5, y: center.y - 10.5, width: 1, height: 3)), with: solid(ring.mix(.black, 0.3)))

        // Case and face.
        clock.fill(circle(center, radius), with: .linearGradient(Gradient(colors: [body.mix(.white, 0.2).color(), body.mix(.black, 0.25).color()]),
                                                                startPoint: pt(center.x - radius, center.y - radius),
                                                                endPoint: pt(center.x + radius, center.y + radius)))
        clock.fill(circle(center, radius - 1.5), with: solid(PreviewRGB(0.98, 0.97, 0.93)))
        for tick in 0..<12 where tick.isMultiple(of: 3) {
            let a = Double(tick) * .pi / 6
            clock.fill(circle(pt(center.x + cos(a) * (radius - 3), center.y + sin(a) * (radius - 3)), 0.45), with: solid(PreviewRGB(0.2, 0.2, 0.22)))
        }
        let seconds = reduceMotion ? 12 : time.truncatingRemainder(dividingBy: 60)
        let minutes = (time / 60).truncatingRemainder(dividingBy: 60)
        func hand(_ fraction: Double, _ length: Double, _ width: Double, _ color: PreviewRGB) {
            let a = fraction * 2 * .pi - .pi / 2
            var path = Path()
            path.move(to: center)
            path.addLine(to: pt(center.x + cos(a) * length, center.y + sin(a) * length))
            clock.stroke(path, with: solid(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        hand((7 + minutes / 60) / 12, 2.8, 1, PreviewRGB(0.15, 0.15, 0.17))
        hand(minutes / 60, 4.4, 0.8, PreviewRGB(0.15, 0.15, 0.17))
        hand(seconds / 60, 4.8, 0.4, p.red)
        clock.fill(circle(center, 0.7), with: solid(p.red))
        // Glass glint.
        clock.fill(Path(ellipseIn: CGRect(x: center.x - 4.5, y: center.y - 5, width: 3.2, height: 2)), with: .color(.white.opacity(0.4)))
    }

    func steam(_ c: inout GraphicsContext, from point: CGPoint) {
        guard !reduceMotion else { return }
        for index in 0..<3 {
            let rise = fract(time / 2.6 + Double(index) / 3)
            var wisp = Path()
            let x = point.x + Double(index) * 1.8 - 1.8, lift = rise * 5
            wisp.move(to: pt(x, point.y - lift))
            wisp.addCurve(to: pt(x + 1, point.y - 10 - lift), control1: pt(x - 3, point.y - 4 - lift), control2: pt(x + 4, point.y - 7 - lift))
            c.stroke(wisp, with: solid(p.foreground, 0.34 * sin(rise * .pi)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
    }
}
