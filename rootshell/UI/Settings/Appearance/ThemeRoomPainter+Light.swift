//
//  ThemeRoomPainter+Light.swift
//  rootshell
//
//  What ThemeRoomLight.metal needs to light the room: the room taken apart by
//  depth, a map of its openings, and every lamp, flame, and screen in it.
//

import SwiftUI

/// The room taken apart for lighting. Five sheets, one above another in a single canvas.
nonisolated extension ThemeRoomPainter {
    static let sheets = 5

    func drawSheet(_ index: Int, _ c: inout GraphicsContext) {
        switch index {
        case 0: // wall, window, what hangs flat on it, floor and rug
            drawShell(&c)
            drawArchitecture(&c)
            if room.style == .apartment { drawWindow(&c) }
            if let mount = artMount {
                var art = c
                art.translateBy(x: mount.x, y: mount.y); art.scaleBy(x: mount.scale, y: mount.scale); art.translateBy(x: -96, y: -44)
                drawArt(&art)
            }
            drawCarpet(&c)
        case 1: drawFurniture(&c)
        case 2:
            if let pendantX {
                var lamp = c
                lamp.translateBy(x: pendantX - 164, y: 0)
                pivot(&lamp, at: pt(164, ceiling), degrees: pendantAngle)
                drawPendant(&lamp)
            }
            if [.apartment, .cafe, .adobe].contains(room.style) { drawHangingPlant(&c) }
        case 3: drawOpenings(&c)
        default:
            // The furniture out of focus: what gives it rounded form, and its shadows soft edges.
            c.drawLayer { layer in
                layer.addFilter(.blur(radius: 2.4))
                drawFurniture(&layer)
            }
        }
    }

    /// Red: the openings light comes in by, already soft-edged. Green: what shines by itself, glass at half strength. Blue: soft floor.
    func drawOpenings(_ context: inout GraphicsContext) {
        let glass = openings
        // The sun is wide, so by the time its light has crossed the room no edge of it is sharp.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 1.7))
            layer.fill(glass, with: .color(PreviewRGB(1, 0, 0).color()))
        }
        // The channels add, so a screen in front of the window doesn't put out the sun behind it.
        var c = context
        c.blendMode = .plusLighter
        let shines = GraphicsContext.Shading.color(PreviewRGB(0, 1, 0).color()), soft = GraphicsContext.Shading.color(PreviewRGB(0, 0, 1).color())
        c.fill(glass, with: .color(PreviewRGB(0, 0.5, 0).color()))
        if room.style == .lodge, room.feature != .vinyl { c.fill(rounded(CGRect(x: 237, y: 68, width: 46, height: 45), 8), with: shines) }
        if room.style == .garden, room.feature != .conservatory { c.fill(rounded(CGRect(x: 161, y: 9, width: 27, height: 32), 13), with: shines) }
        if room.center == .desk { c.fill(rounded(CGRect(x: 147, y: 48, width: 62, height: 38), 2), with: shines) }
        if room.center == .retroDesk { c.fill(rounded(CGRect(x: 156.4, y: 50, width: 43.2, height: 27), 3), with: shines) }
        // An arcade's back wall is all screen; a machine room's is panels with lamps in them.
        if room.style == .arcade { c.fill(Path(CGRect(x: span.lowerBound, y: ceiling - 2, width: span.upperBound - span.lowerBound, height: 111 - ceiling)), with: .color(PreviewRGB(0, 0.5, 0).color())) }
        switch room.style {
        case .apartment, .adobe, .castle: c.fill(poly([floorPoint(96, 0.28), floorPoint(264, 0.28), floorPoint(256, 0.94), floorPoint(104, 0.94)]), with: soft)
        case .cafe, .seaside, .lodge: c.fill(Path(ellipseIn: CGRect(x: 90, y: 123, width: 180, height: 22)), with: soft)
        default: break
        }
    }
}

nonisolated extension ThemeRoomPainter {
    /// The panes themselves, bars and all, as the light sees them.
    var openings: Path {
        var glass = Path()
        let well = lightwell
        for (a, b) in well.columns {
            switch room.style {
            case .garden where room.feature != .conservatory: glass.addEllipse(in: CGRect(x: 36, y: -2, width: 104, height: 104))
            case .seaside: glass.addEllipse(in: CGRect(x: 202, y: 1, width: 94, height: 94))
            case .station: glass.addRoundedRect(in: CGRect(x: 130, y: 3, width: 203, height: 90), cornerSize: CGSize(width: 32, height: 32))
            case .adobe, .castle:
                let r = CGRect(x: a, y: well.top, width: b - a, height: well.foot - well.top)
                glass.addRoundedRect(in: r, cornerSize: CGSize(width: r.width * 0.45, height: r.width * 0.45))
            case .cafe: glass.addRoundedRect(in: CGRect(x: a, y: well.top, width: b - a, height: well.foot - well.top), cornerSize: CGSize(width: 8, height: 8))
            case .apartment:
                glass.addRect(CGRect(x: a, y: 20, width: b - a, height: 29.8)); glass.addRect(CGRect(x: a, y: 52.2, width: b - a, height: 29.8))
            case .loft:
                glass.addRect(CGRect(x: a, y: ceiling + 7, width: b - a, height: 15 - ceiling)); glass.addRect(CGRect(x: a, y: 24.5, width: b - a, height: 76.5))
            case .garden: glass.addRect(CGRect(x: a, y: ceiling - 6, width: b - a, height: 99 - ceiling))
            default: glass.addRect(CGRect(x: a, y: well.top, width: b - a, height: well.foot - well.top))
            }
        }
        return glass
    }
}

