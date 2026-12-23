//
//  ScenicPainter+Worlds.swift
//  rootshell
//
//  The places a theme's room looks out on, each in three depths: the horizon,
//  the middle distance, and what stands close by. The room's window and the
//  Battery preview's road show the same ones. Units are metres.
//

import SwiftUI

nonisolated extension ScenicPainter {
    // MARK: Strips

    func horizon(_ c: inout GraphicsContext) {
        switch look.world {
        case .countryside: hills(&c, farms: false)
        case .city: skyline(&c, landmark: false)
        case .tokyo: skyline(&c, landmark: true)
        case .alps: peaks(&c)
        case .forest: ranges(&c)
        case .coast: headlands(&c)
        case .desert: mesas(&c)
        case .moon: craterRim(&c)
        case .castle: castles(&c)
        }
    }

    func middle(_ c: inout GraphicsContext) {
        switch look.world {
        case .countryside: hills(&c, farms: true)
        case .city, .tokyo: blocks(&c)
        case .alps: chalets(&c)
        case .forest: timber(&c)
        case .coast: sea(&c)
        case .desert: dunes(&c)
        case .moon: colony(&c)
        case .castle: village(&c)
        }
    }

    func roadside(_ c: inout GraphicsContext) {
        switch look.world {
        case .countryside: meadow(&c)
        case .city, .tokyo: street(&c)
        case .alps: drifts(&c)
        case .forest: thicket(&c)
        case .coast: palms(&c)
        case .desert: cacti(&c)
        case .moon: boulders(&c)
        case .castle: graveyard(&c)
        }
    }

    // MARK: Countryside

    var green: PreviewRGB { night ? PreviewRGB(0.09, 0.17, 0.18) : PreviewRGB(0.36, 0.62, 0.32).mix(p.green, 0.22) }

    func hills(_ c: inout GraphicsContext, farms: Bool) {
        if !farms {
            for (base, swell, waves, phase, blend) in [(9.5, 5.0, 2.0, 0.4, 0.78), (6.0, 3.6, 3.0, 2.2, 0.56), (2.8, 1.6, 4.0, 4.4, 0.36)] {
                let height = rolling(base, swell, waves: waves, phase: phase)
                let tone = green.mix(haze, blend)
                c.fill(land(height), with: rise([tone.mix(haze, 0.35), tone, tone.mix(lit, 0.12)], 0, base + swell))
            }
            return
        }
        let height = rolling(2.6, 1.7, waves: 2, phase: 1.1)
        // Turbines behind the ridge: this is where the road's power comes from.
        for (index, x) in [14.0, 25, 61].enumerated() { place(&c, x, reach: 6) { turbine(&$0, height(x) - 0.4, 8.6 + Double(index % 2) * 1.6, 0.5 + Double(index) * 0.7) } }
        let tone = green.mix(haze, 0.2)
        c.fill(land(height), with: rise([tone.mix(.black, 0.12), tone, tone.mix(lit, 0.22)], 0, 4.4))
        // Ploughed strips following the slope.
        for index in 0..<9 {
            let x = hash(index, 3) * period, wide = 5 + 5 * hash(index, 4)
            place(&c, x, reach: wide) { local in
                var field = Path()
                field.move(to: pt(-wide / 2, height(x - wide / 2) * 0.35))
                field.addQuadCurve(to: pt(wide / 2, height(x + wide / 2) * 0.45), control: pt(0, height(x) * 0.62))
                field.addLine(to: pt(wide * 0.7, 0.2))
                field.addLine(to: pt(-wide * 0.6, 0.1))
                field.closeSubpath()
                local.fill(field, with: .color([p.yellow, lit, .black][index % 3].color(night ? 0.05 : 0.13)))
            }
        }
        for index in 0..<4 {
            let x = [8.0, 37, 52, 82][index]
            place(&c, x, reach: 4) { cottage(&$0, height(x) - 0.25, 2.5 + 0.5 * hash(index, 9), index) }
        }
        for index in 0..<26 {
            let x = (Double(index) + hash(index, 11)) / 26 * period, size = 1.6 + 1.6 * hash(index, 12)
            guard abs(x - 8) > 2, abs(x - 37) > 2, abs(x - 52) > 2, abs(x - 82) > 2 else { continue }
            place(&c, x, reach: 2) { oak(&$0, height(x) - 0.2 - hash(index, 13) * 1.1, size, tone.mix(.black, 0.14), index) }
        }
    }

    func turbine(_ c: inout GraphicsContext, _ base: Double, _ tall: Double, _ turn: Double) {
        let steel = (night ? PreviewRGB(0.34, 0.38, 0.52) : PreviewRGB(0.96, 0.97, 0.99)).mix(haze, 0.2)
        c.fill(poly([(-0.14, base), (0.14, base), (0.07, base + tall), (-0.07, base + tall)]), with: across([steel, steel.mix(.black, 0.18)], -0.14, 0.14))
        var rotor = c
        rotor.translateBy(x: 0, y: base + tall)
        rotor.rotate(by: .radians(turn))
        for index in 0..<3 {
            var blade = rotor
            blade.rotate(by: .degrees(120 * Double(index)))
            var path = Path()
            path.move(to: pt(-0.06, 0))
            path.addQuadCurve(to: pt(0.02, 3.6), control: pt(-0.22, 1.0))
            path.addLine(to: pt(0.07, 0))
            path.closeSubpath()
            blade.fill(path, with: .color(steel.color()))
        }
        c.fill(disc(0, base + tall, 0.17), with: .color(steel.mix(.black, 0.12).color()))
        if night { glow(&c, 0, base + tall + 0.2, 0.9, p.red, 0.9) }
    }

    func cottage(_ c: inout GraphicsContext, _ base: Double, _ size: Double, _ salt: Int) {
        let wall = night ? PreviewRGB(0.24, 0.25, 0.36) : PreviewRGB(0.97, 0.94, 0.87)
        let roof = [p.red, p.blue, p.magenta, p.red][salt % 4].mix(PreviewRGB(0.45, 0.25, 0.2), 0.55).mix(.black, night ? 0.5 : 0.05)
        let w = size, h = size * 0.46
        if night { glow(&c, 0, base + h * 0.6, size * 1.6, lamp, 0.55) }
        c.fill(rect(w * 0.2, base + h * 1.2, w * 0.1, h * 0.8), with: .color(wall.mix(.black, 0.3).color()))
        c.fill(rect(-w / 2, base, w, h), with: rise([wall.mix(.black, 0.16), wall], base, base + h))
        c.fill(poly([(-w * 0.58, base + h * 0.94), (-w * 0.38, base + h * 1.75), (w * 0.38, base + h * 1.75), (w * 0.58, base + h * 0.94)]),
               with: rise([roof.mix(.black, 0.2), roof.mix(lit, 0.12)], base + h, base + h * 1.75))
        let pane = night ? lamp.mix(.white, 0.15) : PreviewRGB(0.42, 0.56, 0.70)
        for x in [-0.34, -0.12, 0.24] { c.fill(rect(w * x, base + h * 0.36, w * 0.11, h * 0.34), with: .color(pane.color())) }
        c.fill(rect(w * 0.04, base, w * 0.12, h * 0.62, w * 0.02), with: .color(roof.mix(.black, 0.15).color()))
    }

    func meadow(_ c: inout GraphicsContext) {
        let height = rolling(0.45, 0.22, waves: 3, phase: 0.6)
        for index in 0..<4 {
            let x = [5.0, 17.5, 30, 41][index]
            place(&c, x, reach: 3) { oak(&$0, 0.25, [4.6, 3.6, 5.2, 3.9][index], green.mix(.black, 0.06), index + 40) }
        }
        c.fill(land(height), with: rise([green.mix(.black, 0.3), green.mix(lit, 0.1)], 0, 0.7))
        // A split-rail fence.
        let wood = PreviewRGB(0.56, 0.44, 0.33).mix(.black, night ? 0.58 : 0.05)
        for y in [0.55, 0.85] { c.fill(rect(-1, y, period + 2, 0.075), with: .color(wood.color())) }
        for index in 0..<24 { c.fill(rect(Double(index) * 2 + 0.4, 0, 0.13, 1.08, 0.03), with: across([wood.mix(lit, 0.18), wood.mix(.black, 0.25)], Double(index) * 2 + 0.4, Double(index) * 2 + 0.53)) }
        for index in 0..<7 {
            let x = hash(index, 22) * period
            place(&c, x, reach: 1.5) { shrub(&$0, 0.1, 0.9 + 0.7 * hash(index, 23), green.mix(p.green, 0.1), index + 60) }
        }
        grass(&c, count: 420, height: 0.62, color: green, salt: 30)
        for index in 0..<46 {
            let x = hash(index, 25) * period, y = 0.34 + 0.32 * hash(index, 26)
            c.fill(disc(x, y, 0.055), with: .color([p.yellow, p.red, .white, p.magenta][index % 4].mix(.black, night ? 0.45 : 0).color()))
        }
    }

    // MARK: City

    var tower: PreviewRGB { night ? PreviewRGB(0.085, 0.09, 0.17).mix(p.blue, 0.05) : PreviewRGB(0.52, 0.60, 0.74).mix(p.blue, 0.08) }

    func skyline(_ c: inout GraphicsContext, landmark: Bool) {
        for (layer, blend) in [(0, 0.62), (1, 0.34)] {
            var x = 0.0, index = layer * 100
            while x < period - 1 {
                let wide = min(3.2 + 4.2 * hash(index, 41), period - x)
                var tall = 6 + (layer == 0 ? 15 : 10) * pow(hash(index, 42), 1.6) + (layer == 0 ? 4 : 0)
                if landmark, abs(x + wide / 2 - 60) < 9 { tall = min(tall, 5.5) }
                let wall = tower.mix(haze, blend)
                c.fill(rect(x, -1, wide - 0.25, tall + 1), with: rise([wall.mix(haze, 0.4), wall, wall.mix(lit, 0.06)], 0, tall))
                switch Int(hash(index, 43) * 5) {
                case 0: c.fill(rect(x + wide * 0.25, tall, wide * 0.45, 1.1), with: .color(wall.color()))
                case 1: c.fill(poly([(x, tall), (x + wide - 0.25, tall), (x + wide * 0.5, tall + 2.2)]), with: .color(wall.color()))
                case 2:
                    c.fill(rect(x + wide * 0.45, tall, 0.14, 2.8), with: .color(wall.color()))
                    if night { glow(&c, x + wide * 0.45 + 0.07, tall + 2.8, 0.9, p.red, 0.9) }
                default: break
                }
                let columns = max(1, Int((wide - 0.9) / 0.72)), rows = max(1, Int((tall - 1.2) / 0.95))
                windows(&c, x: x + 0.4, y: 0.8, columns: columns, rows: rows, step: CGSize(width: 0.72, height: 0.95),
                        pane: CGSize(width: 0.34, height: 0.42), salt: index + 500, wall: wall)
                x += wide
                index += 1
            }
        }
        if landmark { place(&c, 60, reach: 12) { observationTower(&$0) } }
        if night { c.fill(rect(-1, 0, period + 2, 9), with: fade(haze, [0.55, 0], 0, 9)) }
    }

    /// The lattice tower from the room's window, close enough here to show its bracing.
    func observationTower(_ c: inout GraphicsContext) {
        let orange = PreviewRGB(1, 0.34, 0.1).mix(p.red, 0.26)
        let steel = night ? orange : orange.mix(.black, 0.1)
        if night { glow(&c, 0, 12, 13, orange, 0.5) }
        let truss = [(5.2, 0.0), (3.6, 3.4), (2.45, 6.6), (1.6, 10), (1.1, 13.4), (0.75, 16.4), (0.5, 19)]
        var rails = Path(), braces = Path()
        for (a, b) in zip(truss, truss.dropFirst()) {
            for side in [-1.0, 1.0] {
                rails.move(to: pt(side * a.0, a.1))
                rails.addLine(to: pt(side * b.0, b.1))
                braces.move(to: pt(side * a.0, a.1))
                braces.addLine(to: pt(-side * b.0, b.1))
            }
            braces.move(to: pt(-b.0, b.1))
            braces.addLine(to: pt(b.0, b.1))
        }
        c.stroke(braces, with: .color(steel.mix(.black, 0.1).color()), lineWidth: 0.17)
        c.stroke(rails, with: .color(steel.mix(.white, 0.08).color()), lineWidth: 0.36)
        c.fill(rect(-0.2, 19, 0.4, 5.6), with: .color(steel.color()))
        c.fill(rect(-0.08, 24, 0.16, 3), with: .color(PreviewRGB.white.color()))
        for (y, wide) in [(9.4, 4.6), (18.2, 2.0)] {
            c.fill(rect(-wide / 2, y, wide, 1.25, 0.16), with: rise([steel, .white, night ? lamp : PreviewRGB(0.85, 0.87, 0.92)], y, y + 1.25))
            c.fill(rect(-wide / 2 + 0.2, y + 0.42, wide - 0.4, 0.36), with: .color((night ? lamp.mix(.white, 0.3) : PreviewRGB(0.35, 0.42, 0.55)).color()))
        }
        if night { glow(&c, 0, 27, 1.8, orange.mix(.white, 0.3), 0.95) }
    }

    func blocks(_ c: inout GraphicsContext) {
        var x = 0.0, index = 0
        while x < period - 0.5 {
            let wide = min(4.2 + 4.0 * hash(index, 51), period - x)
            let tall = 3.2 + 7.6 * pow(hash(index, 52), 1.35)
            let wall = tower.mix([p.magenta, p.blue, p.red, p.cyan][index % 4], night ? 0.08 : 0.12).mix(haze, 0.10)
            c.fill(rect(x, -1, wide - 0.35, tall + 1), with: across([wall.mix(lit, 0.16), wall, wall.mix(.black, 0.18)], x, x + wide))
            c.fill(rect(x - 0.08, tall - 0.18, wide - 0.19, 0.26), with: .color(wall.mix(lit, 0.2).color()))
            // What roofs collect: tanks, ducts, aerials.
            switch Int(hash(index, 53) * 4) {
            case 0:
                let tx = x + wide * 0.3
                for leg in [0.0, 0.7] { c.fill(rect(tx + leg, tall, 0.09, 0.7), with: .color(wall.mix(.black, 0.4).color())) }
                c.fill(rect(tx - 0.1, tall + 0.6, 1.0, 0.95, 0.1), with: across([wall.mix(lit, 0.2), wall.mix(.black, 0.3)], tx, tx + 0.9))
                c.fill(poly([(tx - 0.16, tall + 1.52), (tx + 0.96, tall + 1.52), (tx + 0.4, tall + 2.0)]), with: .color(wall.mix(.black, 0.25).color()))
            case 1:
                c.fill(rect(x + wide * 0.5, tall, 1.3, 0.55), with: .color(wall.mix(.black, 0.22).color()))
                c.fill(rect(x + wide * 0.2, tall, 0.07, 2.0), with: .color(wall.mix(.black, 0.3).color()))
                c.fill(rect(x + wide * 0.2 - 0.35, tall + 1.4, 0.77, 0.06), with: .color(wall.mix(.black, 0.3).color()))
            default:
                c.fill(rect(x + wide * 0.35, tall, wide * 0.3, 0.8), with: .color(wall.mix(.black, 0.12).color()))
            }
            let columns = max(1, Int((wide - 1.0) / 0.86)), rows = max(1, Int((tall - 1.0) / 1.05))
            windows(&c, x: x + 0.5, y: 0.9, columns: columns, rows: rows, step: CGSize(width: 0.86, height: 1.05),
                    pane: CGSize(width: 0.5, height: 0.58), salt: index + 900, wall: wall)
            // A lit sign down the side of some.
            if hash(index, 54) < 0.42, tall > 4.5 {
                let color = [p.magenta, p.cyan, p.red, p.yellow, p.green][index % 5]
                let sx = x + wide - 0.95, h = min(3.4, tall * 0.5), y = tall - h - 0.6
                if night { glow(&c, sx + 0.3, y + h / 2, h * 0.95, color, 0.5) }
                c.fill(rect(sx, y, 0.62, h, 0.1), with: .color(color.mix(.black, 0.55).color()))
                for mark in 0..<Int(h / 0.62) {
                    let my = y + 0.18 + Double(mark) * 0.6, on = color.mix(.white, night ? 0.5 : 0.25)
                    c.fill(rect(sx + 0.13, my, 0.36, 0.1), with: .color(on.color()))
                    c.fill(rect(sx + (mark % 2 == 0 ? 0.13 : 0.39), my, 0.1, 0.38), with: .color(on.color()))
                    c.fill(rect(sx + 0.13, my + 0.28, 0.36, 0.1), with: .color(on.color(mark % 3 == 0 ? 0 : 1)))
                }
            }
            x += wide
            index += 1
        }
        c.fill(rect(-1, 0, period + 2, 3.4), with: fade(haze, [night ? 0.5 : 0.4, 0], 0, 3.4))
    }

    /// Street trees, a kiosk or two, and a wall with the odd poster on it.
    func street(_ c: inout GraphicsContext) {
        let stone = night ? PreviewRGB(0.16, 0.16, 0.24) : PreviewRGB(0.70, 0.70, 0.72)
        c.fill(rect(-1, -1, period + 2, 2.0), with: rise([stone.mix(.black, 0.35), stone], 0, 1.0))
        c.fill(rect(-1, 0.98, period + 2, 0.1), with: .color(stone.mix(lit, 0.3).color()))
        for index in 0..<16 { c.fill(rect(Double(index) * 3, 0, 0.05, 1), with: .color(stone.mix(.black, 0.4).color(0.7))) }
        for (index, x) in [6.0, 27, 38].enumerated() {
            place(&c, x, reach: 3) { local in
                // An awning in the café's colors over a lit counter.
                let stripe = [p.red, p.blue, p.magenta][index].mix(PreviewRGB(0.6, 0.2, 0.2), 0.2).mix(.black, night ? 0.22 : 0)
                let cream = PreviewRGB(0.95, 0.90, 0.80).mix(.black, night ? 0.34 : 0)
                local.fill(rect(-1.5, 0, 3.0, 2.45), with: .color(stone.mix(PreviewRGB(0.35, 0.24, 0.18), 0.6).mix(.black, night ? 0.35 : 0).color()))
                if night { glow(&local, 0, 1.5, 3.2, lamp, 0.55) }
                local.fill(rect(-1.25, 1.0, 2.5, 1.05), with: rise([lamp.mix(PreviewRGB(1, 0.6, 0.3), 0.35), lamp.mix(.white, 0.3)], 1, 2, night ? 1 : 0.55))
                for item in 0..<6 {
                    let ix = -1.05 + Double(item) * 0.4, h = 0.16 + 0.26 * hash(item, 71 + index)
                    local.fill(rect(ix, 1.0, 0.2, h, 0.04), with: .color([p.red, p.green, p.yellow, p.blue, p.magenta, p.cyan][(item + index) % 6].mix(.black, 0.25).color()))
                }
                for band in 0..<8 {
                    let bx = -1.8 + Double(band) * 0.45, tone = band % 2 == 0 ? stripe : cream
                    var flap = Path()
                    flap.move(to: pt(bx * 0.86, 2.75))
                    flap.addLine(to: pt((bx + 0.45) * 0.86, 2.75))
                    flap.addLine(to: pt(bx + 0.45, 2.1))
                    flap.addQuadCurve(to: pt(bx, 2.1), control: pt(bx + 0.225, 1.82))
                    flap.closeSubpath()
                    local.fill(flap, with: rise([tone.mix(.black, 0.22), tone], 1.9, 2.75))
                }
            }
        }
        for (index, x) in [1.5, 13, 18.5, 33, 44].enumerated() {
            place(&c, x, reach: 3) { oak(&$0, 0.3, 3.5 + 0.9 * hash(index, 75), (night ? PreviewRGB(0.10, 0.19, 0.20) : PreviewRGB(0.34, 0.58, 0.34)).mix(p.green, 0.12), index + 80) }
        }
        place(&c, 22.5, reach: 2) { local in
            // A phone box: hash mark on the glass.
            let red = p.red.mix(.black, night ? 0.3 : 0.1)
            local.fill(rect(-0.55, 0, 1.1, 2.6, 0.08), with: across([red.mix(lit, 0.15), red.mix(.black, 0.3)], -0.55, 0.55))
            if night { glow(&local, 0, 1.4, 1.9, lamp, 0.5) }
            local.fill(rect(-0.4, 0.35, 0.8, 1.75), with: .color((night ? lamp : PreviewRGB(0.75, 0.85, 0.92)).color(0.92)))
            hashMark(&local, 0, 1.3, 0.62, red.mix(.black, 0.2))
        }
    }

    /// The rootshell #: two bars across, two leaning up.
    func hashMark(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ size: Double, _ color: PreviewRGB) {
        var mark = Path()
        for side in [-1.0, 1.0] {
            mark.move(to: pt(x - size * 0.5, y + side * size * 0.17))
            mark.addLine(to: pt(x + size * 0.5, y + side * size * 0.17))
            mark.move(to: pt(x + side * size * 0.17 - size * 0.11, y - size * 0.5))
            mark.addLine(to: pt(x + side * size * 0.17 + size * 0.11, y + size * 0.5))
        }
        c.stroke(mark, with: .color(color.color()), style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round))
    }

    // MARK: Alps

    func dusk(_ color: PreviewRGB) -> PreviewRGB { night ? color.mix(PreviewRGB(0.09, 0.12, 0.27), 0.6) : color }

    func peaks(_ c: inout GraphicsContext) {
        for (layer, blend) in [(0, 0.55), (1, 0.12)] {
            for index in 0..<(layer == 0 ? 9 : 7) {
                let count = layer == 0 ? 9.0 : 7.0
                let x = (Double(index) + 0.3 + 0.5 * hash(index, 81 + layer)) / count * period
                let tall = (layer == 0 ? 17.0 : 12) + 8 * hash(index, 83 + layer), half = tall * (0.85 + 0.35 * hash(index, 85))
                place(&c, x, reach: half * 1.3) { local in
                    let spine: [(Double, Double)] = [(0, tall), (1.0, tall * 0.8), (-0.5, tall * 0.62), (1.7, tall * 0.42), (0.6, tall * 0.2), (1.4, -1)]
                    let shoulderL = (-half * (0.42 + 0.1 * hash(index, 87)), tall * 0.52), shoulderR = (half * 0.5, tall * 0.44)
                    let bright = dusk(.white).mix(haze, blend), pale = dusk(PreviewRGB(0.74, 0.84, 0.97)).mix(haze, blend)
                    let shade = dusk(PreviewRGB(0.58, 0.69, 0.90)).mix(haze, blend), deep = dusk(PreviewRGB(0.36, 0.47, 0.70)).mix(haze, blend)
                    local.fill(poly(spine + [(-half, -1), shoulderL]), with: rise([pale, bright, bright], 0, tall))
                    local.fill(poly(spine + [(half, -1), shoulderR]), with: rise([deep, shade], 0, tall))
                    // Rock showing through on both faces.
                    for rib in 0..<7 {
                        let t = 0.16 + 0.11 * Double(rib), y = tall * (1 - t), side = rib % 2 == 0 ? -1.0 : 1.0
                        let rx = side * half * t * (0.25 + 0.4 * hash(rib, 88 + index))
                        local.fill(poly([(rx, y), (rx + side * 0.7, y - 1.2), (rx + side * 0.35, y - 2.8), (rx - side * 0.3, y - 1.5)]),
                                   with: .color(deep.mix(PreviewRGB(0.25, 0.27, 0.36), 0.45).color(0.75)))
                    }
                }
            }
        }
        c.fill(rect(-1, 0, period + 2, 8), with: fade(haze, [0.75, 0], 0, 8))
    }

    var pine: PreviewRGB { dusk(PreviewRGB(0.15, 0.34, 0.30)).mix(p.green, 0.08) }

    func chalets(_ c: inout GraphicsContext) {
        let snow = dusk(PreviewRGB(0.96, 0.98, 1)), blue = dusk(PreviewRGB(0.66, 0.78, 0.95))
        let back = rolling(4.2, 1.7, waves: 2, phase: 2.0), front = rolling(1.7, 0.9, waves: 3, phase: 0.4)
        c.fill(land(back), with: rise([blue, blue.mix(snow, 0.5), snow], 0, 5.8))
        for index in 0..<40 {
            let x = (Double(index) + hash(index, 91)) / 40 * period, size = 2.2 + 1.5 * hash(index, 92)
            place(&c, x, reach: 1.5) { fir(&$0, back(x) - 0.4 - 1.3 * hash(index, 93), size, pine.mix(haze, 0.3), snow: snow.mix(haze, 0.15)) }
        }
        c.fill(land(front), with: rise([blue, snow], 0, 2.4))
        for (index, x) in [12.0, 44, 71].enumerated() {
            place(&c, x, reach: 4) { local in
                let base = front(x) - 0.2, w = 3.6, wood = PreviewRGB(0.46, 0.30, 0.20).mix(.black, night ? 0.45 : 0)
                if night { glow(&local, 0, base + 1.1, 4.2, lamp, 0.55) }
                local.fill(rect(-w / 2, base, w, 1.5), with: rise([wood.mix(.black, 0.25), wood], base, base + 1.5))
                local.fill(poly([(-w / 2, base + 1.5), (w / 2, base + 1.5), (0, base + 2.9)]), with: .color(wood.mix(lit, 0.08).color()))
                for px in [-1.25, -0.2, 0.85] { local.fill(rect(px, base + 0.6, 0.45, 0.5), with: .color((night ? lamp.mix(.white, 0.2) : PreviewRGB(0.45, 0.58, 0.72)).color())) }
                local.fill(rect(-0.2, base + 1.75, 0.4, 0.45), with: .color((night ? lamp : PreviewRGB(0.45, 0.58, 0.72)).color()))
                var roof = Path()
                roof.move(to: pt(-w * 0.64, base + 1.25)); roof.addLine(to: pt(0, base + 3.0)); roof.addLine(to: pt(w * 0.64, base + 1.25))
                local.stroke(roof, with: .color(snow.color()), style: StrokeStyle(lineWidth: 0.42, lineCap: .round, lineJoin: .round))
                local.fill(rect(0.8, base + 2.3, 0.36, 1.1), with: .color(wood.mix(.black, 0.2).color()))
                _ = index
            }
        }
    }

    func drifts(_ c: inout GraphicsContext) {
        let snow = dusk(PreviewRGB(0.97, 0.99, 1)), blue = dusk(PreviewRGB(0.70, 0.81, 0.96))
        for (index, x) in [3.0, 9.5, 11.8, 21, 28, 30.4, 40, 45.4].enumerated() {
            place(&c, x, reach: 3) { fir(&$0, 0.2, 3.4 + 2.2 * hash(index, 95), pine, snow: snow) }
        }
        let bank = rolling(0.75, 0.42, waves: 3, phase: 1.4)
        c.fill(land(bank), with: rise([blue, snow], 0, 1.05))
        for index in 0..<9 {
            let x = hash(index, 96) * period, size = 0.4 + 0.5 * hash(index, 97)
            place(&c, x, reach: 1) { local in
                local.fill(Path(ellipseIn: CGRect(x: -size, y: -0.2, width: size * 2, height: size * 1.4)), with: rise([blue.mix(.black, 0.06), snow], 0, size * 1.2))
            }
        }
        // Red snow poles marking the verge.
        for index in 0..<6 {
            let x = Double(index) * 8 + 2
            c.fill(rect(x, 0, 0.08, 2.1), with: .color(p.red.mix(.black, night ? 0.35 : 0).color()))
            c.fill(rect(x, 1.55, 0.08, 0.28), with: .color(snow.color()))
        }
    }

    // MARK: Forest

    var needle: PreviewRGB { night ? PreviewRGB(0.05, 0.13, 0.12).mix(p.green, 0.08) : PreviewRGB(0.17, 0.42, 0.28).mix(p.green, 0.14) }

    func ranges(_ c: inout GraphicsContext) {
        for (base, swell, waves, phase, blend) in [(12.5, 5.0, 2.0, 1.0, 0.82), (8.0, 3.4, 3.0, 3.4, 0.62), (4.4, 2.2, 4.0, 5.2, 0.42)] {
            let height = rolling(base, swell, waves: waves, phase: phase), tone = needle.mix(haze, blend)
            c.fill(land(height), with: rise([tone.mix(haze, 0.5), tone], 0, base + swell))
            var teeth = Path()
            let count = 190
            for index in 0..<count {
                let x = (Double(index) + hash(index, 101)) / Double(count) * period, size = 0.9 + 1.5 * hash(index, 102)
                teeth.addPath(poly([(x - size * 0.3, height(x) - 0.3), (x, height(x) + size), (x + size * 0.3, height(x) - 0.3)]))
            }
            c.fill(teeth, with: .color(tone.color()))
        }
        c.fill(rect(-1, 0, period + 2, 7), with: fade(haze.mix(.white, night ? 0 : 0.3), [0.6, 0], 0, 7))
    }

    func timber(_ c: inout GraphicsContext) {
        for (layer, blend) in [(0, 0.42), (1, 0.18)] {
            for index in 0..<(layer == 0 ? 46 : 34) {
                let count = layer == 0 ? 46.0 : 34.0
                let x = (Double(index) + hash(index, 105 + layer)) / count * period
                let size = (layer == 0 ? 6.2 : 4.0) + 3.4 * hash(index, 107 + layer)
                place(&c, x, reach: 3) { fir(&$0, -0.1, size, needle.mix(haze, blend)) }
            }
            c.fill(rect(-1, 0, period + 2, 3.4), with: fade(haze.mix(.white, night ? 0 : 0.35), [layer == 0 ? 0.5 : 0.28, 0], 0, 3.4))
        }
        // A fire lookout above the trees.
        place(&c, 56, reach: 4) { local in
            let wood = PreviewRGB(0.40, 0.28, 0.20).mix(.black, night ? 0.45 : 0)
            var legs = Path()
            for side in [-1.0, 1.0] {
                legs.move(to: pt(side * 1.5, 0)); legs.addLine(to: pt(side * 1.0, 8.2))
                legs.move(to: pt(side * 1.45, 1)); legs.addLine(to: pt(-side * 1.2, 4.4)); legs.addLine(to: pt(side * 1.05, 8))
            }
            local.stroke(legs, with: .color(wood.color()), lineWidth: 0.2)
            if night { glow(&local, 0, 9.4, 4.6, lamp, 0.6) }
            local.fill(rect(-1.9, 8.1, 3.8, 0.22), with: .color(wood.mix(lit, 0.1).color()))
            local.fill(rect(-1.3, 8.3, 2.6, 1.9), with: .color(wood.color()))
            local.fill(rect(-1.15, 9.0, 2.3, 0.85), with: .color((night ? lamp.mix(.white, 0.2) : PreviewRGB(0.62, 0.78, 0.86)).color()))
            for x in [-0.4, 0.36] { local.fill(rect(x, 9.0, 0.07, 0.85), with: .color(wood.color())) }
            local.fill(poly([(-2.0, 10.1), (2.0, 10.1), (0, 11.4)]), with: .color(p.red.mix(PreviewRGB(0.4, 0.2, 0.15), 0.5).mix(.black, night ? 0.4 : 0).color()))
        }
    }

    func thicket(_ c: inout GraphicsContext) {
        for (index, x) in [2.4, 8.6, 14, 24.5, 27.8, 36.5, 43].enumerated() {
            place(&c, x, reach: 3) { fir(&$0, 0.1, 4.6 + 2.6 * hash(index, 111), needle) }
        }
        c.fill(land(rolling(0.42, 0.2, waves: 3, phase: 2)), with: rise([needle.mix(.black, 0.4), needle.mix(lit, 0.08)], 0, 0.6))
        for index in 0..<14 {
            let x = hash(index, 113) * period
            place(&c, x, reach: 1.4) { local in
                // A fern: arching fronds from one crown.
                for frond in 0..<9 {
                    let angle = (Double(frond) - 4) * 0.33, long = 0.85 + 0.5 * hash(frond, 114 + index)
                    var path = Path()
                    path.move(to: pt(0, 0.05))
                    path.addQuadCurve(to: pt(sin(angle) * long, cos(angle) * long * 0.75), control: pt(sin(angle) * long * 0.35, cos(angle) * long * 0.95))
                    local.stroke(path, with: .color(needle.mix(lit, 0.10 + 0.05 * Double(frond % 3)).color()), style: StrokeStyle(lineWidth: 0.11, lineCap: .round))
                }
            }
        }
        for (index, x) in [11.0, 20, 32.4, 40].enumerated() {
            place(&c, x, reach: 1) { local in
                // Red-capped mushrooms in the leaf litter.
                for (dx, s) in [(0.0, 0.5), (0.5, 0.33)] {
                    local.fill(rect(dx - s * 0.13, 0, s * 0.26, s * 0.85, s * 0.08), with: .color(PreviewRGB(0.93, 0.88, 0.78).mix(.black, night ? 0.45 : 0).color()))
                    var cap = Path()
                    cap.move(to: pt(dx - s * 0.5, s * 0.72))
                    cap.addCurve(to: pt(dx + s * 0.5, s * 0.72), control1: pt(dx - s * 0.45, s * 1.45), control2: pt(dx + s * 0.45, s * 1.45))
                    cap.closeSubpath()
                    local.fill(cap, with: .color(p.red.mix(.black, night ? 0.35 : 0.05).color()))
                    for (sx, sy) in [(-0.2, 0.95), (0.08, 1.1), (0.26, 0.85)] { local.fill(disc(dx + sx * s, sy * s, s * 0.07), with: .color(PreviewRGB.white.color(night ? 0.55 : 0.9))) }
                }
                _ = index
            }
        }
        grass(&c, count: 360, height: 0.5, color: needle, salt: 118)
        if night {
            for index in 0..<16 { glow(&c, hash(index, 116) * period, 0.6 + 2.6 * hash(index, 117), 0.34, PreviewRGB(0.85, 1, 0.45), 0.95) }
        }
    }

    // MARK: Coast

    func headlands(_ c: inout GraphicsContext) {
        let ground = (night ? PreviewRGB(0.09, 0.13, 0.20) : PreviewRGB(0.40, 0.55, 0.48)).mix(haze, 0.45)
        for (index, spec) in [(20.0, 26.0, 5.4), (98, 34, 7.2)].enumerated() {
            place(&c, spec.0, reach: spec.1) { local in
                var head = Path()
                head.move(to: pt(-spec.1, -1))
                head.addCurve(to: pt(spec.1 * 0.1, spec.2), control1: pt(-spec.1 * 0.6, 0.5), control2: pt(-spec.1 * 0.35, spec.2))
                head.addCurve(to: pt(spec.1 * 0.55, -1), control1: pt(spec.1 * 0.36, spec.2), control2: pt(spec.1 * 0.42, spec.2 * 0.4))
                head.closeSubpath()
                local.fill(head, with: rise([ground.mix(haze, 0.4), ground, ground.mix(lit, 0.12)], 0, spec.2))
                guard index == 1 else { return }
                // The lighthouse from the seaside room.
                let base = spec.2 - 0.4, white = night ? PreviewRGB(0.56, 0.59, 0.72) : .white
                local.fill(poly([(-0.95, base), (0.95, base), (0.6, base + 7), (-0.6, base + 7)]), with: across([white, white.mix(.black, 0.24)], -0.9, 0.9))
                for (y, w) in [(1.4, 0.9), (4.2, 0.74)] {
                    local.fill(poly([(-w, base + y), (w, base + y), (w - 0.08, base + y + 1.3), (-w + 0.08, base + y + 1.3)]), with: .color(p.red.mix(.black, night ? 0.35 : 0).color()))
                }
                local.fill(rect(-0.85, base + 7, 1.7, 0.22), with: .color(white.mix(.black, 0.4).color()))
                if night { glow(&local, 0, base + 7.8, 7, lamp, 0.85) }
                local.fill(rect(-0.42, base + 7.2, 0.84, 1.1), with: .color(lamp.mix(.white, 0.4).color()))
                local.fill(poly([(-0.62, base + 8.3), (0.62, base + 8.3), (0, base + 9.1)]), with: .color(p.red.mix(.black, night ? 0.4 : 0.1).color()))
            }
        }
    }

    func sea(_ c: inout GraphicsContext) {
        let deep = (night ? PreviewRGB(0.03, 0.07, 0.17) : PreviewRGB(0.07, 0.32, 0.60)).mix(p.blue, 0.12)
        let shallow = (night ? PreviewRGB(0.10, 0.18, 0.34) : PreviewRGB(0.28, 0.66, 0.82)).mix(p.cyan, 0.15)
        c.fill(rect(-1, -1, period + 2, 1.88), with: rise([shallow, deep, deep.mix(haze, 0.3)], 0, 0.88))
        var crests = Path()
        for index in 0..<240 {
            let depth = pow(hash(index, 121), 1.5), x = hash(index, 122) * period, wide = (0.4 + 1.6 * hash(index, 123)) * (1.2 - depth)
            crests.addPath(rect(x, depth * 0.82, wide, 0.02 + 0.03 * (1 - depth), 0.02))
        }
        c.fill(crests, with: .color((night ? PreviewRGB(0.75, 0.82, 1) : .white).color(night ? 0.32 : 0.55)))
        for (index, x) in [22.0, 49, 78].enumerated() {
            let size = [2.6, 1.8, 3.2][index]
            place(&c, x, reach: 3) { local in
                let hull = PreviewRGB(0.36, 0.22, 0.18).mix(.black, night ? 0.4 : 0), cloth = night ? PreviewRGB(0.52, 0.56, 0.72) : PreviewRGB.white
                local.fill(poly([(-size * 0.34, 0.75), (size * 0.36, 0.75), (size * 0.26, 0.42), (-size * 0.26, 0.42)]), with: .color(hull.color()))
                local.fill(poly([(0.05, 0.85), (0.05, size + 0.75), (size * 0.34, 0.95)]), with: across([cloth, cloth.mix(.black, 0.12)], 0, size * 0.34))
                local.fill(poly([(-0.06, 0.95), (-0.06, size * 0.86 + 0.7), (-size * 0.3, 1.0)]), with: .color([p.red, p.yellow, p.cyan][index].mix(cloth, 0.35).color()))
                if night { glow(&local, 0, size + 0.8, 0.8, lamp, 0.9) }
            }
        }
    }

    func palms(_ c: inout GraphicsContext) {
        let sand = night ? PreviewRGB(0.27, 0.26, 0.34) : PreviewRGB(0.96, 0.87, 0.66)
        let leaf = night ? PreviewRGB(0.09, 0.20, 0.20) : PreviewRGB(0.22, 0.56, 0.32).mix(p.green, 0.15)
        for (index, x) in [6.0, 9.4, 22, 35.5, 37.8].enumerated() {
            let tall = 3.8 + 1.5 * hash(index, 131), lean = (hash(index, 132) - 0.35) * 1.5
            place(&c, x, reach: 4) { local in
                let bark = PreviewRGB(0.52, 0.40, 0.29).mix(.black, night ? 0.55 : 0)
                var trunk = Path()
                trunk.move(to: pt(-0.17, 0))
                trunk.addQuadCurve(to: pt(lean - 0.09, tall), control: pt(lean * 0.2 - 0.1, tall * 0.6))
                trunk.addLine(to: pt(lean + 0.09, tall))
                trunk.addQuadCurve(to: pt(0.2, 0), control: pt(lean * 0.2 + 0.14, tall * 0.6))
                trunk.closeSubpath()
                local.fill(trunk, with: across([bark.mix(lit, 0.2), bark.mix(.black, 0.25)], -0.2, 0.3))
                for frond in 0..<11 {
                    let angle = (Double(frond) / 10 - 0.5) * 4.2, long = 1.7 + 0.5 * hash(frond, 133 + index)
                    let tip = pt(lean + sin(angle) * long, tall + cos(angle) * long * 0.62 - abs(sin(angle)) * 0.55)
                    let bend = pt(lean + sin(angle) * long * 0.55, tall + cos(angle) * long * 0.62 + 0.42)
                    var blade = Path()
                    blade.move(to: pt(lean, tall))
                    blade.addQuadCurve(to: tip, control: bend)
                    blade.addQuadCurve(to: pt(lean, tall - 0.06), control: pt(bend.x, bend.y - 0.42))
                    blade.closeSubpath()
                    local.fill(blade, with: .color((frond % 2 == 0 ? leaf : leaf.mix(lit, 0.2)).color()))
                }
                for (dx, dy) in [(-0.13, -0.16), (0.12, -0.18), (0.0, -0.26)] { local.fill(disc(lean + dx, tall + dy, 0.12), with: .color(bark.mix(.black, 0.25).color())) }
            }
        }
        // Only a low dune, so the water shows between the trees.
        c.fill(land(rolling(0.30, 0.16, waves: 3, phase: 0.2)), with: rise([sand.mix(.black, 0.16), sand.mix(lit, 0.2)], 0, 0.5))
        grass(&c, count: 150, height: 0.75, color: leaf.mix(sand, 0.35), salt: 136)
        for (index, x) in [15.0, 29.4].enumerated() {
            place(&c, x, reach: 2) { local in
                // A beach umbrella in two theme colors.
                let one = [p.red, p.blue][index].mix(.black, night ? 0.35 : 0), two = PreviewRGB(0.97, 0.95, 0.9).mix(.black, night ? 0.45 : 0)
                local.fill(rect(-0.03, 0.2, 0.06, 1.9), with: .color(two.mix(.black, 0.2).color()))
                for slice in 0..<6 {
                    let a = -1.25 + Double(slice) * 2.5 / 6, b = a + 2.5 / 6
                    var panel = Path()
                    panel.move(to: pt(0, 2.45))
                    panel.addQuadCurve(to: pt(a, 1.65), control: pt(a * 0.75, 2.4))
                    panel.addQuadCurve(to: pt(b, 1.65), control: pt((a + b) / 2, 1.78))
                    panel.addQuadCurve(to: pt(0, 2.45), control: pt(b * 0.75, 2.4))
                    local.fill(panel, with: .color((slice % 2 == 0 ? one : two).color()))
                }
            }
        }
    }

    // MARK: Desert

    var sandstone: PreviewRGB { night ? PreviewRGB(0.34, 0.20, 0.25) : PreviewRGB(0.88, 0.54, 0.33).mix(p.yellow, 0.1) }

    func mesas(_ c: inout GraphicsContext) {
        for (layer, blend) in [(0, 0.6), (1, 0.22)] {
            for index in 0..<(layer == 0 ? 6 : 5) {
                let count = layer == 0 ? 6.0 : 5.0
                let x = (Double(index) + 0.2 + 0.6 * hash(index, 141 + layer)) / count * period
                let tall = (layer == 0 ? 8.0 : 7) + 8 * hash(index, 143 + layer), half = 2.2 + 8 * hash(index, 145 + layer)
                place(&c, x, reach: half + 9) { local in
                    let rock = sandstone.mix(haze, blend)
                    let top = tall, bench = tall * 0.42
                    let shape = poly([(-half - 5.5, -1), (-half - 1.6, bench), (-half - 0.7, bench + 0.4), (-half, top - 0.5), (-half + 0.6, top), (half - 0.9, top), (half, top - 0.7),
                                      (half + 0.5, bench + 0.5), (half + 1.9, bench), (half + 6, -1)])
                    local.fill(shape, with: across([rock.mix(lit, 0.20), rock, rock.mix(.black, 0.24)], -half - 3, half + 3))
                    var strata = local
                    strata.clip(to: shape)
                    for (y, thick, dark) in [(0.94, 0.05, 0.16), (0.8, 0.035, 0.12), (0.68, 0.06, 0.1), (0.53, 0.03, 0.14), (0.30, 0.03, 0.08)] {
                        strata.fill(rect(-half - 8, tall * y, half * 2 + 16, tall * thick), with: .color(rock.mix(PreviewRGB(0.4, 0.14, 0.12), 0.6).color(dark * 2.4)))
                    }
                    for crack in 0..<Int(half * 1.4) {
                        let cx = -half + Double(crack) / 0.7 + hash(crack, 147) * 0.8
                        strata.fill(rect(cx, bench, 0.16, tall - bench), with: rise([rock.mix(.black, 0.1), rock.mix(.black, 0.36)], bench, tall, 0.55))
                    }
                }
            }
        }
        c.fill(rect(-1, 0, period + 2, 6), with: fade(haze, [0.6, 0], 0, 6))
    }

    func dunes(_ c: inout GraphicsContext) {
        let sand = sandstone.mix(lit, 0.18)
        for (layer, base) in [(0, 3.2), (1, 1.6)] {
            let blend = layer == 0 ? 0.3 : 0.06
            for index in 0..<6 {
                let x = (Double(index) + 0.5 * hash(index, 151 + layer)) / 6 * period, half = 13 + 6 * hash(index, 153 + layer), tall = base * (0.8 + 0.6 * hash(index, 155 + layer))
                place(&c, x, reach: half * 1.2) { local in
                    var lee = Path()
                    lee.move(to: pt(0, tall))
                    lee.addQuadCurve(to: pt(half, -1), control: pt(half * 0.4, tall * 0.25))
                    lee.addLine(to: pt(half * 0.1, -1))
                    lee.addQuadCurve(to: pt(0, tall), control: pt(half * 0.16, tall * 0.5))
                    local.fill(lee, with: .color(sand.mix(.black, 0.24).mix(haze, blend).color()))
                    var face = Path()
                    face.move(to: pt(-half, -1))
                    face.addQuadCurve(to: pt(0, tall), control: pt(-half * 0.3, tall * 0.45))
                    face.addQuadCurve(to: pt(half * 0.1, -1), control: pt(half * 0.16, tall * 0.5))
                    face.closeSubpath()
                    local.fill(face, with: rise([sand.mix(haze, blend), sand.mix(lit, 0.28).mix(haze, blend)], 0, tall))
                }
            }
        }
    }

    func cacti(_ c: inout GraphicsContext) {
        let skin = night ? PreviewRGB(0.10, 0.20, 0.19) : PreviewRGB(0.25, 0.48, 0.32).mix(p.green, 0.12)
        for (index, x) in [4.0, 15.5, 27, 34.5, 44].enumerated() {
            let tall = 3.0 + 1.9 * hash(index, 161)
            place(&c, x, reach: 2) { local in
                func limb(_ path: Path, _ width: Double) {
                    local.stroke(path, with: .color(skin.mix(.black, 0.28).color()), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    local.stroke(path.offsetBy(dx: -width * 0.12, dy: 0), with: .color(skin.color()), style: StrokeStyle(lineWidth: width * 0.68, lineCap: .round, lineJoin: .round))
                    local.stroke(path.offsetBy(dx: -width * 0.22, dy: 0), with: .color(skin.mix(lit, 0.3).color()), style: StrokeStyle(lineWidth: width * 0.13, lineCap: .round, lineJoin: .round))
                    local.stroke(path.offsetBy(dx: width * 0.08, dy: 0), with: .color(skin.mix(.black, 0.3).color(0.7)), style: StrokeStyle(lineWidth: width * 0.07, lineCap: .round, lineJoin: .round))
                }
                for (side, from, up) in [(-1.0, 0.38, 0.32), (1.0, 0.5, 0.36)] where index != 3 || side > 0 {
                    var arm = Path()
                    arm.move(to: pt(0, tall * from))
                    arm.addQuadCurve(to: pt(side * 0.78, tall * from + 0.42), control: pt(side * 0.78, tall * from))
                    arm.addLine(to: pt(side * 0.78, tall * (from + up)))
                    limb(arm, 0.40)
                }
                limb(Path { $0.move(to: pt(0, 0)); $0.addLine(to: pt(0, tall)) }, 0.60)
                if index % 2 == 0 { for dx in [-0.16, 0.02, 0.18] { local.fill(disc(dx, tall + 0.30, 0.09), with: .color(p.magenta.mix(.white, 0.2).mix(.black, night ? 0.3 : 0).color())) } }
            }
        }
        c.fill(land(rolling(0.38, 0.2, waves: 3, phase: 0.9)), with: rise([sandstone.mix(.black, 0.2), sandstone.mix(lit, 0.22)], 0, 0.55))
        for index in 0..<13 {
            let x = hash(index, 163) * period, size = 0.3 + 0.55 * hash(index, 164)
            place(&c, x, reach: 1) { local in
                if index % 3 == 0 {
                    // An agave.
                    for blade in 0..<9 {
                        let a = (Double(blade) - 4) * 0.36
                        local.fill(poly([(-0.07, 0.1), (sin(a) * size * 1.7, 0.1 + cos(a) * size * 1.5), (0.07, 0.1)]), with: .color(skin.mix(p.cyan, 0.2).mix(lit, 0.08 * Double(blade % 3)).color()))
                    }
                } else {
                    let rock = sandstone.mix(.black, 0.26)
                    local.fill(poly([(-size, 0), (-size * 0.7, size * 0.7), (size * 0.1, size * 0.95), (size * 0.8, size * 0.5), (size, 0)]), with: across([rock.mix(lit, 0.25), rock.mix(.black, 0.3)], -size, size))
                }
            }
        }
    }

    // MARK: Moon base

    var regolith: PreviewRGB { PreviewRGB(0.46, 0.44, 0.52).mix(p.magenta, 0.06) }

    func craterRim(_ c: inout GraphicsContext) {
        for (base, swell, waves, phase, blend) in [(6.5, 4.4, 3.0, 0.8, 0.55), (3.0, 2.4, 5.0, 2.6, 0.22)] {
            let height = rolling(base, swell, waves: waves, phase: phase), tone = regolith.mix(look.sky.low, blend).mix(.black, 0.2)
            let shape = land(height)
            c.fill(shape, with: rise([tone.mix(.black, 0.45), tone], 0, base + swell))
            c.stroke(shape, with: .color(p.cyan.mix(.white, 0.45).color(0.45)), lineWidth: 0.10)
        }
        place(&c, 74, reach: 5) { local in
            // A rocket on its pad.
            let hull = PreviewRGB(0.90, 0.91, 0.95)
            glow(&local, 0, 6, 8, p.cyan, 0.32)
            local.fill(rect(2.0, 1, 0.3, 11), with: .color(regolith.mix(.black, 0.5).color()))
            for y in stride(from: 2.0, to: 12, by: 2) { local.fill(rect(0.8, y, 1.4, 0.16), with: .color(regolith.mix(.black, 0.5).color())) }
            var body = Path()
            body.move(to: pt(-1, 2))
            body.addLine(to: pt(-1, 9)); body.addQuadCurve(to: pt(0, 13.4), control: pt(-1, 11.8)); body.addQuadCurve(to: pt(1, 9), control: pt(1, 11.8)); body.addLine(to: pt(1, 2))
            body.closeSubpath()
            local.fill(body, with: across([hull, hull.mix(.black, 0.12), hull.mix(.black, 0.5)], -1, 1))
            local.fill(rect(-1, 8.4, 2, 0.5), with: .color(p.red.color()))
            local.fill(disc(0, 10.2, 0.36), with: .color(p.cyan.mix(.white, 0.4).color()))
            for side in [-1.0, 1.0] { local.fill(poly([(side * 0.9, 4.6), (side * 2.0, 1.4), (side * 0.9, 2.2)]), with: .color(p.red.mix(.black, 0.2).color())) }
        }
    }

    func colony(_ c: inout GraphicsContext) {
        let height = rolling(1.0, 0.7, waves: 3, phase: 0.5)
        c.fill(land(height), with: rise([regolith.mix(.black, 0.62), regolith.mix(.black, 0.42)], 0, 1.7))
        for (index, spec) in [(9.0, 3.4), (16.5, 2.2), (39.0, 4.2), (47.5, 2.6), (70, 3.0), (82, 3.8)].enumerated() {
            let (x, r) = spec
            place(&c, x, reach: r * 2) { local in
                let base = 0.6, tint = [p.cyan, p.blue, p.magenta][index % 3]
                glow(&local, 0, base + r * 0.4, r * 1.9, tint, 0.35)
                var dome = Path()
                dome.addArc(center: pt(0, base), radius: r, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                dome.closeSubpath()
                local.fill(dome, with: .radialGradient(Gradient(colors: [lamp.mix(.white, 0.2).color(0.85), tint.mix(.black, 0.35).color(0.85), tint.mix(.black, 0.6).color(0.92)]),
                                                       center: pt(0, base), startRadius: 0, endRadius: r))
                var ribs = Path()
                for rib in 1..<6 {
                    let a = Double(rib) * .pi / 6
                    ribs.move(to: pt(0, base + r)); ribs.addQuadCurve(to: pt(cos(a) * r * 1.0, base), control: pt(cos(a) * r * 1.05, base + r * 0.72))
                }
                for ring in [0.38, 0.7] { ribs.move(to: pt(-r * sqrt(1 - ring * ring), base + r * ring)); ribs.addLine(to: pt(r * sqrt(1 - ring * ring), base + r * ring)) }
                local.stroke(ribs, with: .color(PreviewRGB.white.color(0.32)), lineWidth: 0.06)
                local.stroke(dome, with: .color(PreviewRGB.white.color(0.55)), lineWidth: 0.09)
                for tree in 0..<3 { local.fill(disc((Double(tree) - 1) * r * 0.4, base + r * 0.2, r * 0.15), with: .color(p.green.mix(.black, 0.25).color(0.85))) }
                local.fill(rect(-r * 1.06, base - 0.5, r * 2.12, 0.62, 0.1), with: .color(regolith.mix(.white, 0.25).color()))
            }
        }
        for x in [28.0, 60] {
            place(&c, x, reach: 3) { local in
                // A dish listening to home.
                local.fill(rect(-0.09, 0, 0.18, 4.6), with: .color(regolith.mix(.white, 0.2).color()))
                var dish = Path()
                dish.move(to: pt(-1.5, 5.9)); dish.addQuadCurve(to: pt(1.1, 4.3), control: pt(-0.9, 3.9)); dish.closeSubpath()
                local.fill(dish, with: .color(PreviewRGB(0.86, 0.88, 0.94).color()))
                glow(&local, 0.35, 6.1, 0.8, p.red, 1)
            }
        }
    }

    func boulders(_ c: inout GraphicsContext) {
        c.fill(land(rolling(0.32, 0.18, waves: 3, phase: 1.3)), with: rise([regolith.mix(.black, 0.5), regolith.mix(.black, 0.12)], 0, 0.5))
        for index in 0..<18 {
            let x = hash(index, 171) * period, size = 0.25 + 0.95 * pow(hash(index, 172), 2)
            place(&c, x, reach: 1.6) { local in
                let rock = regolith.mix(.black, 0.12)
                local.fill(poly([(-size, 0), (-size * 0.85, size * 0.6), (-size * 0.2, size * 1.05), (size * 0.55, size * 0.8), (size, size * 0.2), (size * 0.95, 0)]),
                           with: across([rock.mix(.white, 0.25), rock, rock.mix(.black, 0.6)], -size, size))
                local.fill(disc(-size * 0.2, size * 0.5, size * 0.15), with: .color(rock.mix(.black, 0.3).color(0.7)))
            }
        }
        for index in 0..<6 {
            let x = Double(index) * 8 + 4
            c.fill(rect(x - 0.06, 0, 0.12, 1.25, 0.04), with: .color(regolith.mix(.white, 0.35).color()))
            glow(&c, x, 1.32, 0.75, p.cyan, 0.95)
            c.fill(disc(x, 1.32, 0.10), with: .color(p.cyan.mix(.white, 0.6).color()))
        }
    }

    // MARK: Castle

    var ink: PreviewRGB { p.background.mix(.black, 0.62).mix(p.magenta, 0.05) }

    func castles(_ c: inout GraphicsContext) {
        c.fill(land(rolling(7.5, 5.0, waves: 3, phase: 2)), with: rise([ink.mix(haze, 0.62), ink.mix(haze, 0.42)], 0, 12))
        let front = rolling(3.6, 2.6, waves: 2, phase: 4)
        place(&c, 58, reach: 14) { local in
            let stone = ink.mix(haze, 0.10)
            glow(&local, 0, 11, 13, p.red.mix(p.magenta, 0.4), 0.30)
            for (x, w, h) in [(-8.0, 2.4, 10.0), (-4.8, 3.2, 14), (0, 4.4, 18.5), (4.6, 3.0, 13), (7.8, 2.2, 9.2)] {
                local.fill(rect(x - w / 2, 0, w, h), with: across([stone.mix(p.red, 0.10), stone, stone.mix(.black, 0.3)], x - w / 2, x + w / 2))
                local.fill(poly([(x - w * 0.7, h), (x + w * 0.7, h), (x, h + w * 1.7)]), with: across([stone.mix(p.red, 0.16), stone.mix(.black, 0.35)], x - w * 0.7, x + w * 0.7))
                for row in 0..<Int(h / 3.4) {
                    let y = h - 2.2 - Double(row) * 3
                    glow(&local, x, y + 0.5, 1.3, lamp, 0.6)
                    local.fill(rect(x - 0.24, y, 0.48, 1.05, 0.24), with: .color(lamp.mix(.white, 0.1).color()))
                }
            }
            local.fill(rect(-9.5, 0, 19, 6.2), with: .color(stone.color()))
            for tooth in 0..<14 { local.fill(rect(-9.5 + Double(tooth) * 1.4, 6.2, 0.75, 0.8), with: .color(stone.color())) }
            local.fill(rect(-1.1, 3.0, 2.2, 3.0, 1.1), with: .color(lamp.mix(p.red, 0.35).color(0.9)))
        }
        c.fill(land(front), with: rise([ink.mix(haze, 0.25), ink], 0, 5))
    }

    func village(_ c: inout GraphicsContext) {
        c.fill(land(rolling(1.4, 0.9, waves: 2, phase: 0.7)), with: .color(ink.mix(haze, 0.12).color()))
        for index in 0..<9 {
            let x = (Double(index) + 0.2 + 0.5 * hash(index, 181)) / 9 * period, w = 2.2 + 1.3 * hash(index, 182), h = 2.2 + 1.9 * hash(index, 183)
            place(&c, x, reach: 5) { local in
                // Crooked houses, every one leaning its own way.
                local.concatenate(CGAffineTransform(a: 1, b: 0, c: (hash(index, 184) - 0.5) * 0.16, d: 1, tx: 0, ty: 0))
                let wall = ink.mix(haze, 0.08)
                local.fill(rect(-w / 2, 0, w, h + 0.6), with: .color(wall.color()))
                local.fill(poly([(-w * 0.72, h + 0.4), (w * 0.72, h + 0.4), (w * 0.12, h + w * 1.35)]), with: across([wall.mix(p.magenta, 0.12), wall.mix(.black, 0.3)], -w, w))
                local.fill(rect(w * 0.3, h + w * 0.4, 0.34, 1.4), with: .color(wall.color()))
                for (px, py) in [(-0.28, 0.62), (0.12, 0.62), (-0.08, 0.28)] where hash(index * 3 + Int(px * 10), 185) < 0.75 {
                    glow(&local, w * px + 0.22, h * py + 0.35, 1.3, lamp, 0.65)
                    local.fill(rect(w * px, h * py, 0.44, 0.7, 0.1), with: .color(lamp.color()))
                }
            }
        }
    }

    func graveyard(_ c: inout GraphicsContext) {
        for (index, x) in [4.5, 19, 33.5].enumerated() {
            place(&c, x, reach: 5) { bareTree(&$0, 5.2 + 1.1 * hash(index, 191), index) }
        }
        c.fill(land(rolling(0.42, 0.2, waves: 3, phase: 2.4)), with: rise([ink, ink.mix(haze, 0.14)], 0, 0.6))
        for (index, x) in [9.0, 11, 25, 27.4, 40, 43].enumerated() {
            place(&c, x, reach: 1) { local in
                local.rotate(by: .degrees((hash(index, 193) - 0.5) * 16))
                let stone = ink.mix(haze, 0.4)
                local.fill(rect(-0.36, 0, 0.72, 1.25, 0.34), with: across([stone.mix(.white, 0.15), stone.mix(.black, 0.3)], -0.36, 0.36))
            }
        }
        // Iron railings, with a pumpkin glowing here and there.
        for y in [0.35, 1.1] { c.fill(rect(-1, y, period + 2, 0.055), with: .color(ink.mix(.black, 0.3).color())) }
        for index in 0..<96 {
            let x = Double(index) * 0.5 + 0.2
            c.fill(rect(x, 0, 0.05, 1.38), with: .color(ink.mix(.black, 0.3).color()))
            c.fill(poly([(x - 0.05, 1.36), (x + 0.10, 1.36), (x + 0.025, 1.56)]), with: .color(ink.mix(.black, 0.3).color()))
        }
        for (index, x) in [7.0, 15.4, 22.6, 30.4, 37, 46].enumerated() {
            let size = 0.36 + 0.14 * hash(index, 195)
            place(&c, x, reach: 1.4) { local in
                let skin = PreviewRGB(0.95, 0.46, 0.12)
                glow(&local, 0, size, size * 3.4, skin, 0.7)
                for lobe in [-0.62, 0.62, -0.32, 0.32, 0.0] {
                    local.fill(Path(ellipseIn: CGRect(x: (lobe - 0.5) * size, y: 0.05, width: size, height: size * 1.5)), with: .color(skin.mix(.black, 0.12 + abs(lobe) * 0.4).color()))
                }
                local.fill(rect(-0.04, size * 1.45, 0.08, 0.16), with: .color(PreviewRGB(0.2, 0.35, 0.15).color()))
                let light = PreviewRGB(1, 0.88, 0.4)
                for side in [-1.0, 1.0] { local.fill(poly([(side * size * 0.18, size * 0.9), (side * size * 0.52, size * 0.9), (side * size * 0.35, size * 1.2)]), with: .color(light.color())) }
                local.fill(poly([(-size * 0.55, size * 0.62), (-size * 0.25, size * 0.5), (0, size * 0.62), (size * 0.25, size * 0.5), (size * 0.55, size * 0.62), (size * 0.3, size * 0.3), (-size * 0.3, size * 0.3)]), with: .color(light.color()))
            }
        }
    }

    func bareTree(_ c: inout GraphicsContext, _ tall: Double, _ salt: Int) {
        var limbs: [(CGPoint, CGPoint, Double)] = []
        func grow(_ from: CGPoint, _ angle: Double, _ length: Double, _ width: Double, _ depth: Int, _ seed: Int) {
            let to = pt(from.x + sin(angle) * length, from.y + cos(angle) * length)
            limbs.append((from, to, width))
            guard depth > 0 else { return }
            for branch in 0..<(depth > 2 ? 2 : 3) {
                let turn = (branch == 0 ? -1.0 : branch == 1 ? 1.0 : 0.2) * (0.35 + 0.45 * hash(seed, 201 + branch))
                grow(to, angle + turn, length * (0.62 + 0.2 * hash(seed, 205 + branch)), width * 0.62, depth - 1, seed * 3 + branch + 1)
            }
        }
        grow(pt(0, 0), 0.08 * Double(salt - 1), tall * 0.34, tall * 0.085, 4, salt + 7)
        for (from, to, width) in limbs {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            c.stroke(path, with: .color(ink.mix(.black, 0.35).color()), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }
}
