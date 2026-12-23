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
        case .lodge: room.feature == .vinyl ? nil : (260, 36, 0.76)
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
        drawSideBays(&c)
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
        if room.style == .garden {
            var rushes = Path()
            for y in stride(from: floorY, to: 150, by: 1.6) {
                rushes.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: 0.65))
            }
            c.fill(rushes, with: solid(lampLight, 0.13))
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
        var lit = c
        lit.clip(to: Path(rect))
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
            var nap = c
            nap.clip(to: Path(ellipseIn: rect))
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
            let r = room.underwater ? CGRect(x: 189, y: -9, width: 112, height: 112) : CGRect(x: 202, y: 1, width: 94, height: 94)
            let rim = Path(ellipseIn: r)
            vista(&c, in: r, shape: rim, frame: brass)
            c.stroke(rim, with: solid(lampLight, 0.6), lineWidth: 1.3)
            for i in 0..<16 {
                let a = Double(i) * .pi / 8
                let radius = r.width / 2 + 3
                let bolt = pt(r.midX + radius * cos(a), r.midY + radius * sin(a))
                c.fill(circle(bolt, 1.25), with: solid(brass.mix(.black, 0.52)))
                c.fill(circle(pt(bolt.x - 0.3, bolt.y - 0.4), 0.68), with: solid(.white, 0.66))
            }
            if room.underwater {
                drawCabinLighting(&c)
            } else {
                drawGarland(&c)
            }
        case .adobe, .castle: drawArches(&c)
        }
    }

    /// Clip the moving landscape to the aperture, preserving a circular sun
    /// or moon even when the opening is tall or very wide.
    private func vista(_ c: inout GraphicsContext, in rect: CGRect, shape: Path, frame: PreviewRGB) {
        c.stroke(shape.offsetBy(dx: 0, dy: 2), with: solid(.black, 0.34), lineWidth: 14)
        c.stroke(shape, with: vertical([frame.mix(.white, 0.2), frame, frame.mix(.black, 0.32)], rect.minY, rect.maxY), lineWidth: 11)
        guard visible.overlaps((rect.minX - 7)...(rect.maxX + 7)) else { return }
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
        drawCafeFront(&c)
    }

    private func drawLodge(_ c: inout GraphicsContext) {
        let r = CGRect(x: 19, y: 6, width: 160, height: 79)
        vista(&c, in: r, shape: Path(r), frame: p.wood)
        for x in [56.0, 96.0, 136.0] {
            c.fill(Path(CGRect(x: x, y: 6, width: 4, height: 80)), with: horizontal([p.wood, p.wood.mix(.black, 0.42)], x, x + 4))
        }
        if room.feature == .vinyl {
            drawStereo(&c)
        } else {
            drawHearth(&c)
        }
        drawGarland(&c)
    }

    private func drawGarden(_ c: inout GraphicsContext) {
        let wood = p.wood.mix(.black, 0.46)
        if room.feature == .conservatory {
            let r = CGRect(x: -6, y: ceiling - 6, width: 197, height: 99 - ceiling)
            vista(&c, in: r, shape: Path(r), frame: wood)
            drawGreenhouse(&c, r)
            return
        }
        let r = CGRect(x: 36, y: -2, width: 104, height: 104)
        vista(&c, in: r, shape: Path(ellipseIn: r), frame: wood)
        c.fill(Path(CGRect(x: 22, y: 89, width: 135, height: 5)), with: solid(wood))
        switch room.feature {
        case .roses: drawRoseVines(&c, window: r)
        case .surf, .bamboo: drawBamboo(&c)
        default: drawBlossomBranch(&c, wood: wood)
        }
        let lamp = CGRect(x: 161, y: 9, width: 27, height: 32)
        c.fill(Path(CGRect(x: 174, y: ceiling, width: 1, height: 12 - ceiling)), with: solid(wood))
        let silk = room.feature == .bamboo ? p.yellow : room.feature == .surf ? p.blue : p.red
        c.fill(rounded(lamp, 13), with: horizontal([silk, lampLight, silk], 161, 188))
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
            if room.feature == .mainframe {
                drawTapeDrives(&c, wall)
            } else {
                drawDigitalRain(&c, wall)
            }
        } else if room.feature == .neonCity {
            drawNeonCity(&c, wall)
        } else {
            let sun = pt(237, 42)
            c.fill(Path(wall), with: vertical([p.background, p.blue.mix(.black, 0.64), p.magenta.mix(.black, 0.13)], ceiling, 99))
            drawStars(&c, wall, count: 48)
            glow(&c, sun, 80, p.red, 0.38)
            var disc = c
            if room.feature == .pixelSun {
                var pixels = Path()
                for i in -5...5 {
                    let width = (6 - max(0, (abs(i) - 2))) * 13
                    pixels.addRect(CGRect(x: sun.x - Double(width) / 2, y: sun.y + Double(i) * 7 - 3, width: Double(width), height: 7))
                }
                disc.clip(to: pixels)
            } else {
                disc.clip(to: circle(sun, 41))
            }
            disc.fill(Path(CGRect(x: 194, y: 0, width: 86, height: 39)), with: vertical([p.yellow, p.red], 2, 39))
            for i in 0..<8 {
                let y = 40 + Double(i) * 5.5
                let tone = room.feature == .pixelSun ? p.ansi[1 + i % 6] : p.red.mix(p.magenta, Double(i) / 8)
                disc.fill(Path(CGRect(x: 194, y: y, width: 86, height: 5 - Double(i) * 0.46)), with: solid(tone))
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
            if room.feature == .standard {
                glass.stroke(lattice, with: solid(.black, 0.56), lineWidth: 0.85)
            }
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
