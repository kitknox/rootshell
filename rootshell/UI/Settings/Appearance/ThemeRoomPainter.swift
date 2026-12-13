//
//  ThemeRoomPainter.swift
//  rootshell
//
//  Paints one theme's room in design units: the lit shell, each furnishing,
//  then the light that falls across all of it. The furnishings are in the
//  ThemeRoomPainter+ files beside this one.
//

import SwiftUI

/// Draws one room in design coordinates, including its reaction to a repaint.
nonisolated struct ThemeRoomPainter {
    let state: ThemeRoomState
    let time: Double
    let reduceMotion: Bool
    let span: ClosedRange<Double>
    /// The top of the room in design units; below 0 when the frame is taller than the design.
    let ceiling: Double
    /// Set while painting a piece's mirror image in the floor, which casts no shadows.
    var isReflection = false
    /// A collapsed band often ends above the floor and all of its reflections.
    var showsFloor = true
    /// Skip whole pieces on the far side of the roller, including their reflections.
    var visible: ClosedRange<Double> = -.infinity ... .infinity
    var progress = 1.0
    var pulse: ThemeRoomPulse?

    var p: ThemeRoomPalette { state.palette }
    var room: ThemeRoom { state.room }
    var floorY: Double { ThemeRoomScene.floorY }
    var night: Bool { !p.isLight }

    func draw(_ c: inout GraphicsContext) {
        drawShell(&c)
        drawPieces(&c)
        drawLight(&c)
    }

    func drawPieces(_ c: inout GraphicsContext) {
        drawArchitecture(&c)
        if room.style == .apartment, visible.overlaps(145...350) { drawWindow(&c) }
        if let mount = artMount, visible.overlaps((mount.x - 64)...(mount.x + 64)) {
            var art = c
            art.translateBy(x: mount.x, y: mount.y)
            art.scaleBy(x: mount.scale, y: mount.scale)
            art.translateBy(x: -96, y: -44)
            pivot(&art, at: pt(96, 9.4), degrees: -5 * impulse(at: mount.x))
            drawArt(&art)
        }
        if let pendantX {
            var lamp = c
            lamp.translateBy(x: pendantX - 164, y: 0)
            pivot(&lamp, at: pt(164, ceiling), degrees: pendantAngle)
            drawPendant(&lamp)
        }
        if visible.overlaps(302...372), [.apartment, .cafe, .adobe].contains(room.style) { drawHangingPlant(&c) }
        if showsFloor {
            drawReflections(&c)
            if visible.overlaps(58...302) { drawCarpet(&c) }
        }
        drawFurniture(&c)
    }

    private func drawFurniture(_ c: inout GraphicsContext) {
        // The garden and the lodge have their view on the left, reversing
        // the floor plan without mirroring lettering, clocks or the terminal.
        let cornerX = reversedPlan ? 326.0 : 34.0
        if room.style == .cafe {
            if visible.overlaps(4...110) { drawCoffeeBar(&c) }
        } else if visible.overlaps((cornerX - 56)...(cornerX + 56)) {
            var corner = c
            corner.translateBy(x: cornerX - 34, y: isReflection && room.corner != .lamp ? 3.2 : 0)
            drawCorner(&corner)
        }
        if room.style != .cafe, !reversedPlan, visible.overlaps(57...119), room.corner == .lamp || room.corner == .bonsai {
            drawRadio(&c)
        }
        if visible.overlaps(99...261) { drawCenter(&c) }
        let tableX = reversedPlan ? 34.0 : 320.0
        if visible.overlaps((tableX - 30)...(tableX + 30)) {
            var table = c
            table.translateBy(x: tableX - 320, y: 0)
            drawSideTable(&table)
        }
        guard visible.overlaps((petX - 30)...(petX + 36)), room.companion != .none else { return }
        var pet = c
        pet.translateBy(x: petX - 270, y: 0)
        let hop = room.companion == .dog ? 0 : impulse(at: petX)
        pet.translateBy(x: 270, y: 120)
        pet.scaleBy(x: 1 - 0.06 * hop, y: 1 + 0.12 * hop)
        pet.translateBy(x: -270, y: -120)
        drawCompanion(&pet)
    }

    func pivot(_ c: inout GraphicsContext, at point: CGPoint, degrees: Double) {
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: .degrees(degrees))
        c.translateBy(x: -point.x, y: -point.y)
    }

    private var pendantAngle: Double {
        let drift = reduceMotion ? 0 : 0.9 * sin(time * 1.36)
        return (drift - 9 * impulse(at: pendantX ?? 164)) * 32 / (32 - ceiling)
    }

    /// Whatever stands on the floor, mirrored in its finish and fading with depth.
    private func drawReflections(_ c: inout GraphicsContext) {
        var mirror = self
        mirror.isReflection = true
        let top = 117.0, reach = 15.0
        c.drawLayer { layer in
            layer.clipToLayer { mask in
                mask.fill(Path(CGRect(x: span.lowerBound, y: top, width: span.upperBound - span.lowerBound, height: reach)),
                          with: verticalFade(.black, [night ? 0.34 : 0.24, 0], top + 2, top + reach))
            }
            layer.translateBy(x: 0, y: 240)
            layer.scaleBy(x: 1, y: -1)
            mirror.drawFurniture(&layer)
        }
    }

    // MARK: Light

    /// Lamp light: the theme's yellow, warmed toward white.
    var lampLight: PreviewRGB { p.yellow.mix(PreviewRGB(1, 0.84, 0.58), 0.5).mix(.white, 0.25) }

    /// Warm metal for rods, hooks, and lamp stands.
    var brass: PreviewRGB { PreviewRGB(0.78, 0.63, 0.36).mix(p.yellow, 0.2).mix(.black, night ? 0.3 : 0.05) }

    /// The view outside is dark: any night room, and space at any hour.
    var darkOutside: Bool { night || room.view == .space }

    /// Where the room's strongest light sits: the window by day, the pendant at night.
    var keyLight: CGPoint {
        night ? pt(pendantX ?? 164, 32) : pt(reversedPlan ? 90 : 248, 51)
    }

    /// What comes in through the window: sun, sunset, overcast, aurora, or moon.
    var windowLight: PreviewRGB {
        if room.underwater { return p.cyan.mix(PreviewRGB(0.01, 0.77, 1), 0.54) }
        if room.feature == .lookout { return PreviewRGB(1, 0.56, 0.29) }
        return switch (room.view, night) {
        case (.rain, false): PreviewRGB(0.84, 0.88, 0.94)
        case (.rain, true): PreviewRGB(0.5, 0.58, 0.72)
        case (.desert, false): PreviewRGB(1, 0.83, 0.56)
        case (.desert, true): PreviewRGB(0.96, 0.62, 0.52)
        case (.space, _): p.green.mix(PreviewRGB(0.62, 0.8, 1), 0.6)
        case (_, false): PreviewRGB(1, 0.97, 0.88)
        case (_, true): PreviewRGB(0.66, 0.77, 1)
        }
    }

    private var windowLightStrength: Double {
        (room.view == .rain ? 0.4 : 1) * (darkOutside ? 0.55 : 1)
    }

    /// The floor recedes toward a point above the middle of the room.
    private static let vanishing = CGPoint(x: 180, y: 30)
    /// How far window light drifts sideways on its way across the floor.
    private static let lightSkew = 38.0

    /// A floor point: `u` along the wall line, `depth` 0 at the wall to 1 at the front edge.
    func floorPoint(_ u: Double, _ depth: Double) -> CGPoint {
        let y = floorY + (ThemeRoomScene.designHeight - floorY) * depth
        let vp = Self.vanishing
        return CGPoint(x: vp.x + (u - vp.x) * (y - vp.y) / (floorY - vp.y), y: y)
    }

    /// The window's two columns of glass, as spans along the wall.
    private var glassColumns: [(Double, Double)] {
        let glass = ThemeRoomScene.windowGlass
        return [(glass.minX, glass.midX - 1.2), (glass.midX + 1.2, glass.maxX)]
    }

    /// The window's four panes where their light lands on the floor, `grow` wider all round.
    private func windowLightPanes(grow: Double) -> Path {
        var path = Path()
        let deep = grow / 60
        for (u0, u1) in glassColumns {
            for (d0, d1) in [(0.07 - deep, 0.5 + deep), (0.54 - deep, 0.97 + deep)] {
                path.move(to: floorPoint(u0 - grow + Self.lightSkew * d0, d0))
                path.addLine(to: floorPoint(u1 + grow + Self.lightSkew * d0, d0))
                path.addLine(to: floorPoint(u1 + grow + Self.lightSkew * d1, d1))
                path.addLine(to: floorPoint(u0 - grow + Self.lightSkew * d1, d1))
                path.closeSubpath()
            }
        }
        return path
    }

    /// Window light lying on the floor, or on whatever the context is clipped to; soft-edged by nesting.
    func fillWindowLight(_ c: inout GraphicsContext, strength: Double = 1) {
        let alpha = (darkOutside ? 0.2 : 0.27) * windowLightStrength * strength / 4
        // Uneven shares, so the layers' 8-bit steps do not line up into bands.
        for (grow, share) in [(-1.3, 0.82), (-0.45, 1.06), (0.45, 0.94), (1.3, 1.18)] {
            c.fill(windowLightPanes(grow: grow), with: verticalFade(windowLight, [alpha * share, alpha * share * 0.55], floorY, ThemeRoomScene.designHeight))
        }
    }

    /// The light in the air over everything, and the dark gathering at the frame's edges.
    func drawLight(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound, width = right - left
        var lit = c
        lit.blendMode = .plusLighter
        if night, let pendantX {
            var cone = lit
            cone.translateBy(x: pendantX - 164, y: 0)
            pivot(&cone, at: pt(164, ceiling), degrees: pendantAngle)
            drawPendantLight(&cone)
        }
        if room.style == .apartment { drawWindowBeams(&lit) }

        // Vignette.
        let edge = night ? 0.33 : 0.12
        let top = ceiling - 2, height = ThemeRoomScene.designHeight + 2 - top
        let frame = CGRect(x: left, y: top, width: width, height: height)
        c.fill(Path(frame), with: .linearGradient(
            Gradient(stops: [.init(color: .black.opacity(edge), location: 0), .init(color: .black.opacity(0), location: 0.2),
                             .init(color: .black.opacity(0), location: 0.82), .init(color: .black.opacity(edge * 0.8), location: 1)]),
            startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: right, y: 0)))
        c.fill(Path(frame), with: .linearGradient(
            Gradient(stops: [.init(color: .black.opacity(edge * 0.7), location: 0), .init(color: .black.opacity(0), location: 0.22),
                             .init(color: .black.opacity(0), location: 0.86), .init(color: .black.opacity(edge * 0.7), location: 1)]),
            startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: top + height)))
    }

    /// Light fanning out from `apex` across `shape`. `rays` are degrees clockwise from
    /// east with an opacity each; `fade` masks the fan along its length. One fill, since
    /// stacking many faint ones bands in 8-bit color.
    private func fan(_ lit: inout GraphicsContext, apex: CGPoint, color: PreviewRGB, rays: [(Double, Double)], shape: Path,
                     fade: GraphicsContext.Shading) {
        var stops = [Gradient.Stop(color: color.color(0), location: 0)]
        stops += rays.map { Gradient.Stop(color: color.color($0.1), location: $0.0 / 360) }
        stops.append(Gradient.Stop(color: color.color(0), location: 1))
        lit.drawLayer { layer in
            layer.blendMode = .normal
            layer.clipToLayer { $0.fill(shape, with: fade) }
            layer.fill(shape, with: .conicGradient(Gradient(stops: stops), center: apex))
        }
    }

    /// The pendant's cone and its pool on the floor.
    private func drawPendantLight(_ lit: inout GraphicsContext) {
        let x = 164.0
        fan(&lit, apex: pt(x, 7.3), color: lampLight,
            rays: [(61, 0), (70, 0.07), (80, 0.2), (90, 0.27), (100, 0.2), (110, 0.07), (119, 0)],
            shape: Path(CGRect(x: x - 66, y: 31, width: 132, height: 93)), fade: verticalFade(.black, [1, 0.5, 0.04], 31, 124))
        softEllipse(&lit, CGRect(x: x - 78, y: 111, width: 156, height: 30), lampLight, 0.11)
        softEllipse(&lit, CGRect(x: x - 38, y: 115, width: 76, height: 15), lampLight, 0.07)
    }

    /// Sun or moon slanting in through the glass, with dust adrift in the daylight.
    private func drawWindowBeams(_ lit: inout GraphicsContext) {
        guard room.view != .rain else { return }
        let glass = ThemeRoomScene.windowGlass
        let skew = Self.lightSkew, near = 0.97, far = 0.07
        // Every ray leaves the point the light's direction vanishes to, up and left of the frame.
        let source = pt(57, -280)
        let reach = floorPoint(glass.maxX + skew * near, near)
        let hull = poly([pt(glass.minX, glass.minY), pt(glass.maxX, glass.minY), reach, floorPoint(glass.minX + skew * near, near),
                         floorPoint(glass.minX + skew * far, far), pt(glass.minX, glass.maxY)])
        let peak = darkOutside ? 0.15 : 0.23
        let streaks = [(52.4, 0), (53.3, 1), (55.2, 0.7), (56, 0.25), (57, 0.9), (59, 0.6), (59.8, 0.2), (60.8, 0.85),
                       (63, 0.5), (63.8, 0.15), (64.8, 0.6), (66.5, 0.35), (67.4, 0)]
        // Faint across the glass itself, strongest just inside the room, thinning toward the floor.
        fan(&lit, apex: source, color: windowLight, rays: streaks.map { ($0.0, $0.1 * peak) }, shape: hull,
            fade: .linearGradient(Gradient(stops: [.init(color: .black.opacity(0.1), location: 0), .init(color: .black, location: 0.42),
                                                   .init(color: .black.opacity(0.4), location: 1)]),
                                  startPoint: pt(glass.midX - 12, glass.minY + 14), endPoint: reach))
        for index in 0..<18 {
            let slope = tan((53.4 + 9.2 * hash(index, 71)) * .pi / 180)
            let fall = fract(hash(index, 73) + (reduceMotion ? 0 : time * (0.004 + 0.006 * hash(index, 72))))
            let y = glass.minY + 6 + fall * 118
            let wobble = reduceMotion ? 0 : sin(time * 0.5 + Double(index) * 1.7) * 1.2
            let twinkle = reduceMotion ? 0.6 : 0.3 + 0.7 * pow(sin(time * (0.5 + hash(index, 75)) + Double(index) * 2.3), 2)
            lit.fill(circle(pt(source.x + (y - source.y) / slope + wobble, y), 0.25 + 0.3 * hash(index, 76)),
                     with: solid(windowLight, 0.5 * twinkle * sin(fall * .pi)))
        }
    }

    // MARK: Shell

    static let wainscotTop = 90.0

    func drawShell(_ c: inout GraphicsContext) {
        if room.style == .apartment {
            drawWall(&c)
        } else {
            drawBackdrop(&c)
        }
        guard showsFloor else { return }
        if [.station, .machineRoom, .arcade, .castle, .adobe, .garden].contains(room.style) {
            drawTileFloor(&c)
        } else {
            drawFloor(&c)
        }
    }

    private func drawWall(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound, width = right - left
        let top = ceiling - 2
        let wall = CGRect(x: left, y: top, width: width, height: floorY - top)
        c.fill(Path(wall), with: vertical([p.background.mix(p.foreground, 0.035), p.background,
                                           p.background.mix(.black, night ? 0.12 : 0.03)], ceiling, floorY))
        drawWallpaper(&c, wall)

        // Daylight falls off away from the window; at night the corners sink
        // and the pendant leaves a pool on the wall behind it.
        let dim = night ? 0.34 : 0.13
        let fade = { (x: Double) in min(max((x - left) / width, 0), 1) }
        c.fill(Path(wall), with: .linearGradient(
            Gradient(stops: [.init(color: .black.opacity(dim), location: 0), .init(color: .black.opacity(0), location: fade(188)),
                             .init(color: .black.opacity(0), location: fade(306)), .init(color: .black.opacity(dim * 0.6), location: 1)]),
            startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: right, y: 0)))
        c.fill(Path(CGRect(x: left, y: top, width: width, height: 36)), with: verticalFade(.black, [dim * 0.8, 0], ceiling, ceiling + 34))
        if night {
            var lit = c
            lit.clip(to: Path(wall))
            glow(&lit, pt(164, 59), 82, lampLight, 0.105)
            glow(&lit, pt(253, 63), 95, p.blue.mix(windowLight, 0.45), 0.1)
            softEllipse(&lit, CGRect(x: 24, y: -2, width: 140, height: 104), p.magenta, 0.085)
        }

        if ceiling < -4 {
            // Crown molding where the raised wall meets the ceiling.
            c.fill(Path(CGRect(x: left, y: top, width: width, height: 7)),
                   with: vertical([p.trim.mix(.black, 0.2), p.trim.mix(.white, 0.1), p.trim.mix(.black, 0.06)], ceiling, ceiling + 5))
            c.fill(Path(CGRect(x: left, y: ceiling + 5, width: width, height: 0.5)), with: .color(.white.opacity(night ? 0.1 : 0.45)))
            c.fill(Path(CGRect(x: left, y: ceiling + 5.5, width: width, height: 7)), with: verticalFade(.black, [0.2, 0], ceiling + 5.5, ceiling + 12.5))
        }
        // Picture rail.
        c.fill(Path(CGRect(x: left, y: 8, width: width, height: 1.6)), with: vertical([p.trim.mix(.white, 0.1), p.trim.mix(.black, 0.08)], 8, 9.6))
        c.fill(Path(CGRect(x: left, y: 8, width: width, height: 0.45)), with: .color(.white.opacity(night ? 0.1 : 0.4)))
        c.fill(Path(CGRect(x: left, y: 9.6, width: width, height: 2.5)), with: verticalFade(.black, [night ? 0.2 : 0.1, 0], 9.6, 12.1))

        drawWainscot(&c)
        drawSideBays(&c)
        drawGarland(&c)
    }

    /// Recessed panels under a chair rail, over a stepped baseboard.
    private func drawWainscot(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound, width = right - left
        let rail = Self.wainscotTop
        let panel = p.isLight ? p.background.mix(.white, 0.5).mix(.black, 0.035) : p.background.mix(p.foreground, 0.07)
        c.fill(Path(CGRect(x: left, y: rail, width: width, height: floorY - rail)),
               with: vertical([panel.mix(.white, night ? 0.02 : 0.08), panel, panel.mix(.black, night ? 0.2 : 0.06)], rail, floorY))

        // Each panel's bevels: the top always in shade, the sill lit, the sides by where the light is.
        var shaded = Path(), lit = Path(), wells = Path()
        var px = (left / 34).rounded(.down) * 34 + 3
        while px < right {
            let outer = CGRect(x: px, y: rail + 4.4, width: 28, height: 9.4), inner = outer.insetBy(dx: 1.3, dy: 1.2)
            let leftBevel = poly([pt(outer.minX, outer.minY), pt(inner.minX, inner.minY), pt(inner.minX, inner.maxY), pt(outer.minX, outer.maxY)])
            let rightBevel = poly([pt(outer.maxX, outer.minY), pt(outer.maxX, outer.maxY), pt(inner.maxX, inner.maxY), pt(inner.maxX, inner.minY)])
            let lightOnRight = keyLight.x > outer.midX
            shaded.addPath(poly([pt(outer.minX, outer.minY), pt(outer.maxX, outer.minY), pt(inner.maxX, inner.minY), pt(inner.minX, inner.minY)]))
            lit.addPath(poly([pt(outer.minX, outer.maxY), pt(inner.minX, inner.maxY), pt(inner.maxX, inner.maxY), pt(outer.maxX, outer.maxY)]))
            shaded.addPath(lightOnRight ? rightBevel : leftBevel)
            lit.addPath(lightOnRight ? leftBevel : rightBevel)
            wells.addRect(inner)
            px += 34
        }
        c.fill(wells, with: verticalFade(.black, [night ? 0.2 : 0.07, night ? 0.06 : 0.01], rail + 5.6, rail + 12.6))
        c.fill(shaded, with: .color(.black.opacity(night ? 0.34 : 0.15)))
        c.fill(lit, with: .color(.white.opacity(night ? 0.07 : 0.75)))

        // Chair rail: a rounded nose over a bead.
        c.fill(Path(CGRect(x: left, y: rail - 1.2, width: width, height: 2.6)),
               with: vertical([p.trim.mix(.white, 0.2), p.trim.mix(.white, 0.04), p.trim.mix(.black, 0.12)], rail - 1.2, rail + 1.4))
        c.fill(Path(CGRect(x: left, y: rail - 1.2, width: width, height: 0.45)), with: .color(.white.opacity(night ? 0.14 : 0.6)))
        c.fill(Path(CGRect(x: left, y: rail + 1.4, width: width, height: 0.8)), with: solid(p.trim.mix(.black, 0.2)))
        c.fill(Path(CGRect(x: left, y: rail + 2.2, width: width, height: 3)), with: verticalFade(.black, [night ? 0.28 : 0.14, 0], rail + 2.2, rail + 5.2))

        // Baseboard: a molded cap, the face, and a shoe along the floor.
        let cap = floorY - 7.4
        c.fill(Path(CGRect(x: left, y: cap, width: width, height: 1.7)), with: vertical([p.trim.mix(.white, 0.2), p.trim.mix(.black, 0.06)], cap, cap + 1.7))
        c.fill(Path(CGRect(x: left, y: cap, width: width, height: 0.45)), with: .color(.white.opacity(night ? 0.13 : 0.6)))
        c.fill(Path(CGRect(x: left, y: cap + 1.7, width: width, height: 4.1)),
               with: vertical([p.trim.mix(.black, 0.1), p.trim.mix(.white, 0.07), p.trim.mix(.black, 0.05)], cap + 1.7, cap + 5.8))
        c.fill(Path(CGRect(x: left, y: floorY - 1.6, width: width, height: 1.6)), with: vertical([p.trim.mix(.white, 0.04), p.trim.mix(.black, 0.2)], floorY - 1.6, floorY))
        c.fill(Path(CGRect(x: left, y: floorY - 1.6, width: width, height: 0.35)), with: .color(.white.opacity(night ? 0.08 : 0.4)))
    }

    private func drawFloor(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound
        let bottom = ThemeRoomScene.designHeight + 2
        let floor = CGRect(x: left, y: floorY, width: right - left, height: bottom - floorY)
        var f = c
        f.clip(to: Path(floor))
        f.fill(Path(floor), with: vertical([p.wood.mix(.black, 0.2), p.wood, p.wood.mix(.white, 0.05)], floorY, bottom))

        // Boards run toward the viewer, cut into planks at staggered joints, each plank its own tone.
        let board = 9.0, end = 1.1
        var tones = [Path(), Path(), Path(), Path()]
        var seams = Path(), bevels = Path(), grain = Path(), knots = Path()
        var index = Int((left / board).rounded(.down))
        while Double(index) * board < right {
            let u0 = Double(index) * board, u1 = u0 + board
            seams.move(to: floorPoint(u0, 0))
            seams.addLine(to: floorPoint(u0, end))
            bevels.move(to: floorPoint(u0 + 0.55, 0))
            bevels.addLine(to: floorPoint(u0 + 0.55, end))
            var start = 0.0, joint = 0.12 + 0.5 * hash(index, 2), plank = index * 7
            while start < end {
                let stop = min(joint, end)
                let tone = Int(hash(plank, 1) * 6)
                if tone < 4 {
                    tones[tone].addPath(poly([floorPoint(u0, start), floorPoint(u1, start), floorPoint(u1, stop), floorPoint(u0, stop)]))
                }
                if stop < end {
                    seams.move(to: floorPoint(u0, stop))
                    seams.addLine(to: floorPoint(u1, stop))
                }
                for line in 0..<3 {
                    let across = u0 + board * (0.14 + 0.72 * hash(plank, 4 + line))
                    let from = start + (stop - start) * 0.6 * hash(plank, 7 + line)
                    grain.move(to: floorPoint(across, from))
                    grain.addLine(to: floorPoint(across, min(stop, from + (stop - start) * (0.3 + 0.5 * hash(plank, 10 + line)))))
                }
                if hash(plank, 13) < 0.14 {
                    let knot = floorPoint(u0 + board * (0.3 + 0.4 * hash(plank, 14)), (start + stop) / 2)
                    knots.addEllipse(in: CGRect(x: knot.x - 1.1, y: knot.y - 0.45, width: 2.2, height: 0.9))
                }
                start = stop
                joint += 0.42 + 0.3 * hash(plank, 3)
                plank += 1
            }
            index += 1
        }
        f.fill(tones[0], with: .color(.black.opacity(0.11)))
        f.fill(tones[1], with: .color(.black.opacity(0.05)))
        f.fill(tones[2], with: .color(.white.opacity(0.045)))
        f.fill(tones[3], with: .color(.white.opacity(0.085)))
        f.stroke(grain, with: .color(.black.opacity(0.075)), lineWidth: 0.35)
        f.fill(knots, with: .color(.black.opacity(0.13)))
        f.stroke(knots, with: .color(.black.opacity(0.1)), lineWidth: 0.3)
        f.stroke(bevels, with: .color(.white.opacity(night ? 0.035 : 0.09)), lineWidth: 0.4)
        f.stroke(seams, with: .color(.black.opacity(0.26)), lineWidth: 0.45)

        // The finish: the wall mirrored in it, the window as a long streak, then
        // the window's light, and shadow under the baseboard.
        f.fill(Path(floor), with: verticalFade(p.background, [night ? 0.3 : 0.2, 0], floorY, floorY + 15))
        // Colored light pools on the boards, with a long, cool reflection under the glass.
        if night {
            f.fill(Path(floor), with: verticalFade(p.background, [0.52, 0.2, 0.5], floorY, bottom))
            softEllipse(&f, CGRect(x: 59, y: 105, width: 206, height: 56), lampLight, 0.18)
            softEllipse(&f, CGRect(x: 202, y: 86, width: 98, height: 116), p.cyan, 0.16)
        }
        if room.style == .lodge {
            softEllipse(&f, CGRect(x: 209, y: 103, width: 102, height: 54), PreviewRGB(1, 0.45, 0.15), 0.3 + 0.03 * sin(time * 6))
        }
        let sheen = (darkOutside ? 0.07 : 0.1) * (room.view == .rain ? 0.5 : 1)
        for (u0, u1) in glassColumns {
            softEllipse(&f, CGRect(x: u0 - 6 - (reversedPlan ? 150 : 0), y: floorY - 42, width: u1 - u0 + 12, height: 84), windowLight, sheen, core: 0.35)
        }
        if room.style == .apartment { fillWindowLight(&f) }
        f.fill(Path(floor), with: verticalFade(.black, [0.36, 0.1, 0], floorY, floorY + 7))
    }

    // MARK: Helpers

    func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    func circle(_ center: CGPoint, _ radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    func rounded(_ rect: CGRect, _ radius: Double) -> Path {
        Path(roundedRect: rect, cornerRadius: radius)
    }

    func poly(_ points: [CGPoint]) -> Path {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    func fract(_ x: Double) -> Double { x - x.rounded(.down) }

    /// A stable 0..<1 scatter for the `index`th of something.
    func hash(_ index: Int, _ salt: Int = 0) -> Double {
        fract(sin(Double(index) * 12.9898 + Double(salt) * 78.233) * 43758.5453)
    }

    func solid(_ color: PreviewRGB, _ opacity: Double = 1) -> GraphicsContext.Shading {
        .color(color.color(opacity))
    }

    func vertical(_ colors: [PreviewRGB], _ y0: Double, _ y1: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { $0.color() }), startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y1))
    }

    func horizontal(_ colors: [PreviewRGB], _ x0: Double, _ x1: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { $0.color() }), startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x1, y: 0))
    }

    /// `colors` across x0...x1, lightest first, turned so the light end faces the key light.
    func lit(_ colors: [PreviewRGB], _ x0: Double, _ x1: Double) -> GraphicsContext.Shading {
        horizontal(keyLight.x > (x0 + x1) / 2 ? colors.reversed() : colors, x0, x1)
    }

    /// One color at a run of opacities, top to bottom.
    func verticalFade(_ color: PreviewRGB, _ alphas: [Double], _ y0: Double, _ y1: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: alphas.map { color.color($0) }), startPoint: CGPoint(x: 0, y: y0), endPoint: CGPoint(x: 0, y: y1))
    }

    func horizontalFade(_ color: PreviewRGB, _ alphas: [Double], _ x0: Double, _ x1: Double) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: alphas.map { color.color($0) }), startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x1, y: 0))
    }

    /// A soft-edged ellipse, for shadows and pools of light; no blur filter needed.
    func softEllipse(_ c: inout GraphicsContext, _ rect: CGRect, _ color: PreviewRGB, _ opacity: Double, core: Double = 0.3) {
        guard rect.width > 0, rect.height > 0 else { return }
        var layer = c
        layer.translateBy(x: rect.midX, y: rect.midY)
        layer.scaleBy(x: 1, y: rect.height / rect.width)
        let radius = rect.width / 2
        layer.fill(circle(.zero, radius), with: .radialGradient(
            Gradient(stops: [.init(color: color.color(opacity), location: 0), .init(color: color.color(opacity * 0.75), location: core),
                             .init(color: color.color(0), location: 1)]),
            center: .zero, startRadius: 0, endRadius: radius))
    }

    /// Rounds a flat `shape`: a highlight on the side facing the key light, a falloff on the far side.
    func volume(_ c: inout GraphicsContext, _ shape: Path, in rect: CGRect, highlight: Double = 0.16, shadow: Double = 0.2) {
        let dx = keyLight.x - rect.midX, dy = keyLight.y - rect.midY
        let reach = max(1, hypot(dx, dy))
        // Lit from above whatever the angle, so the highlight stays in the top half.
        let center = pt(rect.midX + dx / reach * rect.width * 0.3, rect.midY + min(dy / reach, -0.4) * rect.height * 0.4)
        var layer = c
        layer.clip(to: shape)
        layer.fill(Path(rect), with: .radialGradient(
            Gradient(stops: [.init(color: .white.opacity(night ? highlight * 0.6 : highlight), location: 0), .init(color: .white.opacity(0), location: 0.42),
                             .init(color: .black.opacity(0), location: 0.5), .init(color: .black.opacity(shadow), location: 1)]),
            center: center, startRadius: 0, endRadius: max(rect.width, rect.height) * 0.95))
    }

    /// Light added to whatever is beneath it.
    func glow(_ c: inout GraphicsContext, _ center: CGPoint, _ radius: Double, _ color: PreviewRGB, _ opacity: Double) {
        var lit = c
        lit.blendMode = .plusLighter
        softEllipse(&lit, CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), color, opacity, core: 0.2)
    }

    /// Colored light spilling onto the wall: added at night, laid over by day.
    func spill(_ c: inout GraphicsContext, _ center: CGPoint, _ radius: Double, _ color: PreviewRGB, _ opacity: Double) {
        if night {
            glow(&c, center, radius, color, opacity)
        } else {
            softEllipse(&c, CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), color, opacity * 0.8, core: 0.2)
        }
    }

    /// The shadow something standing on the floor leaves under itself.
    func groundShadow(_ c: inout GraphicsContext, x: Double, y: Double, width: Double, height: Double = 6, opacity: Double = 0.34) {
        guard !isReflection else { return }
        softEllipse(&c, CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), .black, opacity, core: 0.45)
    }

    /// The soft shade something standing clear of the wall leaves on it.
    func wallShade(_ c: inout GraphicsContext, _ rect: CGRect, opacity: Double, core: Double = 0.5) {
        guard !isReflection else { return }
        softEllipse(&c, rect, .black, opacity, core: core)
    }

    /// The shadow something flat on the wall casts down and away from the window.
    func wallShadow(_ c: inout GraphicsContext, _ rect: CGRect, radius: Double = 1, opacity: Double = 0.2) {
        guard !isReflection else { return }
        c.drawLayer { layer in
            layer.addFilter(.shadow(color: .black.opacity(opacity), radius: 2.4, x: -1.4, y: 2, options: .shadowOnly))
            layer.fill(rounded(rect, radius), with: .color(.black))
        }
    }

    func label(_ c: inout GraphicsContext, _ text: String, at point: CGPoint, size: Double, weight: Font.Weight,
               color: PreviewRGB, design: Font.Design, anchor: UnitPoint = .center) {
        let resolved = c.resolve(Text(verbatim: text).font(.system(size: size, weight: weight, design: design)).foregroundColor(color.color()))
        c.draw(resolved, at: point, anchor: anchor)
    }
}
