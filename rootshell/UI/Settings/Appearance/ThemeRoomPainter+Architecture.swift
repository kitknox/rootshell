//
//  ThemeRoomPainter+Architecture.swift
//  rootshell
//
//  Each setting has its own wall construction, sightlines and floor finish.
//  Windows share the same moving outdoor scenes, fitted to different openings.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    var reversedPlan: Bool { room.style == .garden || room.style == .lodge }
    var petX: Double { reversedPlan ? 90 : 270 }

    var artMount: (x: Double, y: Double, scale: Double)? {
        switch room.style {
        case .lodge: (260, 36, 0.76)
        case .garden: (251, 39, 0.92)
        case .station: (90, 49, 0.8)
        case .castle: (95, 48, 0.92)
        case .arcade, .machineRoom, .loft: (92, 43, 0.88)
        case .cafe, .adobe: nil
        default: (96, 44, 1)
        }
    }

    var pendantX: Double? {
        switch room.style {
        case .apartment, .cafe, .seaside: 164
        case .loft: 139
        case .lodge: 205
        default: nil
        }
    }

    func drawBackdrop(_ c: inout GraphicsContext) {
        let wall = CGRect(x: span.lowerBound, y: ceiling - 1, width: span.upperBound - span.lowerBound, height: 115 - ceiling)
        let base = p.background
        let joint: PreviewRGB
        let pitch: Double
        switch room.style {
        case .lodge, .seaside:
            joint = base.mix(p.wood, room.style == .lodge ? 0.44 : 0.12)
            pitch = 12
        case .castle, .loft:
            joint = base.mix(p.foreground, 0.09)
            pitch = room.style == .castle ? 17 : 9
        case .adobe, .cafe:
            joint = base.mix(p.wood, 0.2)
            pitch = 0
        default:
            joint = base
            pitch = 0
        }
        c.fill(Path(wall), with: vertical([joint.mix(.black, 0.3), joint, joint.mix(.black, 0.24)], ceiling, floorY))
        if pitch > 0 {
            var seams = Path()
            for row in 0...Int((floorY - ceiling) / pitch) {
                let y = floorY - Double(row) * pitch
                seams.move(to: pt(wall.minX, y))
                seams.addLine(to: pt(wall.maxX, y))
                if room.style == .castle || room.style == .loft {
                    var x = wall.minX + (row.isMultiple(of: 2) ? 0 : pitch * 1.25)
                    while x < wall.maxX {
                        seams.move(to: pt(x, y))
                        seams.addLine(to: pt(x, y - pitch))
                        x += pitch * 2.5
                    }
                }
            }
            c.stroke(seams.offsetBy(dx: 0, dy: 1), with: solid(.white, 0.08), lineWidth: 0.9)
            c.stroke(seams, with: solid(.black, 0.28), lineWidth: 1)
        }
        if room.style == .garden || room.style == .cafe {
            let y = room.style == .garden ? ceiling : 74
            c.fill(Path(CGRect(x: wall.minX, y: y, width: wall.width, height: floorY - y)),
                   with: vertical([joint.mix(p.yellow, 0.18), joint.mix(p.wood, 0.44)], y, floorY))
            var slats = Path()
            for x in stride(from: wall.minX, to: wall.maxX, by: room.style == .garden ? 17 : 6) {
                slats.addRect(CGRect(x: x, y: y, width: 1.3, height: floorY - y))
            }
            if room.style == .garden {
                for y in stride(from: 5.0, to: floorY, by: 21) {
                    slats.addRect(CGRect(x: wall.minX, y: y, width: wall.width, height: 1.5))
                }
            }
            c.fill(slats, with: solid(p.wood.mix(.black, 0.57), 0.82))
        }
        c.fill(Path(CGRect(x: wall.minX, y: floorY - 5, width: wall.width, height: 5)),
               with: vertical([p.trim, joint.mix(.black, 0.54)], floorY - 5, floorY))
        if room.style != .arcade && room.style != .machineRoom && room.style != .station { drawLibrary(&c) }
    }

    func drawTileFloor(_ c: inout GraphicsContext) {
        let rect = CGRect(x: span.lowerBound, y: floorY, width: span.upperBound - span.lowerBound, height: 39)
        let tile: PreviewRGB
        let pitch: Double
        switch room.style {
        case .adobe: tile = p.wood.mix(p.red, 0.18); pitch = 24
        case .garden: tile = p.wood.mix(p.yellow, 0.26); pitch = 74
        case .castle: tile = p.trim; pitch = 36
        default: tile = p.background.mix(p.blue, 0.16); pitch = 22
        }
        c.fill(Path(rect), with: vertical([tile.mix(.black, 0.5), tile, tile.mix(.black, 0.32)], floorY, 150))
        var joints = Path()
        for i in Int(floor(span.lowerBound / pitch))...Int(ceil(span.upperBound / pitch)) {
            joints.move(to: floorPoint(Double(i) * pitch, 0))
            joints.addLine(to: floorPoint(Double(i) * pitch, 1.06))
        }
        let depths = room.style == .garden ? [0.48] : [0.12, 0.31, 0.56, 0.9]
        for depth in depths {
            joints.move(to: floorPoint(rect.minX, depth))
            joints.addLine(to: floorPoint(rect.maxX, depth))
        }
        if room.style == .arcade || room.style == .machineRoom {
            let color = room.style == .arcade ? p.magenta : p.green
            c.stroke(joints, with: solid(color, 0.18), lineWidth: 2.4)
            c.stroke(joints, with: solid(color, 0.8), lineWidth: 0.55)
        } else {
            c.stroke(joints.offsetBy(dx: 0, dy: 0.7), with: solid(.white, 0.17), lineWidth: 0.6)
            c.stroke(joints, with: solid(.black, 0.44), lineWidth: room.style == .garden ? 1.6 : 0.75)
        }
        softEllipse(&c, CGRect(x: 67, y: 111, width: 240, height: 36), windowLight, 0.16)
    }

    func drawCarpet(_ c: inout GraphicsContext) {
        switch room.style {
        case .apartment, .adobe, .castle: drawRug(&c)
        case .cafe, .seaside, .lodge:
            let rect = CGRect(x: 90, y: 123, width: 180, height: 22)
            let fiber = room.style == .lodge ? lampLight.mix(p.background, 0.32) : p.magenta.mix(p.wood, 0.38)
            c.fill(Path(ellipseIn: rect.offsetBy(dx: 0, dy: 1.4)), with: solid(.black, 0.45))
            c.fill(Path(ellipseIn: rect), with: vertical([fiber.mix(.black, 0.3), fiber], 123, 145))
            var weave = c
            weave.translateBy(x: 180, y: 134)
            weave.scaleBy(x: 1, y: 22.0 / 180)
            for (i, color) in [lampLight, p.blue, p.cyan, lampLight, p.red].enumerated() {
                weave.stroke(circle(.zero, 86 - Double(i) * 9), with: solid(color, 0.82),
                             style: StrokeStyle(lineWidth: 5, dash: i.isMultiple(of: 2) ? [3, 2] : []))
            }
            if room.hashMark {
                weave.scaleBy(x: 1.3, y: 4)
                weave.stroke(hashPath(center: .zero, size: 18), with: solid(lampLight), lineWidth: 2.5)
            }
        default: break
        }
    }

    func drawArchitecture(_ c: inout GraphicsContext) {
        switch room.style {
        case .apartment: break
        case .cafe: drawCafe(&c)
        case .lodge: drawLodge(&c)
        case .loft:
            let r = CGRect(x: 152, y: ceiling + 7, width: 191, height: 94 - ceiling)
            vista(&c, in: r, shape: Path(r), frame: p.trim.mix(.black, 0.7))
            var steel = Path()
            for x in [196.0, 244.0, 292.0] {
                steel.addRect(CGRect(x: x, y: r.minY, width: 3, height: r.height))
            }
            steel.addRect(CGRect(x: r.minX, y: 22, width: r.width, height: 2.5))
            c.fill(steel, with: solid(p.trim.mix(.black, 0.72)))
            c.fill(Path(CGRect(x: 145, y: 101, width: 205, height: 4)), with: solid(p.wood))
        case .garden: drawGarden(&c)
        case .station, .machineRoom, .arcade: drawElectronicWall(&c)
        case .seaside:
            let r = CGRect(x: 202, y: 1, width: 94, height: 94)
            let rim = Path(ellipseIn: r)
            vista(&c, in: r, shape: rim, frame: brass)
            c.stroke(rim, with: solid(lampLight, 0.6), lineWidth: 1.3)
            for i in 0..<16 {
                let a = Double(i) * .pi / 8
                let bolt = pt(r.midX + 50 * cos(a), r.midY + 50 * sin(a))
                c.fill(circle(bolt, 1.25), with: solid(brass.mix(.black, 0.52)))
                c.fill(circle(pt(bolt.x - 0.3, bolt.y - 0.4), 0.68), with: solid(.white, 0.66))
            }
            drawGarland(&c)
        case .adobe, .castle: drawArches(&c)
        }
    }

    /// Clip the moving landscape to the aperture, preserving a circular sun
    /// or moon even when the opening is tall or very wide.
    private func vista(_ c: inout GraphicsContext, in rect: CGRect, shape: Path, frame: PreviewRGB) {
        spill(&c, pt(rect.midX, rect.midY), rect.width * 0.8, windowLight, 0.14)
        c.stroke(shape.offsetBy(dx: 0, dy: 2), with: solid(.black, 0.34), lineWidth: 14)
        c.stroke(shape, with: vertical([frame.mix(.white, 0.2), frame, frame.mix(.black, 0.32)], rect.minY, rect.maxY), lineWidth: 11)
        var view = c
        view.clip(to: shape)
        let k = rect.height / ThemeRoomScene.windowGlass.height
        view.translateBy(x: rect.minX, y: rect.minY)
        view.scaleBy(x: k, y: k)
        drawView(&view, CGRect(x: 0, y: 0, width: rect.width / k, height: 62))
        c.stroke(shape, with: solid(.black, 0.4), lineWidth: 1.5)
    }

    private func drawCafe(_ c: inout GraphicsContext) {
        let r = CGRect(x: 193, y: 2, width: 105, height: 90)
        vista(&c, in: r, shape: rounded(r, 15), frame: p.wood)
        c.fill(Path(CGRect(x: 244, y: 3, width: 3, height: 89)), with: solid(p.wood))
        let sign = CGRect(x: 66, y: 24, width: 65, height: 44)
        wallShadow(&c, sign, radius: 4)
        c.fill(rounded(sign, 3), with: solid(p.wood))
        c.fill(rounded(sign.insetBy(dx: 3, dy: 3), 1), with: solid(PreviewRGB(0.09, 0.17, 0.16)))
        let chalk = PreviewRGB(0.98, 0.93, 0.83)
        c.stroke(circle(pt(105, 47), 4.2), with: solid(chalk), lineWidth: 1.5)
        c.fill(rounded(CGRect(x: 88, y: 42, width: 17, height: 11), 4), with: solid(chalk))
        c.fill(rounded(CGRect(x: 85, y: 54, width: 25, height: 1.6), 0.8), with: solid(chalk))
        for side in [-1.0, 1.0] {
            c.fill(spark(at: pt(98 + 18 * side, 41), size: 3.6), with: solid(p.yellow))
            var steam = Path()
            let x = 97 + 3 * side
            steam.move(to: pt(x, 40))
            steam.addCurve(to: pt(x, 32), control1: pt(x - 4, 37), control2: pt(x + 4, 35))
            c.stroke(steam, with: solid(chalk, 0.82), lineWidth: 1)
        }
        // Scalloped canvas awning.
        let trim = p.red.mix(p.wood, 0.24)
        for i in Int(floor(span.lowerBound / 21))...Int(ceil(span.upperBound / 21)) {
            let x = Double(i) * 21
            let tone = i.isMultiple(of: 2) ? trim : chalk.mix(p.wood, 0.24)
            let stripe = rounded(CGRect(x: x - 0.1, y: ceiling - 12, width: 21.2, height: 28 - ceiling), 9)
            c.fill(stripe.offsetBy(dx: 0, dy: 2.8), with: solid(.black, 0.28))
            c.fill(stripe, with: vertical([tone.mix(.black, 0.35), tone, tone.mix(.black, 0.18)], ceiling, 16))
        }
    }

    private func drawLodge(_ c: inout GraphicsContext) {
        let r = CGRect(x: 19, y: 6, width: 160, height: 79)
        vista(&c, in: r, shape: Path(r), frame: p.wood)
        for x in [56.0, 96.0, 136.0] {
            c.fill(Path(CGRect(x: x, y: 6, width: 4, height: 80)), with: horizontal([p.wood, p.wood.mix(.black, 0.42)], x, x + 4))
        }
        // The hearth sits under a mantel with a small framed print.
        let stone = p.trim.mix(p.wood, 0.34)
        c.fill(Path(CGRect(x: 229, y: ceiling, width: 62, height: 113 - ceiling)), with: horizontal([stone, stone.mix(.black, 0.36)], 229, 291))
        c.fill(rounded(CGRect(x: 224, y: 58, width: 72, height: 5), 1), with: solid(p.wood))
        c.fill(rounded(CGRect(x: 237, y: 68, width: 46, height: 45), 8), with: solid(PreviewRGB(0.1, 0.05, 0.055)))
        for i in 0..<11 {
            let x = 240 + Double(i) * 4
            let phase = Double(i) * 2.4 + time * 5
            let height = 10 + 13 * abs(sin(Double(i) * 2)) + 5 * sin(phase)
            var flame = Path()
            flame.move(to: pt(x - 3, 108))
            flame.addQuadCurve(to: pt(x + 3 * cos(phase), 107 - height), control: pt(x - 6, 100))
            flame.addQuadCurve(to: pt(x + 3, 108), control: pt(x + 5, 102))
            c.fill(flame, with: vertical([PreviewRGB(1, 0.3, 0.1), lampLight], 107 - height, 108))
        }
        c.fill(rounded(CGRect(x: 233, y: 106, width: 54, height: 6), 2), with: solid(p.wood.mix(.black, 0.6)))
        glow(&c, pt(260, 101), 44, PreviewRGB(1, 0.46, 0.13), 0.44 + 0.05 * sin(time * 6))
        drawGarland(&c)
    }

    private func drawGarden(_ c: inout GraphicsContext) {
        let r = CGRect(x: 36, y: -2, width: 104, height: 104)
        let wood = p.wood.mix(.black, 0.46)
        vista(&c, in: r, shape: Path(ellipseIn: r), frame: wood)
        c.fill(Path(CGRect(x: 22, y: 89, width: 135, height: 5)), with: solid(wood))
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
        let lamp = CGRect(x: 161, y: 9, width: 27, height: 32)
        c.fill(Path(CGRect(x: 174, y: ceiling, width: 1, height: 12 - ceiling)), with: solid(wood))
        c.fill(rounded(lamp, 13), with: horizontal([p.red, lampLight, p.red], 161, 188))
        var shade = c
        shade.clip(to: rounded(lamp, 13))
        for y in stride(from: 10.0, to: 42, by: 3) {
            shade.fill(Path(CGRect(x: 161, y: y, width: 27, height: 0.65)), with: solid(wood, 0.47))
        }
        if night { glow(&c, pt(174, 27), 40, lampLight, 0.27) }
    }

    private func drawElectronicWall(_ c: inout GraphicsContext) {
        let wall = CGRect(x: span.lowerBound, y: ceiling, width: span.upperBound - span.lowerBound, height: floorY - ceiling)
        if room.style == .station {
            let steel = p.trim.mix(p.blue, 0.22)
            let r = CGRect(x: 130, y: 3, width: 203, height: 90)
            let hatch = rounded(r, 32)
            vista(&c, in: r, shape: hatch, frame: steel)
            c.stroke(rounded(r.insetBy(dx: -8, dy: -8), 40), with: solid(p.cyan, 0.8), lineWidth: 1.5)
            for x in [16.0, 50, 84] {
                c.fill(rounded(CGRect(x: x, y: 7, width: 24, height: 3), 1.5), with: solid(p.cyan.mix(.white, 0.4)))
                glow(&c, pt(x + 12, 9), 18, p.cyan, 0.3)
            }
        } else if room.style == .machineRoom {
            c.fill(Path(wall), with: solid(.black, 0.48))
            let green = p.green.mix(PreviewRGB(0.16, 1, 0.46), 0.4)
            // Draw the digital rain as paths, without resolving a font per glyph.
            var bits = Path(), heads = Path()
            for i in 0..<Int(wall.width / 8) {
                let x = wall.minX + Double(i) * 8
                let y = ceiling + fract(time * (0.09 + hash(i, 6) * 0.14) + hash(i, 7)) * (wall.height + 60)
                for j in 0..<10 {
                    let top = y - Double(j) * 6
                    guard top < floorY - 4, top > ceiling else { continue }
                    let cell = CGRect(x: x, y: top, width: hash(i, j) < 0.5 ? 0.6 : 2.6, height: 3.8)
                    if j == 0 { heads.addRect(cell) } else { bits.addRect(cell) }
                }
            }
            c.stroke(bits, with: solid(green, 0.38), lineWidth: 0.6)
            c.fill(heads, with: solid(green.mix(.white, 0.42)))
        } else {
            let sun = pt(237, 42)
            c.fill(Path(wall), with: vertical([p.background, p.blue.mix(.black, 0.64), p.magenta.mix(.black, 0.13)], ceiling, 99))
            drawStars(&c, wall, count: 48)
            glow(&c, sun, 80, p.red, 0.38)
            var disc = c
            disc.clip(to: circle(sun, 41))
            disc.fill(Path(CGRect(x: 194, y: 0, width: 86, height: 39)), with: vertical([p.yellow, p.red], 2, 39))
            for i in 0..<8 {
                let y = 40 + Double(i) * 5.5
                disc.fill(Path(CGRect(x: 194, y: y, width: 86, height: 5 - Double(i) * 0.46)), with: solid(p.red.mix(p.magenta, Double(i) / 8)))
            }
            for layer in 0...1 {
                var mountains = Path()
                mountains.move(to: pt(wall.minX, floorY))
                for i in 0...Int(wall.width / 16) + 1 {
                    let x = wall.minX + Double(i) * 16
                    let height = (15 + 44 * hash(i, 14 + layer)) * min(1, abs(x - sun.x) / 82)
                    mountains.addLine(to: pt(x, 92 + Double(layer) * 15 - height))
                }
                mountains.addLine(to: pt(wall.maxX, floorY))
                c.fill(mountains, with: solid(p.blue.mix(.black, layer == 0 ? 0.54 : 0.81)))
                c.stroke(mountains, with: solid(layer == 0 ? p.magenta : p.cyan), lineWidth: 1)
            }
        }
        c.fill(Path(CGRect(x: wall.minX, y: 109, width: wall.width, height: 1.6)), with: solid(p.cyan, 0.86))
    }

    private func drawArches(_ c: inout GraphicsContext) {
        let gothic = room.style == .castle
        let rect = CGRect(x: gothic ? 137 : 52, y: 3, width: gothic ? 189 : 252, height: 93)
        let width = rect.width / 3
        var arches = Path()
        for i in 0..<3 {
            let x = rect.minX + Double(i) * width
            arches.move(to: pt(x + 6, rect.maxY))
            arches.addLine(to: pt(x + 6, 40))
            arches.addQuadCurve(to: pt(x + width / 2, 3), control: pt(x + 6, gothic ? 20 : 3))
            arches.addQuadCurve(to: pt(x + width - 6, 40), control: pt(x + width - 6, gothic ? 20 : 3))
            arches.addLine(to: pt(x + width - 6, rect.maxY))
            arches.closeSubpath()
        }
        let frame = gothic ? p.trim.mix(.black, 0.4) : p.background.mix(p.yellow, 0.38)
        vista(&c, in: rect, shape: arches, frame: frame)
        if gothic {
            var glass = c
            glass.clip(to: arches)
            var lattice = Path()
            for i in -6...18 {
                let x = rect.minX + Double(i) * 17
                for side in [-1.0, 1.0] {
                    lattice.move(to: pt(x, 0))
                    lattice.addLine(to: pt(x + side * 60, 96))
                }
            }
            glass.stroke(lattice, with: solid(.black, 0.56), lineWidth: 0.85)
            for x in [200.0, 263.0] {
                c.fill(rounded(CGRect(x: x - 2, y: 45, width: 4, height: 14), 1), with: solid(brass))
                let tip = pt(x, 42 + sin(time * 8 + x) * 1.4)
                c.fill(spark(at: tip, size: 5), with: solid(lampLight))
                glow(&c, tip, 20, PreviewRGB(1, 0.45, 0.12), 0.74)
            }
        } else {
            c.fill(Path(CGRect(x: 54, y: 96, width: 248, height: 6)), with: vertical([frame, p.wood], 96, 102))
            drawGarland(&c)
        }
    }
}
