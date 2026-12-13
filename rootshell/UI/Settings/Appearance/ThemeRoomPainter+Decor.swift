//
//  ThemeRoomPainter+Decor.swift
//  rootshell
//
//  The pendant lamp, the rug, and whatever stands in the room's corner.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    // MARK: Pendant

    func drawPendant(_ c: inout GraphicsContext) {
        let x = 164.0
        let cord = p.foreground.mix(p.background, 0.45)
        c.fill(Path(CGRect(x: x - 0.35, y: ceiling, width: 0.7, height: 16 - ceiling)), with: solid(cord))
        c.fill(rounded(CGRect(x: x - 3.6, y: ceiling - 1.4, width: 7.2, height: 3.2), 1.5), with: vertical([cord.mix(.white, 0.12), cord.mix(.black, 0.35)], ceiling - 1.4, ceiling + 1.8))
        // A spun-metal dome, open underneath.
        let metal = p.cyan.mix(p.background, 0.25)
        var shade = Path()
        shade.move(to: pt(x - 3.2, 17.6))
        shade.addLine(to: pt(x + 3.2, 17.6))
        shade.addCurve(to: pt(x + 13.6, 30), control1: pt(x + 6.5, 19), control2: pt(x + 12.6, 23.5))
        shade.addLine(to: pt(x - 13.6, 30))
        shade.addCurve(to: pt(x - 3.2, 17.6), control1: pt(x - 12.6, 23.5), control2: pt(x - 6.5, 19))
        shade.closeSubpath()
        c.fill(Path(ellipseIn: CGRect(x: x - 12.4, y: 28.2, width: 24.8, height: 4.6)),
               with: solid(night ? lampLight.mix(.white, 0.25) : metal.mix(.white, 0.55).mix(p.background, 0.25)))
        c.fill(Path(ellipseIn: CGRect(x: x - 3.6, y: 29.4, width: 7.2, height: 4.4)), with: solid(night ? .white : PreviewRGB(0.97, 0.96, 0.9)))
        c.fill(shade, with: lit([metal.mix(.black, 0.28), metal.mix(.white, 0.34), metal, metal.mix(.black, 0.34)], x - 13.6, x + 13.6))
        // Spun ridges, a soft crown of light, and the rolled rim.
        var spun = c
        spun.clip(to: shade)
        spun.fill(Path(CGRect(x: x - 14, y: 21.6, width: 28, height: 0.4)), with: .color(.black.opacity(0.13)))
        spun.fill(Path(CGRect(x: x - 14, y: 25.6, width: 28, height: 0.4)), with: .color(.black.opacity(0.1)))
        spun.fill(Path(CGRect(x: x - 14, y: 17.6, width: 28, height: 13)), with: verticalFade(.white, [night ? 0.06 : 0.2, 0, 0], 17.6, 30))
        spun.fill(Path(CGRect(x: x - 14, y: 26, width: 28, height: 4)), with: verticalFade(night ? lampLight : .black, [0, night ? 0.3 : 0.14], 26, 30))
        c.fill(rounded(CGRect(x: x - 2.3, y: 15.2, width: 4.6, height: 2.8), 0.9), with: vertical([metal.mix(.black, 0.25), metal.mix(.black, 0.5)], 15.2, 18))
        c.fill(rounded(CGRect(x: x - 13.9, y: 29.2, width: 27.8, height: 1.4), 0.7), with: vertical([metal.mix(.white, 0.12), metal.mix(.black, 0.42)], 29.2, 30.6))
        let glint = keyLight.x > x ? x + 8 : x - 9
        c.fill(rounded(CGRect(x: glint, y: 21, width: 1, height: 5.8), 0.5), with: .color(.white.opacity(night ? 0.16 : 0.4)))
        // A pierced brass skirt. Light shines through the cutouts at night.
        for i in -6...6 {
            let at = pt(x + Double(i) * 1.8, 27.6)
            c.fill(circle(at, 0.52), with: solid(night ? .white : brass.mix(.black, 0.3)))
        }
        c.stroke(rounded(CGRect(x: x - 13.8, y: 29.4, width: 27.6, height: 1), 0.5), with: solid(brass), lineWidth: 0.7)
        c.fill(rounded(CGRect(x: x - 2, y: 12.6, width: 4, height: 3), 1.1), with: horizontal([brass, lampLight, brass], x - 2, x + 2))
        var chain = Path()
        chain.move(to: pt(x + 8, 31))
        chain.addLine(to: pt(x + 8, 40))
        c.stroke(chain, with: solid(brass), style: StrokeStyle(lineWidth: 0.7, dash: [0.8, 0.35]))
        c.fill(circle(pt(x + 8, 40), 1.1), with: solid(brass.mix(.white, 0.28)))
        if night {
            glow(&c, pt(x, 34), 18, lampLight, 0.27)
            glow(&c, pt(x, 32), 6, .white, 0.55)
        }
    }

    // MARK: Rug

    /// A flatwoven kilim. Map both the border and its embroidery into the
    /// floor's perspective so even the tassels follow the same vanishing point.
    func drawRug(_ c: inout GraphicsContext) {
        func point(_ x: Double, _ y: Double) -> CGPoint {
            floorPoint(180 + x, 0.27 + y * 0.61)
        }
        func rim(_ inset: Double) -> Path {
            let x = 79 - inset, y = inset / 60
            return poly([point(-x, y), point(x, y), point(x, 1 - y), point(-x, 1 - y)])
        }
        let field = p.magenta.mix(p.background, night ? 0.25 : 0.14).mix(.black, 0.24)
        let thread = p.yellow.mix(.white, 0.2).mix(field, 0.22)
        let ink = p.blue.mix(p.background, 0.38).mix(.black, 0.44)
        let teal = p.cyan.mix(field, 0.28)
        let rug = rim(0)
        softEllipse(&c, CGRect(x: 60, y: 119, width: 240, height: 34), .black, 0.55, core: 0.84)
        var fringe = Path()
        for i in 0..<25 {
            let y = Double(i) / 24
            for side in [-1.0, 1.0] {
                fringe.move(to: point(side * 78, y))
                fringe.addLine(to: point(side * (83 + 1.6 * hash(i, 6)), y + 0.02 * hash(i, 7)))
            }
        }
        c.stroke(fringe, with: solid(thread, 0.85), style: StrokeStyle(lineWidth: 0.58, lineCap: .round))
        c.fill(rug.offsetBy(dx: 0, dy: 1.6), with: solid(ink))
        c.fill(rug, with: vertical([field.mix(.black, 0.28), field], 123, 145))
        for (inset, color, weight) in [(1.6, thread, 0.65), (5.0, ink, 1.1), (7.0, teal, 0.55)] {
            c.stroke(rim(inset), with: solid(color, 0.9), lineWidth: weight)
        }
        var stitches = Path()
        for i in -7...7 {
            let x = Double(i) * 10
            for y in [0.07, 0.93] {
                stitches.addPath(poly([point(x - 2.5, y), point(x, y - 0.04), point(x + 2.5, y), point(x, y + 0.04)]))
            }
        }
        c.fill(stitches, with: solid(thread, 0.8))
        for i in -2...2 {
            let x = Double(i) * 28
            var rosette = Path()
            for j in 0..<16 {
                let a = Double(j) * .pi / 8
                let r = j.isMultiple(of: 2) ? 1.0 : 0.55
                let vertex = point(x + 11 * cos(a) * r, 0.5 + 0.33 * sin(a) * r)
                if j == 0 { rosette.move(to: vertex) } else { rosette.addLine(to: vertex) }
            }
            rosette.closeSubpath()
            c.fill(rosette, with: solid(i.isMultiple(of: 2) ? ink : teal))
            c.stroke(rosette, with: solid(thread), lineWidth: 0.55)
            if i == 0 && room.hashMark {
                var mark = c
                mark.translateBy(x: 180, y: 134)
                mark.scaleBy(x: 1, y: 0.56)
                mark.stroke(hashPath(center: .zero, size: 15), with: solid(thread), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            } else {
                c.fill(poly([point(x - 7, 0.5), point(x, 0.31), point(x + 7, 0.5), point(x, 0.69)]), with: solid(thread))
            }
        }
        var nap = c
        nap.clip(to: rug)
        nap.fill(Path(rug.boundingRect), with: verticalFade(.black, [0.38, 0], 123, 133))
        nap.stroke(Path(rug.boundingRect), with: solid(.white, 0.45), style: StrokeStyle(lineWidth: 1, dash: [1, 1.2]))
        fillWindowLight(&nap, strength: 0.95)
    }

    // MARK: Corner

    func drawCorner(_ c: inout GraphicsContext) {
        switch room.corner {
        case .lamp: drawFloorLamp(&c)
        case .plant: drawMonstera(&c)
        case .bonsai: drawBonsai(&c)
        case .bookshelf: drawBookshelf(&c)
        case .arcade: drawArcade(&c)
        case .server: drawServerRack(&c)
        }
    }

    private func drawFloorLamp(_ c: inout GraphicsContext) {
        let x = 34.0
        groundShadow(&c, x: x, y: 118.6, width: 30, height: 6)
        if night {
            // Light thrown up the wall and down toward the floor.
            glow(&c, pt(x, 18), 30, lampLight, 0.16)
            glow(&c, pt(x, 62), 38, lampLight, 0.2)
        }
        c.fill(Path(ellipseIn: CGRect(x: x - 9.5, y: 115.4, width: 19, height: 5)), with: solid(brass.mix(.black, 0.45)))
        c.fill(Path(ellipseIn: CGRect(x: x - 9.5, y: 114.4, width: 19, height: 4.4)),
               with: lit([brass.mix(.white, 0.38), brass, brass.mix(.black, 0.25)], x - 9.5, x + 9.5))
        c.fill(Path(ellipseIn: CGRect(x: x - 5.6, y: 114.9, width: 11.2, height: 2.2)), with: solid(brass.mix(.white, 0.3), 0.5))
        c.fill(Path(CGRect(x: x - 0.9, y: 47, width: 1.8, height: 69.6)), with: lit([brass.mix(.white, 0.42), brass, brass.mix(.black, 0.35)], x - 0.9, x + 0.9))
        for y in [70.0, 96.0] {
            c.fill(rounded(CGRect(x: x - 1.5, y: y, width: 3, height: 1.8), 0.7), with: lit([brass.mix(.white, 0.4), brass.mix(.black, 0.3)], x - 1.5, x + 1.5))
        }
        if isReflection { return }
        for i in 0..<3 {
            let at = pt(x, 62 + Double(i) * 5.8)
            c.fill(circle(at, 3.2 - Double(i) * 0.5), with: .radialGradient(
                Gradient(colors: [lampLight.color(), brass.color(), brass.mix(.black, 0.55).color()]),
                center: pt(x - 1, at.y - 1), startRadius: 0, endRadius: 4))
        }
        c.fill(Path(CGRect(x: x - 0.4, y: 26.2, width: 0.8, height: 3)), with: solid(brass.mix(.black, 0.1)))
        c.fill(circle(pt(x, 25.8), 1.1), with: solid(brass.mix(.white, 0.3)))
        c.fill(rounded(CGRect(x: x - 1.7, y: 47.6, width: 3.4, height: 2.6), 0.8), with: solid(brass.mix(.black, 0.15)))
        c.fill(Path(CGRect(x: x + 5.8, y: 48, width: 0.4, height: 6.2)), with: solid(brass))
        c.fill(circle(pt(x + 6, 54.8), 0.8), with: solid(brass.mix(.white, 0.25)))

        let shade = poly([pt(x - 8, 29), pt(x + 8, 29), pt(x + 14.5, 48), pt(x - 14.5, 48)])
        let linen = PreviewRGB(0.96, 0.92, 0.82).mix(p.yellow, 0.2)
        if night {
            let warm = linen.mix(lampLight, 0.5)
            c.fill(shade, with: horizontal([warm.mix(.black, 0.2), lampLight.mix(.white, 0.5), warm.mix(.black, 0.2)], x - 14.5, x + 14.5))
            var bulb = c
            bulb.clip(to: shade)
            softEllipse(&bulb, CGRect(x: x - 9, y: 30, width: 18, height: 24), .white, 0.55)
        } else {
            c.fill(shade, with: lit([linen.mix(.white, 0.35), linen, linen.mix(.black, 0.17)], x - 14.5, x + 14.5))
        }
        // Pleats fanning down the shade.
        var pleats = Path()
        for pleat in 1..<11 {
            let across = Double(pleat) / 11
            pleats.move(to: pt(x - 8 + 16 * across, 29))
            pleats.addLine(to: pt(x - 14.5 + 29 * across, 48))
        }
        c.stroke(pleats, with: .color(.black.opacity(night ? 0.07 : 0.06)), lineWidth: 0.35)
        c.fill(poly([pt(x - 8, 29), pt(x + 8, 29), pt(x + 8.45, 30.3), pt(x - 8.45, 30.3)]), with: .color(.black.opacity(0.14)))
        c.fill(poly([pt(x - 14.05, 46.7), pt(x + 14.05, 46.7), pt(x + 14.5, 48), pt(x - 14.5, 48)]), with: .color(.black.opacity(0.16)))
        if night {
            let beam = poly([pt(x - 14, 48), pt(x + 14, 48), pt(x + 36, 113), pt(x - 36, 113)])
            c.fill(beam, with: verticalFade(lampLight, [0.2, 0.04, 0], 48, 113))
            glow(&c, pt(x, 40), 27, lampLight, 0.3)
            var pool = c
            pool.blendMode = .plusLighter
            softEllipse(&pool, CGRect(x: x - 34, y: 109, width: 68, height: 18), lampLight, 0.13)
        }
    }

    private func drawMonstera(_ c: inout GraphicsContext) {
        let base = pt(34, 99), pot = CGRect(x: 22, y: 98, width: 24, height: 20)
        // Only the pot sits low enough to show in the floor.
        if isReflection { return drawPot(&c, pot) }
        groundShadow(&c, x: 34, y: 119, width: 36, height: 6)
        wallShade(&c, CGRect(x: -2, y: 50, width: 64, height: 56), opacity: night ? 0.18 : 0.08)
        let sway = reduceMotion ? 0 : sin(time * 0.8) * 2 + impulse(at: 34) * 5
        // Back to front: where each leaf sits from the pot, and how big it is.
        let leaves: [(angle: Double, reach: Double, size: Double)] = [
            (-55, 27, 19), (50, 29, 19), (-22, 44, 23), (26, 43, 22), (-78, 20, 16), (74, 21, 16), (2, 30, 19),
        ]
        let green = p.green.mix(PreviewRGB(0.2, 0.55, 0.3), 0.4)
        func place(_ index: Int) -> (center: CGPoint, turn: Double) {
            let leaf = leaves[index]
            let turn = (leaf.angle + sway * (index.isMultiple(of: 2) ? 1 : -1)) * .pi / 180
            return (pt(base.x + sin(turn) * leaf.reach, base.y - cos(turn) * leaf.reach), turn * 1.15)
        }
        var stems = Path()
        for index in leaves.indices {
            let spot = place(index), stalk = leaves[index].size * 0.3
            stems.move(to: base)
            stems.addQuadCurve(to: pt(spot.center.x - sin(spot.turn) * stalk, spot.center.y + cos(spot.turn) * stalk),
                               control: pt(base.x + (spot.center.x - base.x) * 0.2, base.y - leaves[index].reach * 0.62))
        }
        c.stroke(stems, with: solid(green.mix(.black, 0.4)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        for index in leaves.indices {
            let spot = place(index), size = leaves[index].size
            var layer = c
            layer.translateBy(x: spot.center.x, y: spot.center.y)
            layer.rotate(by: .radians(spot.turn))
            let tone = green.mix(.black, Double(index % 3) * 0.17)
            layer.fill(monsteraLeaf(size: size).offsetBy(dx: -1.4, dy: 2), with: solid(.black, 0.14), style: FillStyle(eoFill: true))
            let leaf = monsteraLeaf(size: size)
            layer.fill(leaf, with: horizontal([tone.mix(.white, 0.22), tone, tone.mix(.black, 0.2)], -size * 0.46, size * 0.46),
                       style: FillStyle(eoFill: true))
            // One half folds away from the light; veins run out between the slits.
            var blade = layer
            blade.clip(to: leaf, style: FillStyle(eoFill: true))
            blade.fill(Path(CGRect(x: 0, y: -size * 0.6, width: size * 0.5, height: size)), with: .color(.black.opacity(0.13)))
            blade.fill(Path(ellipseIn: CGRect(x: -size * 0.4, y: -size * 0.42, width: size * 0.34, height: size * 0.56)), with: .color(.white.opacity(night ? 0.04 : 0.1)))
            var veins = Path()
            for side in [-1.0, 1.0] {
                for (from, out, to) in [(0.26, 0.3, 0.37), (0.13, 0.45, 0.12), (-0.05, 0.42, -0.18), (-0.26, 0.2, -0.44)] {
                    veins.move(to: pt(0, size * from))
                    veins.addQuadCurve(to: pt(side * size * out, size * to), control: pt(side * size * out * 0.45, size * (from + (to - from) * 0.3)))
                }
            }
            blade.stroke(veins, with: solid(tone.mix(.white, 0.3), 0.45), style: StrokeStyle(lineWidth: 0.3, lineCap: .round))
            var midrib = Path()
            midrib.move(to: pt(0, size * 0.3))
            midrib.addLine(to: pt(0, -size * 0.54))
            layer.stroke(midrib, with: solid(tone.mix(.white, 0.35), 0.7), style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
        }
        drawPot(&c, pot)
        var band = Path()
        for i in 0...10 {
            let at = pt(25.6 + Double(i) * 1.68, i.isMultiple(of: 2) ? 107 : 111)
            if i == 0 { band.move(to: at) } else { band.addLine(to: at) }
        }
        c.stroke(band, with: solid(lampLight, 0.78), lineWidth: 0.85)
        c.fill(rounded(CGRect(x: 23, y: 116, width: 22, height: 2.4), 1), with: horizontal([brass, lampLight, brass], 23, 45))
    }

    /// A heart-shaped leaf `size` tall, stalk at the bottom: slits cut in from the margin and
    /// holes beside the midrib. Fill it even-odd.
    private func monsteraLeaf(size s: Double) -> Path {
        func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: Double) -> CGPoint {
            let u = 1 - t
            return pt(u * u * u * a.x + 3 * u * u * t * b.x + 3 * u * t * t * c.x + t * t * t * d.x,
                      u * u * u * a.y + 3 * u * u * t * b.y + 3 * u * t * t * c.y + t * t * t * d.y)
        }
        // One half's margin from stalk to tip; the slits are cut where it is sampled.
        var margin: [CGPoint] = []
        for step in 0...10 { margin.append(cubic(pt(0, 0.3), pt(0.16, 0.5), pt(0.5, 0.38), pt(0.46, 0.04), Double(step) / 10)) }
        for step in 1...10 { margin.append(cubic(pt(0.46, 0.04), pt(0.44, -0.28), pt(0.14, -0.5), pt(0, -0.58), Double(step) / 10)) }
        let slits = [7: 0.2, 11: 0.05, 14: -0.17]
        var path = Path()
        for side in [-1.0, 1.0] {
            path.move(to: pt(0, s * 0.3))
            for (index, point) in margin.enumerated() {
                path.addLine(to: pt(side * point.x * s, point.y * s))
                if let depth = slits[index] { path.addLine(to: pt(side * s * 0.08, s * depth)) }
            }
            path.closeSubpath()
            for (x, y) in [(0.2, 0.125), (0.18, -0.09)] {
                let hole = Path(ellipseIn: CGRect(x: -s * 0.055, y: -s * 0.02, width: s * 0.11, height: s * 0.04))
                path.addPath(hole, transform: CGAffineTransform(translationX: side * s * x, y: s * y).rotated(by: -side * 0.35))
            }
        }
        return path
    }

    /// A terracotta pot filling `rect`, rim at the top.
    func drawPot(_ c: inout GraphicsContext, _ rect: CGRect) {
        let clay = p.red.mix(p.yellow, 0.4).mix(PreviewRGB(0.75, 0.42, 0.3), 0.5)
        let taper = rect.width * 0.12, lip = max(1.2, rect.height * 0.17)
        c.fill(poly([pt(rect.minX + 0.6, rect.minY + lip * 0.6), pt(rect.maxX - 0.6, rect.minY + lip * 0.6),
                     pt(rect.maxX - taper, rect.maxY), pt(rect.minX + taper, rect.maxY)]),
               with: lit([clay.mix(.white, 0.16), clay, clay.mix(.black, 0.3)], rect.minX, rect.maxX))
        c.fill(Path(CGRect(x: rect.minX + 0.8, y: rect.minY + lip, width: rect.width - 1.6, height: lip * 0.55)), with: .color(.black.opacity(0.16)))
        c.fill(rounded(CGRect(x: rect.minX - 1, y: rect.minY, width: rect.width + 2, height: lip), lip * 0.3),
               with: lit([clay.mix(.white, 0.28), clay.mix(.white, 0.05), clay.mix(.black, 0.2)], rect.minX, rect.maxX))
        let glint = keyLight.x > rect.midX ? 0.73 : 0.2
        c.fill(rounded(CGRect(x: rect.minX + rect.width * glint, y: rect.minY + lip * 1.8, width: rect.width * 0.07, height: rect.height * 0.42), rect.width * 0.035),
               with: .color(.white.opacity(0.22)))
    }

    private func drawBonsai(_ c: inout GraphicsContext) {
        groundShadow(&c, x: 34, y: 119, width: 48, height: 6)
        wallShade(&c, CGRect(x: 4, y: 52, width: 54, height: 42), opacity: night ? 0.16 : 0.07)
        // A low stand.
        let wood = p.wood
        for x in [16.5, 48.7] {
            c.fill(poly([pt(x, 99), pt(x + 2.8, 99), pt(x + 2.2, 118.6), pt(x + 0.6, 118.6)]),
                   with: horizontal([wood.mix(.black, 0.15), wood.mix(.black, 0.42)], x, x + 2.8))
        }
        c.fill(Path(CGRect(x: 18, y: 108.6, width: 32, height: 1.4)), with: solid(wood.mix(.black, 0.4)))
        c.fill(Path(CGRect(x: 15.5, y: 99, width: 37, height: 2.6)), with: solid(wood.mix(.black, 0.26)))
        c.fill(rounded(CGRect(x: 13, y: 96, width: 42, height: 3.2), 1), with: vertical([wood.mix(.white, 0.2), wood.mix(.black, 0.05)], 96, 99.2))
        c.fill(Path(CGRect(x: 14, y: 96, width: 40, height: 0.5)), with: .color(.white.opacity(night ? 0.12 : 0.35)))
        guard !isReflection else { return }
        // The glazed tray, moss, and a stone.
        let glaze = p.blue.mix(p.background, 0.2)
        let tray = CGRect(x: 19, y: 88.8, width: 30, height: 6.4)
        for x in [22.0, 43.0] {
            c.fill(Path(CGRect(x: x, y: tray.maxY - 0.4, width: 3, height: 1.4)), with: solid(glaze.mix(.black, 0.4)))
        }
        c.fill(poly([pt(tray.minX, tray.minY), pt(tray.maxX, tray.minY), pt(tray.maxX - 2, tray.maxY), pt(tray.minX + 2, tray.maxY)]),
               with: horizontal([glaze.mix(.white, 0.24), glaze, glaze.mix(.black, 0.3)], tray.minX, tray.maxX))
        c.fill(Path(ellipseIn: CGRect(x: 21, y: 86.4, width: 26, height: 4)), with: solid(p.green.mix(PreviewRGB(0.3, 0.42, 0.2), 0.6).mix(.black, 0.18)))
        c.fill(rounded(CGRect(x: tray.minX - 0.8, y: tray.minY - 0.5, width: tray.width + 1.6, height: 1.8), 0.9), with: solid(glaze.mix(.white, 0.32)))
        c.fill(Path(ellipseIn: CGRect(x: 41, y: 85.4, width: 5.2, height: 3.4)), with: vertical(
            [PreviewRGB(0.66, 0.66, 0.7).mix(.black, night ? 0.35 : 0), PreviewRGB(0.4, 0.4, 0.45).mix(.black, night ? 0.35 : 0)], 85.4, 88.8))

        // A trunk with a lean, one long limb, and a crown twig.
        let bark = PreviewRGB(0.36, 0.26, 0.2)
        var trunk = Path()
        trunk.move(to: pt(33, 88))
        trunk.addCurve(to: pt(40, 66), control1: pt(25, 80), control2: pt(45, 77))
        var limb = Path()
        limb.move(to: pt(36, 78))
        limb.addQuadCurve(to: pt(22, 71.5), control: pt(28, 78.5))
        var twig = Path()
        twig.move(to: pt(38.6, 71))
        twig.addQuadCurve(to: pt(31, 61), control: pt(33, 67))
        c.fill(poly([pt(29, 88.6), pt(33, 82), pt(37.4, 88.6)]), with: solid(bark))
        c.stroke(trunk, with: solid(bark), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        c.stroke(limb, with: solid(bark), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
        c.stroke(twig, with: solid(bark), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        var grain = Path()
        grain.move(to: pt(32.1, 87))
        grain.addCurve(to: pt(39.2, 67), control1: pt(24.4, 80), control2: pt(44, 77))
        c.stroke(grain, with: solid(bark.mix(.white, 0.35), 0.7), lineWidth: 0.6)

        // Foliage in clouds, each lit from above and shading the one beneath.
        let green = p.green.mix(PreviewRGB(0.25, 0.45, 0.3), 0.5)
        for (pad, width) in [(pt(22, 70), 20.0), (pt(41, 64.5), 21.0), (pt(31, 59), 17.0)] {
            c.fill(Path(ellipseIn: CGRect(x: pad.x - width / 2 + 1.5, y: pad.y + 0.8, width: width - 3, height: 4)), with: .color(.black.opacity(0.22)))
            var clump = Path()
            clump.addEllipse(in: CGRect(x: pad.x - width / 2, y: pad.y - 3.4, width: width, height: 7))
            clump.addEllipse(in: CGRect(x: pad.x - width * 0.34, y: pad.y - 6.8, width: width * 0.5, height: 6.6))
            clump.addEllipse(in: CGRect(x: pad.x + width * 0.02, y: pad.y - 5.8, width: width * 0.4, height: 5.6))
            c.fill(clump, with: vertical([green.mix(.white, 0.22), green, green.mix(.black, 0.32)], pad.y - 6.8, pad.y + 3.6))
            var petals = Path()
            for index in 0..<16 {
                let pos = pt(pad.x + (hash(index, 21) - 0.5) * width * 0.84, pad.y + hash(index, 18) * 5 - 4)
                petals.addPath(circle(pos, 0.4 + hash(index, 25) * 0.7))
            }
            c.fill(petals, with: solid(p.red.mix(.white, 0.58), 0.84))
            c.fill(Path(ellipseIn: CGRect(x: pad.x - width * 0.27, y: pad.y - 6, width: width * 0.3, height: 2)), with: .color(.white.opacity(night ? 0.08 : 0.2)))
        }
    }

    private func drawBookshelf(_ c: inout GraphicsContext) {
        let shelf = CGRect(x: 8, y: 34, width: 50, height: 84)
        let wood = p.wood
        groundShadow(&c, x: 33, y: 118.8, width: 60, height: 5)
        wallShadow(&c, shelf, radius: 1, opacity: night ? 0.5 : 0.3)
        c.fill(Path(shelf), with: lit([wood.mix(.white, 0.08), wood.mix(.black, 0.1), wood.mix(.black, 0.28)], shelf.minX, shelf.maxX))
        let inside = shelf.insetBy(dx: 3, dy: 3)
        c.fill(Path(inside), with: solid(wood.mix(.black, 0.54)))

        let colors = [p.red, p.blue, p.yellow, p.green, p.magenta, p.cyan, p.foreground.mix(p.background, 0.3)]
        var seed: UInt64 = 0xB00C
        func next(_ range: UInt64) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % range)
        }
        var bands = Path()
        for row in (isReflection ? 2 : 0)..<3 {
            let top = inside.minY + Double(row) * 26.3, base = top + 24
            var x = inside.minX + 1
            let stop = inside.maxX - [13.0, 6.5, 17.0][row]
            while x < stop {
                let width = 2.8 + next(3) * 0.7, height = 13 + next(8)
                let color = colors[Int(next(UInt64(colors.count)))].mix(p.background, 0.15)
                let book = CGRect(x: x, y: base - height, width: width, height: height)
                c.fill(rounded(book, 0.5), with: horizontal([color.mix(.white, 0.16), color.mix(.black, 0.14)], book.minX, book.maxX))
                bands.addRect(CGRect(x: x, y: base - height + 2.2, width: width, height: 0.6))
                bands.addRect(CGRect(x: x, y: base - 3.2, width: width, height: 0.6))
                x += width + 0.5
            }
            switch row {
            case 0:
                // A little plant at the end of the row.
                for angle in [-46.0, -16.0, 14.0, 44.0] {
                    var leaf = c
                    leaf.translateBy(x: inside.maxX - 6.5, y: base - 5.6)
                    leaf.rotate(by: .degrees(angle))
                    leaf.fill(Path(ellipseIn: CGRect(x: -1.5, y: -7.5, width: 3, height: 8)), with: solid(p.green.mix(p.cyan, 0.2).mix(.black, 0.12)))
                }
                drawPot(&c, CGRect(x: inside.maxX - 10, y: base - 6, width: 7, height: 6))
            case 1:
                // One book leans on the rest.
                var lean = c
                lean.translateBy(x: x + 0.6, y: base)
                lean.rotate(by: .degrees(13))
                let cover = p.red.mix(p.background, 0.15)
                lean.fill(rounded(CGRect(x: 0, y: -17, width: 3.4, height: 17), 0.5), with: horizontal([cover.mix(.white, 0.16), cover.mix(.black, 0.14)], 0, 3.4))
                lean.fill(Path(CGRect(x: 0, y: -14.6, width: 3.4, height: 0.6)), with: .color(.white.opacity(0.32)))
            default:
                // A stack lying flat.
                for (index, color) in [p.cyan, p.yellow, p.magenta].enumerated() {
                    let flat = CGRect(x: inside.maxX - 15 + Double(index) * 0.8, y: base - 3 * Double(index + 1), width: 13 - Double(index) * 1.5, height: 2.7)
                    c.fill(rounded(flat, 0.5), with: solid(color.mix(p.background, 0.2)))
                    c.fill(Path(CGRect(x: flat.minX + 1.4, y: flat.minY, width: 0.6, height: flat.height)), with: .color(.white.opacity(0.3)))
                }
            }
            // The board above shades the row; then the board the row stands on.
            c.fill(Path(CGRect(x: inside.minX, y: top, width: inside.width, height: 6)), with: verticalFade(.black, [0.42, 0], top, top + 6))
            if row < 2 {
                c.fill(Path(CGRect(x: shelf.minX + 1.5, y: base, width: shelf.width - 3, height: 2.3)),
                       with: vertical([wood.mix(.white, 0.16), wood.mix(.black, 0.12)], base, base + 2.3))
            }
        }
        c.fill(bands, with: solid(lampLight, 0.55))
        for row in 0..<3 {
            let y = inside.minY + Double(row) * 26.3
            c.fill(rounded(CGRect(x: 14, y: y, width: 38, height: 0.8), 0.4), with: solid(lampLight, 0.9))
            softEllipse(&c, CGRect(x: 10, y: y - 2, width: 46, height: 23), lampLight, night ? 0.28 : 0.1)
        }
        c.fill(Path(CGRect(x: shelf.minX, y: shelf.maxY - 3, width: shelf.width, height: 3)), with: solid(wood.mix(.black, 0.32)))
        c.fill(rounded(CGRect(x: shelf.minX - 1.5, y: shelf.minY - 1.8, width: shelf.width + 3, height: 2.8), 0.8),
               with: vertical([wood.mix(.white, 0.22), wood.mix(.black, 0.05)], shelf.minY - 1.8, shelf.minY + 1))

        guard !isReflection else { return }
        // On top: a globe, and ivy trailing down the side.
        let globe = pt(20, 26.4)
        c.fill(Path(CGRect(x: globe.x - 0.5, y: globe.y + 3.6, width: 1, height: 2.2)), with: solid(brass))
        c.fill(Path(ellipseIn: CGRect(x: globe.x - 3.2, y: globe.y + 5, width: 6.4, height: 1.6)), with: solid(brass.mix(.black, 0.2)))
        c.fill(circle(globe, 4.2), with: .radialGradient(
            Gradient(colors: [p.blue.mix(.white, 0.35).color(), p.blue.mix(.black, 0.3).color()]),
            center: pt(globe.x - 1.5, globe.y - 1.5), startRadius: 0, endRadius: 6))
        var lands = c
        lands.clip(to: circle(globe, 4.2))
        lands.fill(Path(ellipseIn: CGRect(x: globe.x - 3.4, y: globe.y - 3, width: 3.6, height: 4.4)), with: solid(p.green.mix(.black, 0.1), 0.85))
        lands.fill(Path(ellipseIn: CGRect(x: globe.x + 0.6, y: globe.y - 0.6, width: 3.4, height: 3)), with: solid(p.green.mix(.black, 0.1), 0.85))
        c.stroke(Path { $0.addArc(center: globe, radius: 5, startAngle: .degrees(-70), endAngle: .degrees(110), clockwise: false) },
                 with: solid(brass), lineWidth: 0.6)
        let ivy = p.green.mix(PreviewRGB(0.2, 0.5, 0.3), 0.4)
        var vines = Path(), foliage = Path()
        for (index, drop) in [20.0, 31.0, 13.0].enumerated() {
            let startX = 50.0 + Double(index) * 1.6, endX = 58.6 + Double(index % 2) * 1.4
            vines.move(to: pt(startX, 28))
            vines.addCurve(to: pt(endX, 33 + drop), control1: pt(endX + 1, 27), control2: pt(endX + 1.6, 33 + drop * 0.5))
            for step in 1...Int(drop / 4) {
                let y = 33 + Double(step) * 4 - 1.5
                foliage.addEllipse(in: CGRect(x: endX + (step.isMultiple(of: 2) ? -2.6 : 0.2), y: y, width: 2.6, height: 2.1))
            }
        }
        c.stroke(vines, with: solid(ivy.mix(.black, 0.35)), lineWidth: 0.5)
        c.fill(foliage, with: solid(ivy))
        drawPot(&c, CGRect(x: 47, y: 26.6, width: 8, height: 5.8))
        for angle in [-50.0, -18.0, 16.0] {
            var leaf = c
            leaf.translateBy(x: 51, y: 27)
            leaf.rotate(by: .degrees(angle))
            leaf.fill(Path(ellipseIn: CGRect(x: -1.4, y: -5.5, width: 2.8, height: 6)), with: solid(ivy.mix(.white, 0.08)))
        }
    }

    private func drawArcade(_ c: inout GraphicsContext) {
        let body = CGRect(x: 14, y: 34, width: 40, height: 84)
        let dark = PreviewRGB(0.09, 0.09, 0.13)
        groundShadow(&c, x: 34, y: 118.8, width: 56, height: 6)
        wallShadow(&c, body, radius: 2, opacity: night ? 0.5 : 0.3)
        let screen = CGRect(x: 18.5, y: 48.6, width: 31, height: 24)
        let phosphor = p.green.mix(p.cyan, 0.4)
        if night {
            glow(&c, pt(34, 40), 24, p.yellow, 0.26)
            glow(&c, pt(screen.midX, screen.midY), 34, phosphor, 0.12)
        }
        c.fill(rounded(body, 2), with: vertical([p.magenta.mix(.black, 0.36), p.blue.mix(.black, 0.52)], body.minY, body.maxY))
        // Side art: three racing stripes.
        var stripes = c
        stripes.clip(to: Path(CGRect(x: body.minX, y: 88, width: body.width, height: 26)))
        for (index, color) in [p.yellow, p.cyan, p.magenta].enumerated() {
            let offset = Double(index) * 5
            stripes.fill(poly([pt(8 + offset, 114), pt(12 + offset, 114), pt(38 + offset, 88), pt(34 + offset, 88)]), with: solid(color, 0.8))
        }
        c.fill(Path(CGRect(x: body.minX, y: body.minY, width: 0.8, height: body.height)), with: .color(.white.opacity(0.18)))
        c.fill(Path(CGRect(x: body.maxX - 0.8, y: body.minY, width: 0.8, height: body.height)), with: .color(.black.opacity(0.25)))

        let edge = rounded(body.insetBy(dx: 0.8, dy: 0.8), 1.8)
        c.stroke(edge, with: vertical([p.magenta, p.cyan, p.blue], 34, 118), lineWidth: 1.3)
        // Marquee, lit from within.
        let marquee = CGRect(x: 15.6, y: 35.6, width: 36.8, height: 9)
        c.fill(rounded(marquee, 1.2), with: vertical([p.yellow.mix(.white, 0.5), p.yellow.mix(.white, 0.12)], marquee.minY, marquee.maxY))
        label(&c, "PLAY", at: pt(34, 40.2), size: 5.6, weight: .heavy, color: p.magenta.mix(.black, 0.3), design: .rounded)

        for x in [21.0, 47.0] {
            c.fill(spark(at: pt(x, 40), size: 3), with: solid(p.red))
        }
        // The tube behind its bezel.
        c.fill(rounded(CGRect(x: 16, y: 46.4, width: 36, height: 30), 1.5), with: solid(dark))
        var tube = c
        tube.clip(to: rounded(screen, 2.2))
        tube.fill(Path(screen), with: .radialGradient(Gradient(colors: [PreviewRGB(0.06, 0.09, 0.14).color(), PreviewRGB(0.02, 0.02, 0.05).color()]),
                                                      center: pt(screen.midX, screen.midY), startRadius: 2, endRadius: 22))
        let march = reduceMotion ? 0 : (sin(time * 0.9) * 3).rounded()
        let frameB = !reduceMotion && Int(time * 2) % 2 == 0
        for row in 0..<2 {
            for column in 0..<5 {
                let px = screen.minX + 5 + Double(column) * 4.6 + march, py = screen.minY + 3.4 + Double(row) * 4.4
                let color = row == 0 ? p.magenta : phosphor
                tube.fill(Path(CGRect(x: px, y: py, width: 2.6, height: 1.8)), with: solid(color))
                tube.fill(Path(CGRect(x: px + (frameB ? -0.5 : 0.3), y: py + 1.8, width: 0.8, height: 0.8)), with: solid(color))
                tube.fill(Path(CGRect(x: px + (frameB ? 2.3 : 1.5), y: py + 1.8, width: 0.8, height: 0.8)), with: solid(color))
            }
        }
        let ship = screen.midX + (reduceMotion ? 0 : sin(time * 0.6) * 9)
        tube.fill(Path(CGRect(x: ship - 1.8, y: screen.maxY - 4.4, width: 3.6, height: 1.6)), with: solid(p.cyan))
        tube.fill(Path(CGRect(x: ship - 0.5, y: screen.maxY - 5.6, width: 1, height: 1.2)), with: solid(p.cyan))
        let shot = reduceMotion ? 0.4 : fract(time * 0.8)
        tube.fill(Path(CGRect(x: ship - 0.3, y: screen.maxY - 7 - shot * 11, width: 0.6, height: 1.6)), with: solid(p.yellow.mix(.white, 0.4)))
        var lines = Path()
        for y in stride(from: screen.minY, to: screen.maxY, by: 1.3) {
            lines.addRect(CGRect(x: screen.minX, y: y, width: screen.width, height: 0.45))
        }
        tube.fill(lines, with: .color(.black.opacity(0.26)))
        tube.fill(poly([pt(screen.minX + 3, screen.minY), pt(screen.minX + 12, screen.minY), pt(screen.minX + 2, screen.maxY), pt(screen.minX - 7, screen.maxY)]),
                  with: .color(.white.opacity(0.07)))

        // Control deck, jutting out under the screen.
        let deck = poly([pt(12.5, 78.6), pt(55.5, 78.6), pt(57, 86.6), pt(11, 86.6)])
        c.fill(deck, with: vertical([PreviewRGB(0.25, 0.25, 0.31), PreviewRGB(0.12, 0.12, 0.16)], 78.6, 86.6))
        c.fill(Path(CGRect(x: 12.5, y: 78.6, width: 43, height: 0.5)), with: .color(.white.opacity(0.22)))
        c.fill(Path(CGRect(x: 11, y: 86.6, width: 46, height: 2.4)), with: verticalFade(.black, [0.35, 0], 86.6, 89))
        c.fill(Path(CGRect(x: 21, y: 73.6, width: 1.4, height: 6.4)), with: solid(PreviewRGB(0.72, 0.72, 0.78)))
        c.fill(circle(pt(21.7, 73.4), 2.1), with: .radialGradient(Gradient(colors: [p.red.mix(.white, 0.45).color(), p.red.mix(.black, 0.2).color()]),
                                                                  center: pt(21, 72.7), startRadius: 0, endRadius: 2.6))
        for (index, color) in [p.yellow, p.cyan, p.magenta].enumerated() {
            let button = pt(33.5 + Double(index) * 6, 82.2)
            c.fill(Path(ellipseIn: CGRect(x: button.x - 2.1, y: button.y - 1.2, width: 4.2, height: 2.8)), with: solid(color.mix(.black, 0.4)))
            c.fill(Path(ellipseIn: CGRect(x: button.x - 2.1, y: button.y - 1.8, width: 4.2, height: 2.6)), with: solid(color.mix(.white, 0.15)))
        }

        // Coin door, both slots lit.
        let door = CGRect(x: 26, y: 92, width: 16, height: 17)
        c.fill(rounded(door, 1), with: vertical([dark.mix(.white, 0.14), dark.mix(.white, 0.04)], door.minY, door.maxY))
        c.stroke(rounded(door, 1), with: .color(.white.opacity(0.14)), lineWidth: 0.4)
        for x in [29.2, 35.4] {
            let slot = CGRect(x: x, y: 95.6, width: 3.4, height: 5)
            if night { glow(&c, pt(slot.midX, slot.midY), 4.5, PreviewRGB(1, 0.5, 0.2), 0.45) }
            c.fill(rounded(slot, 0.6), with: vertical([PreviewRGB(1, 0.72, 0.3), PreviewRGB(0.9, 0.32, 0.16)], slot.minY, slot.maxY))
            c.fill(Path(CGRect(x: slot.midX - 0.25, y: slot.minY + 1, width: 0.5, height: 3)), with: .color(.black.opacity(0.6)))
        }
        c.fill(circle(pt(34, 105), 1), with: solid(PreviewRGB(0.6, 0.6, 0.66)))
        c.fill(Path(CGRect(x: body.minX, y: 114, width: body.width, height: 4)), with: solid(dark))
    }

    private func drawServerRack(_ c: inout GraphicsContext) {
        let rack = CGRect(x: 12, y: 38, width: 42, height: 80)
        let steel = PreviewRGB(0.1, 0.1, 0.12)
        groundShadow(&c, x: 33, y: 118.8, width: 56, height: 6)
        wallShadow(&c, rack, radius: 2, opacity: night ? 0.5 : 0.3)
        c.fill(rounded(rack, 2), with: horizontal([steel.mix(.white, 0.12), steel, steel.mix(.black, 0.3)], rack.minX, rack.maxX))
        c.fill(Path(CGRect(x: rack.minX + 2, y: rack.minY, width: rack.width - 4, height: 0.5)), with: .color(.white.opacity(0.2)))
        var vents = Path(), screws = Path()
        for slot in 0..<9 {
            vents.addRect(CGRect(x: rack.minX + 7 + Double(slot) * 3.2, y: rack.minY + 2, width: 1.8, height: 2.4))
        }
        c.fill(vents, with: .color(.black.opacity(0.6)))

        var lamps: [(at: CGPoint, color: PreviewRGB, on: Bool)] = []
        func blink(_ rate: Double, _ phase: Double, duty: Double = 0.6) -> Bool {
            reduceMotion ? phase < 0.7 : fract(time * rate + phase) < duty
        }
        let face = [PreviewRGB(0.23, 0.24, 0.28), PreviewRGB(0.15, 0.16, 0.19)]
        for unit in 0..<6 {
            let row = CGRect(x: rack.minX + 4, y: rack.minY + 6.4 + Double(unit) * 11.6, width: rack.width - 8, height: 10)
            c.fill(rounded(row, 0.8), with: vertical(face, row.minY, row.maxY))
            c.fill(Path(CGRect(x: row.minX + 0.5, y: row.minY, width: row.width - 1, height: 0.4)), with: .color(.white.opacity(0.16)))
            for x in [rack.minX + 2, rack.maxX - 2] {
                screws.addPath(circle(pt(x, row.minY + 2), 0.5))
                screws.addPath(circle(pt(x, row.maxY - 2), 0.5))
            }
            switch unit {
            case 0:
                // The exhaust fans turn behind illuminated bezels.
                for column in 0..<3 {
                    var fan = c
                    fan.translateBy(x: row.minX + 6 + Double(column) * 11, y: row.midY)
                    let light = [p.cyan, p.magenta, p.green][column]
                    fan.fill(circle(.zero, 4.3), with: solid(.black, 0.88))
                    fan.stroke(circle(.zero, 3.9), with: solid(light, 0.88), lineWidth: 0.6)
                    fan.rotate(by: .radians(reduceMotion ? 0 : time * 3))
                    for _ in 0..<5 {
                        fan.fill(Path(ellipseIn: CGRect(x: -0.5, y: -3.4, width: 1.6, height: 3.3)), with: solid(light, 0.46))
                        fan.rotate(by: .degrees(72))
                    }
                }
            case 2:
                // A switch: a run of ports, each with its link light.
                var ports = Path()
                for port in 0..<8 {
                    let px = row.minX + 2.6 + Double(port) * 3.7
                    ports.addRect(CGRect(x: px, y: row.minY + 4.6, width: 2.6, height: 3.2))
                    lamps.append((pt(px + 1.3, row.minY + 2.6), port % 3 == 2 ? p.yellow : p.green, blink(1.3 + Double(port) * 0.37, Double(port) * 0.31, duty: 0.75)))
                }
                c.fill(ports, with: .color(.black.opacity(0.75)))
            case 4:
                // Storage: a row of drive sleds.
                for bay in 0..<6 {
                    let sled = CGRect(x: row.minX + 2 + Double(bay) * 5.1, y: row.minY + 1.8, width: 4.3, height: 6.4)
                    c.fill(rounded(sled, 0.5), with: solid(PreviewRGB(0.1, 0.1, 0.12)))
                    c.fill(Path(CGRect(x: sled.minX + 0.8, y: sled.minY + 1, width: 2.7, height: 0.5)), with: .color(.white.opacity(0.2)))
                    lamps.append((pt(sled.midX, sled.maxY - 1.3), p.cyan, blink(2.1 + Double(bay) * 0.53, Double(bay) * 0.17, duty: 0.5)))
                }
            case 5:
                // The UPS and its readout.
                let lcd = CGRect(x: row.minX + 3, y: row.minY + 2.2, width: 13, height: 5.6)
                c.fill(rounded(lcd, 0.8), with: solid(p.cyan.mix(.black, 0.72)))
                for bar in 0..<5 {
                    c.fill(Path(CGRect(x: lcd.minX + 1.4 + Double(bar) * 2.1, y: lcd.maxY - 1.2 - Double(bar + 1) * 0.6, width: 1.4, height: Double(bar + 1) * 0.6)),
                           with: solid(p.cyan.mix(.white, 0.3), bar < 4 ? 0.95 : 0.3))
                }
                c.stroke(circle(pt(row.maxX - 5, row.midY), 2), with: solid(PreviewRGB(0.5, 0.52, 0.58)), lineWidth: 0.6)
                lamps.append((pt(row.maxX - 5, row.midY), p.green, true))
            default:
                var grille = Path()
                for vent in 0..<6 {
                    grille.addRect(CGRect(x: row.minX + 3 + Double(vent) * 2.7, y: row.minY + 2.2, width: 1.4, height: 5.6))
                }
                c.fill(grille, with: .color(.black.opacity(0.55)))
                c.fill(rounded(CGRect(x: row.minX + 20.5, y: row.minY + 6.4, width: 6, height: 1.2), 0.4), with: .color(.black.opacity(0.5)))
                for led in 0..<3 {
                    lamps.append((pt(row.maxX - 3.4 - Double(led) * 3.2, row.minY + 3.4), led == 2 ? p.yellow : p.green,
                                  blink(0.7 + Double(unit) * 0.13 + Double(led) * 0.31, Double(unit) * 0.2)))
                }
            }
        }
        c.fill(screws, with: solid(PreviewRGB(0.5, 0.52, 0.56)))
        for lamp in lamps {
            if lamp.on && night { glow(&c, lamp.at, 3, lamp.color, 0.55) }
            c.fill(circle(lamp.at, 0.85), with: solid(lamp.on ? lamp.color.mix(.white, 0.25) : lamp.color.mix(.black, 0.75)))
        }
        // Patch leads looping down from the switch.
        let switchY = rack.minY + 6.4 + 2 * 11.6 + 7
        for (index, color) in [p.yellow, p.cyan, p.red].enumerated() {
            let from = pt(rack.minX + 8 + Double(index) * 7.4, switchY)
            var lead = Path()
            lead.move(to: from)
            lead.addCurve(to: pt(from.x + 9, switchY + 20 + Double(index) * 3), control1: pt(from.x - 1, switchY + 16), control2: pt(from.x + 9, switchY + 6))
            c.stroke(lead, with: solid(color.mix(.black, 0.15), 0.9), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
        }
        for x in [rack.minX + 4, rack.maxX - 8] {
            c.fill(rounded(CGRect(x: x, y: rack.maxY - 0.6, width: 4, height: 1.8), 0.6), with: solid(steel.mix(.black, 0.3)))
        }
    }
}

nonisolated extension ThemeRoomPainter {
    /// In the wider layouts, continue the room with built-in, arched bookcases.
    func drawLibrary(_ c: inout GraphicsContext) {
        guard span.lowerBound < -26 else { return }
        let walnut = p.wood.mix(p.background, 0.32)
        let wood = [walnut.mix(.white, 0.12), walnut, walnut.mix(.black, 0.42)]
        let count = Int((-span.lowerBound + 78) / 104)
        for side in [-1.0, 1.0] {
            for bay in 0..<count {
                let x = 180 + side * (246 + Double(bay) * 104)
                guard visible.overlaps((x - 50)...(x + 50)) else { continue }
                let arch = rounded(CGRect(x: x - 39, y: 14, width: 78, height: 134), 39)
                var alcove = c
                alcove.clip(to: Path(CGRect(x: x - 43, y: 10, width: 86, height: 103)))
                alcove.fill(arch, with: solid(walnut.mix(.black, 0.64)))
                alcove.stroke(arch, with: solid(walnut), lineWidth: 5)
                alcove.stroke(arch, with: solid(brass, 0.8), lineWidth: 0.8)
                alcove.clip(to: arch)
                var books = Array(repeating: Path(), count: 6)
                for row in 0..<3 {
                    let base = 49.0 + Double(row) * 22
                    let start = row == 0 ? 20.0 : 34.0
                    var position = x - start
                    var i = row * 40 + bay * 141 + Int(side) * 5
                    while position < x + start - 4 {
                        let h = 10 + hash(i, 71) * 9
                        let width = 2 + hash(i, 72) * 4
                        books[Int(hash(i, 73) * 6)].addRect(CGRect(x: position, y: base - h, width: width, height: h))
                        i += 1
                        position += width + 0.8
                    }
                    alcove.fill(Path(CGRect(x: x - 40, y: base, width: 80, height: 3)), with: vertical(wood, base, base + 3))
                }
                for (index, spines) in books.enumerated() {
                    alcove.fill(spines, with: solid(p.ansi[index + 1].mix(walnut, 0.3), 0.8))
                }
                for y in [49.0, 71.0, 93.0] {
                    alcove.fill(Path(CGRect(x: x - 40, y: y - 19, width: 80, height: 19)),
                                with: verticalFade(.black, [0.3, 0, 0.45], y - 19, y))
                    alcove.fill(Path(CGRect(x: x - 40, y: y - 3, width: 80, height: 0.7)), with: solid(lampLight, 0.3))
                }
                alcove.fill(Path(CGRect(x: x - 40, y: 94, width: 80, height: 19)), with: vertical(wood, 94, 113))
                for dx in [-19.0, 19.0] {
                    alcove.stroke(rounded(CGRect(x: x + dx - 16, y: 97, width: 32, height: 13), 2), with: solid(.black, 0.38), lineWidth: 1)
                    alcove.fill(circle(pt(x + dx, 101), 1.2), with: solid(brass))
                }
                alcove.fill(circle(pt(x, 22), 2.5), with: solid(lampLight))
                if night { glow(&alcove, pt(x, 26), 26, lampLight, 0.42) }
            }
        }
    }

    /// A portable radio on two art books under the print.
    func drawRadio(_ c: inout GraphicsContext) {
        groundShadow(&c, x: 86, y: 120, width: 50)
        for (index, tone) in [p.blue, p.red].enumerated() {
            let y = 115.0 - Double(index) * 4.8
            let rect = CGRect(x: 66 + Double(index) * 3, y: y, width: 39 - Double(index) * 3, height: 4.8)
            c.fill(rounded(rect, 1), with: vertical([tone, tone.mix(.black, 0.45)], y, y + 5))
            c.fill(Path(CGRect(x: rect.minX + 4, y: y, width: 1, height: 4.8)), with: solid(lampLight))
            c.fill(rounded(CGRect(x: rect.midX - 6, y: y + 1.6, width: 13, height: 1), 0.5), with: solid(lampLight, 0.72))
        }
        guard !isReflection else { return }
        let body = CGRect(x: 72, y: 91, width: 30, height: 19)
        let enamel = p.cyan.mix(p.background, 0.29)
        c.stroke(rounded(CGRect(x: 79, y: 86, width: 16, height: 9), 2), with: solid(brass), lineWidth: 1.6)
        c.fill(rounded(body, 3), with: vertical([enamel.mix(.white, 0.36), enamel, enamel.mix(.black, 0.36)], 91, 110))
        c.stroke(rounded(body.insetBy(dx: 1, dy: 1), 2), with: solid(.white, 0.33), lineWidth: 0.55)
        let speaker = circle(pt(81, 100.5), 6.7)
        c.fill(speaker, with: solid(p.wood.mix(.black, 0.68)))
        c.stroke(speaker, with: solid(brass), lineWidth: 0.8)
        var mesh = c
        mesh.clip(to: speaker)
        for i in 0..<9 {
            mesh.fill(Path(CGRect(x: 74, y: 94 + Double(i) * 1.55, width: 14, height: 0.68)), with: solid(lampLight, 0.52))
        }
        c.fill(rounded(CGRect(x: 89, y: 95, width: 10, height: 4), 0.7), with: solid(.black, 0.8))
        for i in 0..<5 {
            let h = reduceMotion ? 2 : 1.8 + 1.2 * sin(time * 5 + Double(i) * 1.3)
            c.fill(Path(CGRect(x: 90 + Double(i) * 1.8, y: 98.5 - h, width: 1.1, height: h)), with: solid(lampLight))
        }
        for x in [91.5, 97.0] {
            c.fill(circle(pt(x, 103.5), 2.3), with: vertical([lampLight, brass], 101, 106))
            c.fill(circle(pt(x, 102.4), 0.45), with: solid(.black))
        }
    }
}