/// One light in the room: where it is, how far it reaches, its color, and how strong it is.
nonisolated struct RoomLight { var x: Double, y: Double, z: Double, reach: Double; var color: PreviewRGB; var power: Double; var casts = false }

nonisolated extension ThemeRoomPainter {
    var lights: [RoomLight] {
        var all: [RoomLight] = []
        let flicker = reduceMotion ? 1 : 0.92 + 0.08 * sin(time * 9.1) * sin(time * 5.3)
        if let pendantX { all.append(RoomLight(x: pendantX, y: 33, z: 34, reach: 78, color: lampLight, power: night ? 5.2 : 0.25, casts: true)) }
        if room.style != .cafe, room.corner == .lamp { all.append(RoomLight(x: reversedPlan ? 326 : 34, y: 42, z: 26, reach: 62, color: lampLight, power: night ? 4.4 : 0.2, casts: true)) }
        if room.style == .lodge, room.feature != .vinyl { all.append(RoomLight(x: 260, y: 98, z: 20, reach: 62, color: PreviewRGB(1, 0.46, 0.16), power: (night ? 4.6 : 0.9) * flicker)) }
        if room.center != .sofa { all.append(RoomLight(x: 178, y: 62, z: 32, reach: 40, color: p.blue.mix(.white, 0.45), power: night ? 2.0 : 0.08)) }
        if room.style == .garden, room.feature != .conservatory { all.append(RoomLight(x: 174, y: 26, z: 30, reach: 66, color: lampLight, power: night ? 4.4 : 0.25, casts: true)) }
        if room.table == .candle { all.append(RoomLight(x: reversedPlan ? 34 : 320, y: 76, z: 26, reach: 40, color: PreviewRGB(1, 0.66, 0.30), power: (night ? 3.0 : 0.2) * flicker)) }
        if [.apartment, .lodge, .adobe, .seaside].contains(room.style), night, !room.underwater {
            for (index, x) in [20.0, 100, 228, 320].enumerated() { all.append(RoomLight(x: x, y: 8, z: 24, reach: 40, color: [p.red, p.green, p.magenta, p.cyan][index], power: 1.0)) }
        }
        if room.style == .castle { for x in [200.0, 263] { all.append(RoomLight(x: x, y: 40, z: 12, reach: 38, color: PreviewRGB(1, 0.5, 0.18), power: 3.0 * flicker)) } }
        if room.style == .station { all.append(RoomLight(x: 60, y: 9, z: 14, reach: 60, color: p.cyan, power: 2.2)) }
        if room.style == .arcade { for (index, x) in [70.0, 300].enumerated() { all.append(RoomLight(x: x, y: 52, z: 30, reach: 92, color: [p.magenta, p.cyan][index].mix(.white, 0.12), power: 4.2)) } }
        if room.style == .machineRoom { for x in [96.0, 262] { all.append(RoomLight(x: x, y: 24, z: 34, reach: 84, color: p.green.mix(.white, 0.45), power: 3.4)) } }
        return Array(all.prefix(8))
    }

    /// Everything the shader needs besides the sheets. The order must match its `unpack`.
    func lighting(size: CGSize, k: Double, extra: Double, camera: CGPoint) -> [Float] {
        let sun = room.view != .rain && !lightwell.columns.isEmpty
        var v: [Double] = [size.width, size.height, k, extra, ceiling, night ? 1 : 0, reduceMotion ? 3.4 : time.truncatingRemainder(dividingBy: 600), camera.x, camera.y,
                           sun ? (darkOutside ? 2.4 : 1.8) : (night ? 0.12 : 0.5), room.view == .rain ? 1 : 0, Double(lights.count)]
        v += windowLight.components
        v += (night ? p.background.mix(PreviewRGB(0.30, 0.36, 0.62), 0.45).mix(.white, 0.25) : PreviewRGB(1, 0.985, 0.96)).components
        for light in lights { v += [light.x, light.y, light.z, light.reach]; v += light.color.components; v += [light.power, light.casts ? 1 : 0] }
        v += Array(repeating: 0, count: max(0, 18 + 9 * 8 - v.count))
        return v.map(Float.init)
    }
}
