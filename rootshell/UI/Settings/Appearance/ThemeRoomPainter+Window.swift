//
//  ThemeRoomPainter+Window.swift
//  rootshell
//
//  The room's window: frame, curtains, and the view outside.
//

import SwiftUI

nonisolated extension ThemeRoomPainter {
    // MARK: Window

    func drawWindow(_ c: inout GraphicsContext) {
        let glass = ThemeRoomScene.windowGlass
        let sash = glass.insetBy(dx: -2.6, dy: -2.6)
        let casing = glass.insetBy(dx: -5.6, dy: -5.6)
        let frame = p.isLight ? PreviewRGB.white.mix(p.background, 0.15) : p.background.mix(p.foreground, 0.28)
        let edgeLight = Color.white.opacity(night ? 0.12 : 0.55)

        // Light blooming onto the wall around the opening.
        if darkOutside {
            glow(&c, CGPoint(x: glass.midX, y: glass.midY), 72, windowLight, room.view == .rain ? 0.03 : 0.06)
        } else {
            softEllipse(&c, casing.insetBy(dx: -48, dy: -36), windowLight, room.view == .rain ? 0.16 : 0.32)
        }
        wallShadow(&c, casing, radius: 2, opacity: night ? 0.4 : 0.2)
        c.fill(rounded(casing, 2), with: vertical([frame.mix(.white, 0.12), frame.mix(.black, 0.1)], casing.minY, casing.maxY))
        c.stroke(rounded(casing.insetBy(dx: 0.3, dy: 0.3), 1.8), with: .color(edgeLight), lineWidth: 0.4)
        c.fill(rounded(sash, 1), with: solid(frame))
        c.stroke(rounded(sash, 1), with: .color(.black.opacity(night ? 0.3 : 0.14)), lineWidth: 0.4)

        var view = c
        view.clip(to: Path(glass))
        drawView(&view, glass)
        // The reveal's shadow across the top and side of the glass, then reflections.
        view.fill(Path(glass), with: verticalFade(.black, [0.3, 0], glass.minY, glass.minY + 4))
        view.fill(Path(glass), with: horizontalFade(.black, [0.2, 0], glass.minX, glass.minX + 3))
        let sheen = darkOutside ? 0.05 : 0.11
        for (offset, breadth, alpha) in [(16.0, 13.0, sheen), (36.0, 4.0, sheen * 0.7)] {
            view.fill(poly([CGPoint(x: glass.minX + offset, y: glass.minY), CGPoint(x: glass.minX + offset + breadth, y: glass.minY),
                            CGPoint(x: glass.minX + offset + breadth - 26, y: glass.maxY), CGPoint(x: glass.minX + offset - 26, y: glass.maxY)]),
                      with: .color(.white.opacity(alpha)))
        }
        c.stroke(Path(glass), with: .color(.black.opacity(0.24)), lineWidth: 0.5)

        // Mullions, lit on the top and left.
        let upright = CGRect(x: glass.midX - 1.2, y: glass.minY, width: 2.4, height: glass.height)
        let rail = CGRect(x: glass.minX, y: glass.midY - 1.2, width: glass.width, height: 2.4)
        c.fill(Path(upright), with: solid(frame))
        c.fill(Path(rail), with: solid(frame))
        c.fill(Path(CGRect(x: upright.minX, y: upright.minY, width: 0.5, height: upright.height)), with: .color(edgeLight))
        c.fill(Path(CGRect(x: upright.maxX - 0.5, y: upright.minY, width: 0.5, height: upright.height)), with: .color(.black.opacity(0.14)))
        c.fill(Path(CGRect(x: rail.minX, y: rail.minY, width: rail.width, height: 0.5)), with: .color(edgeLight))
        c.fill(Path(CGRect(x: rail.minX, y: rail.maxY - 0.5, width: rail.width, height: 0.5)), with: .color(.black.opacity(0.14)))

        // A sash lock where the rails meet.
        c.fill(rounded(CGRect(x: glass.midX - 2.3, y: glass.midY - 1, width: 4.6, height: 2), 0.7),
               with: vertical([brass.mix(.white, 0.45), brass.mix(.black, 0.25)], glass.midY - 1, glass.midY + 1))
        c.fill(circle(CGPoint(x: glass.midX, y: glass.midY), 0.5), with: solid(brass.mix(.black, 0.45)))

        let sill = CGRect(x: casing.minX - 4, y: casing.maxY - 1.2, width: casing.width + 8, height: 3.8)
        c.fill(Path(CGRect(x: sill.minX + 2, y: sill.maxY, width: sill.width - 4, height: 4)),
               with: verticalFade(.black, [night ? 0.36 : 0.18, 0], sill.maxY, sill.maxY + 4))
        c.fill(rounded(sill, 1.2), with: vertical([frame.mix(.white, 0.18), frame.mix(.black, 0.12)], sill.minY, sill.maxY))
        c.fill(Path(CGRect(x: sill.minX + 1, y: sill.minY, width: sill.width - 2, height: 0.5)), with: .color(edgeLight))

        let rod = CGRect(x: 177, y: 10.8, width: 142, height: 2.2)
        c.fill(rounded(rod, 1.1), with: vertical([brass.mix(.white, 0.4), brass, brass.mix(.black, 0.35)], rod.minY, rod.maxY))
        for x in [rod.minX, rod.maxX] {
            c.fill(circle(CGPoint(x: x, y: rod.midY), 2.3), with: .radialGradient(
                Gradient(colors: [brass.mix(.white, 0.55).color(), brass.mix(.black, 0.3).color()]),
                center: CGPoint(x: x - 0.7, y: rod.midY - 0.8), startRadius: 0, endRadius: 3))
        }
        drawCurtain(&c, outer: 183, dir: 1)
        drawCurtain(&c, outer: 313, dir: -1)
    }

    /// Velvet drapes gathered into a braided tie. Each fold runs from its
    /// own ring through the waist to a free, independently moving hem.
    private func drawCurtain(_ c: inout GraphicsContext, outer: Double, dir: Double) {
        var cloth = c
        cloth.translateBy(x: outer, y: 0)
        cloth.scaleBy(x: dir, y: 1)
        let fabric = p.magenta.mix(p.background, night ? 0.29 : 0.24)
        let wind = reduceMotion ? 0 : dir * (sin(time * 1.2 + dir) * 2 + impulse(at: outer) * 6)
        let top = 13.2, waist = 66.0
        func drape(_ t: Double, reverse: Bool, path: inout Path) {
            let ring = pt(t * 26, top)
            let gather = pt(-4 + 12 * t, waist - 2 * t)
            let hem = pt(-7 + 24 * t + wind, 104 + sin(t * 4 + time * 1.2) * 0.8)
            let a = pt(t * 26, 40), b = pt(-6 + t * 19, 56)
            let d = pt(-3 + 11 * t, 77), e = pt(hem.x - 2 * t, 89)
            if reverse {
                path.addQuadCurve(to: hem, control: pt(hem.x + 2.3, hem.y + 2.6))
                path.addCurve(to: gather, control1: e, control2: d)
                path.addCurve(to: ring, control1: b, control2: a)
            } else {
                path.move(to: ring)
                path.addCurve(to: gather, control1: a, control2: b)
                path.addCurve(to: hem, control1: d, control2: e)
            }
        }
        var shadow = Path()
        drape(1, reverse: false, path: &shadow)
        drape(0, reverse: true, path: &shadow)
        cloth.fill(shadow.offsetBy(dx: -2.6, dy: 1.6), with: solid(.black, night ? 0.24 : 0.13))
        let dim = fabric.mix(.black, 0.52)
        for i in 0..<5 {
            let t = Double(i) / 5
            var fold = Path()
            drape(t + 0.2, reverse: false, path: &fold)
            drape(t, reverse: true, path: &fold)
            fold.closeSubpath()
            let light = fabric.mix(.white, 0.1 + t * 0.18)
            cloth.fill(fold, with: vertical([dim, fabric, light, dim, fabric, dim], top, 105))
            cloth.stroke(fold, with: solid(dim, 0.92), lineWidth: 0.85)
            var crest = Path()
            drape(t + 0.08, reverse: false, path: &crest)
            cloth.stroke(crest, with: verticalFade(.white, [0, 0.32, 0.05, 0.18], top, 104), lineWidth: 1.1)
            let ring = Path(ellipseIn: CGRect(x: t * 26 + 1.6, y: 10, width: 2, height: 4))
            cloth.stroke(ring, with: solid(brass), lineWidth: 0.7)
        }
        var edge = Path()
        drape(1, reverse: false, path: &edge)
        cloth.stroke(edge, with: solid(windowLight, 0.65), style: StrokeStyle(lineWidth: 0.8, dash: [2, 0.6]))
        var tie = Path()
        tie.move(to: pt(-5, waist - 1))
        tie.addQuadCurve(to: pt(9, waist - 3), control: pt(1, waist + 2))
        tie.addQuadCurve(to: pt(6 + wind * 0.5, 76), control: pt(9, 70))
        cloth.stroke(tie.offsetBy(dx: 0, dy: 1), with: solid(.black, 0.32), lineWidth: 1.8)
        cloth.stroke(tie, with: solid(brass), lineWidth: 1.8)
        cloth.stroke(tie, with: solid(lampLight, 0.85), style: StrokeStyle(lineWidth: 1, dash: [0.8, 0.55]))
        let x = 6 + wind * 0.5
        cloth.fill(poly([pt(x, 74), pt(x + 2, 82), pt(x - 2, 82)]), with: horizontal([brass, lampLight, brass], x - 2, x + 2))
        cloth.fill(circle(pt(x, 76), 1.6), with: solid(lampLight))
    }

    // MARK: View

    func drawView(_ c: inout GraphicsContext, _ g: CGRect) {
        switch room.feature {
        case .reef, .abyss: return drawUnderwater(&c, g)
        case .lookout: return drawLookout(&c, g)
        case .vampire: return drawGothicSky(&c, g)
        case .stainedGlass(let petals): return drawStainedGlass(&c, g, petals: petals)
        default: break
        }
        let dark = darkOutside
        let skyTop: PreviewRGB, skyBottom: PreviewRGB
        switch (room.view, dark) {
        case (.desert, false): skyTop = PreviewRGB(0.95, 0.6, 0.42); skyBottom = PreviewRGB(1, 0.88, 0.62)
        case (.desert, true): skyTop = PreviewRGB(0.13, 0.1, 0.28); skyBottom = PreviewRGB(0.86, 0.45, 0.36)
        case (.rain, false): skyTop = PreviewRGB(0.45, 0.51, 0.59); skyBottom = PreviewRGB(0.7, 0.75, 0.82)
        case (.rain, true): skyTop = PreviewRGB(0.07, 0.09, 0.13); skyBottom = PreviewRGB(0.17, 0.2, 0.27)
        case (.space, _): skyTop = PreviewRGB(0.02, 0.02, 0.09).mix(p.blue, 0.06); skyBottom = PreviewRGB(0.14, 0.08, 0.27).mix(p.magenta, 0.12)
        case (.snow, false): skyTop = PreviewRGB(0.56, 0.73, 0.92); skyBottom = PreviewRGB(0.9, 0.95, 1)
        case (_, false): skyTop = PreviewRGB(0.36, 0.66, 0.96).mix(p.blue, 0.2); skyBottom = PreviewRGB(0.84, 0.93, 1)
        case (_, true): skyTop = PreviewRGB(0.03, 0.05, 0.14).mix(p.blue, 0.1); skyBottom = PreviewRGB(0.14, 0.18, 0.36).mix(p.blue, 0.15)
        }
        c.fill(Path(g), with: vertical([skyTop, skyBottom], g.minY, g.maxY))
        // Colored haze at the horizon ties the different landscapes to the theme.
        let dusk = p.magenta.mix(p.red, 0.4)
        softEllipse(&c, g.insetBy(dx: -19, dy: 4).offsetBy(dx: -8, dy: 15), dusk, dark ? 0.32 : 0.16)
        if room.feature == .roses {
            c.fill(Path(g), with: verticalFade(p.red.mix(.white, 0.2), [0.11, 0.65, 0.24], g.minY, g.maxY))
        }
        if room.feature == .tokyoStorm {
            c.fill(Path(g), with: verticalFade(p.cyan, [0, 0.35, 0.12], g.minY, g.maxY))
            for i in 0..<5 {
                let x = g.width * hash(i, 72)
                softEllipse(&c, CGRect(x: x - 35, y: g.minY - 8, width: 70, height: 18 + hash(i, 75) * 17),
                            skyTop.mix(.black, 0.5), 0.62)
            }
        } else if dark && room.view != .rain {
            if room.view == .space { drawNebula(&c, g) }
            if [.snow, .forest, .sky].contains(room.view) {
                // The lower edge of a ribbon of northern lights.
                for i in 0..<2 {
                    var veil = Path()
                    let drift = reduceMotion ? 0 : sin(time * 0.5 + Double(i)) * 5
                    veil.move(to: pt(g.minX, g.minY))
                    veil.addLine(to: pt(g.minX, g.minY + 22 + Double(i) * 5))
                    veil.addCurve(to: pt(g.maxX, g.minY + 7), control1: pt(g.minX + 31, g.minY + drift),
                                  control2: pt(g.midX, g.minY + 30 + drift))
                    c.fill(veil, with: verticalFade(i == 0 ? p.green : p.cyan, [0, 0.08, 0.38], g.minY, g.minY + 25))
                }
            }
            if room.feature == .aurora { drawNorthernLights(&c, g) }
            drawStars(&c, g, count: room.view == .space ? 46 : 24)
            if room.feature == .roses {
                drawMoon(&c, pt(g.midX + 9, g.minY + 17))
            } else if room.feature == .tokyoMoon {
                var moon = c
                moon.translateBy(x: g.minX + g.width * 0.85, y: g.minY + 12)
                moon.scaleBy(x: 1.9, y: 1.9)
                drawMoon(&moon, .zero)
            } else if room.view != .space && room.feature != .eclipse { drawMoon(&c, CGPoint(x: g.maxX - 14, y: g.minY + 13)) }
        } else if !dark && room.view != .rain && room.view != .desert {
            // The sun is just out of frame, up and to the left.
            c.fill(Path(g), with: .radialGradient(Gradient(colors: [.white.opacity(0.8), .white.opacity(0)]),
                                                  center: CGPoint(x: g.minX + 3, y: g.minY + 2), startRadius: 0, endRadius: 48))
            let drift = reduceMotion ? 0 : time * 1.6
            for index in 0..<3 {
                let cx = g.minX + fract(Double(index) * 0.37 + 0.2 + drift / (g.width + 40)) * (g.width + 40) - 20
                cloud(&c, CGPoint(x: cx, y: g.minY + 11 + Double(index % 2) * 11), [1, 0.7, 0.5][index], shade: skyTop.mix(.white, 0.6))
            }
        }

        switch room.view {
        case .sky: drawCountryside(&c, g, haze: skyBottom)
        case .city:
            drawCity(&c, g, haze: skyBottom)
            if room.feature == .tokyoStorm { drawRainOnGlass(&c, g) }
        case .snow: drawAlps(&c, g, haze: skyBottom)
        case .forest: drawForest(&c, g, haze: skyBottom)
        case .ocean:
            drawOcean(&c, g, haze: skyBottom)
            if room.feature == .surf { drawSurf(&c, g) }
        case .desert: drawDesert(&c, g, haze: skyBottom, sky: skyTop)
        case .space: drawSpace(&c, g)
        case .rain: drawRain(&c, g, haze: skyBottom)
        }
    }

    private func drawCountryside(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB) {
        let dark = darkOutside
        let near = dark ? PreviewRGB(0.07, 0.14, 0.17) : PreviewRGB(0.4, 0.68, 0.38).mix(p.green, 0.3)
        c.fill(ridge(g, height: 16, roll: 3, wave: 5, phase: 0.6), with: solid(near.mix(haze, 0.66)))
        c.fill(ridge(g, height: 11, roll: 3.4, wave: 4, phase: 2.4), with: solid(near.mix(haze, 0.36)))
        if !dark && !reduceMotion {
            // Birds riding the wind.
            var birds = Path()
            for index in 0..<3 {
                let bx = g.minX + fract(time * 0.012 + Double(index) * 0.09 + 0.3) * (g.width + 20) - 10
                let by = g.minY + 26 + Double(index) * 3.5 + sin(time * 0.8 + Double(index)) * 1.2
                let flap = sin(time * 6 + Double(index) * 2) * 0.7
                birds.move(to: CGPoint(x: bx - 1.8, y: by - 0.6 + flap))
                birds.addQuadCurve(to: CGPoint(x: bx, y: by), control: CGPoint(x: bx - 0.9, y: by - 1.2))
                birds.addQuadCurve(to: CGPoint(x: bx + 1.8, y: by - 0.6 + flap), control: CGPoint(x: bx + 0.9, y: by - 1.2))
            }
            c.stroke(birds, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 0.45, lineCap: .round))
        }
        let front = ridge(g, height: 5.5, roll: 2.6, wave: 3.2, phase: 4.4)
        c.fill(front, with: vertical([near.mix(.white, dark ? 0.04 : 0.14), near.mix(.black, 0.18)], g.maxY - 10, g.maxY))
        // A cottage with the lights on, and a stand of trees.
        let home = CGPoint(x: g.minX + 21, y: g.maxY - 7.2)
        let wall = dark ? PreviewRGB(0.16, 0.17, 0.24) : PreviewRGB(0.97, 0.94, 0.88)
        c.fill(Path(CGRect(x: home.x - 3.6, y: home.y - 4, width: 7.2, height: 4.6)), with: solid(wall))
        c.fill(poly([CGPoint(x: home.x - 4.6, y: home.y - 3.8), CGPoint(x: home.x, y: home.y - 7.6), CGPoint(x: home.x + 4.6, y: home.y - 3.8)]),
               with: solid((dark ? PreviewRGB(0.1, 0.1, 0.15) : PreviewRGB(0.72, 0.32, 0.26)).mix(p.red, 0.2)))
        c.fill(Path(CGRect(x: home.x + 1.6, y: home.y - 7.6, width: 1.2, height: 2.6)), with: solid(wall.mix(.black, 0.25)))
        let lit = dark ? lampLight : PreviewRGB(0.35, 0.45, 0.6)
        c.fill(Path(CGRect(x: home.x - 2.4, y: home.y - 2.8, width: 1.7, height: 1.7)), with: solid(lit))
        c.fill(Path(CGRect(x: home.x + 0.8, y: home.y - 2.8, width: 1.7, height: 1.7)), with: solid(lit))
        if dark { glow(&c, CGPoint(x: home.x, y: home.y - 2), 7, lampLight, 0.35) }
        for (tx, size) in [(48.0, 3.2), (54.0, 2.5), (66.0, 3.6), (72.0, 2.6)] {
            let base = CGPoint(x: g.minX + tx, y: g.maxY - 5.5)
            c.fill(Path(CGRect(x: base.x - 0.4, y: base.y - size, width: 0.8, height: size + 1)), with: solid(PreviewRGB(0.3, 0.22, 0.16).mix(.black, dark ? 0.5 : 0)))
            c.fill(circle(CGPoint(x: base.x, y: base.y - size - 1), size), with: vertical(
                [near.mix(.white, dark ? 0 : 0.12).mix(.black, 0.1), near.mix(.black, 0.36)], base.y - size * 2 - 1, base.y))
        }
    }

    func drawCity(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB, showLandmark: Bool = true) {
        let dark = darkOutside
        if dark {
            c.fill(Path(g), with: verticalFade(p.magenta.mix(PreviewRGB(1, 0.55, 0.3), 0.5), [0, 0.34], g.maxY - 30, g.maxY))
        }
        let tower = dark ? PreviewRGB(0.06, 0.07, 0.13) : PreviewRGB(0.47, 0.55, 0.7).mix(p.blue, 0.1)
        var seed: UInt64 = 0xC17E
        func next(_ range: UInt64) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 33) % range)
        }
        // A hazy far skyline, then the near towers with their windows.
        var far = Path()
        var x = g.minX - 3
        while x < g.maxX {
            let width = 6 + next(7), height = 16 + next(20)
            far.addRect(CGRect(x: x, y: g.maxY - height, width: width, height: height))
            x += width + next(3)
        }
        c.fill(far, with: solid(tower.mix(haze, dark ? 0.3 : 0.62)))

        // Keep the observation deck between the mullions in the second bay.
        let tokyo = showLandmark && [.tokyo, .tokyoStorm, .tokyoMoon].contains(room.feature)
        let landmark = g.minX + g.width * 0.36
        if tokyo { drawObservationTower(&c, x: landmark, base: g.maxY - 5) }
        var near = Path(), panes = Path(), neon = Path(), masts = Path()
        var beacons: [CGPoint] = []
        x = g.minX - 2
        while x < g.maxX {
            let width = 8 + next(7)
            var height = 14 + next(26)
            if tokyo && abs(x + width / 2 - landmark) < 10 + width / 2 {
                height = 12 + height * 0.16
            }
            let body = CGRect(x: x, y: g.maxY - height, width: width, height: height)
            near.addRect(body)
            if next(3) == 0 {
                near.addRect(CGRect(x: body.minX + 1.5, y: body.minY - 3, width: width - 3, height: 3))
            }
            if height > 30 {
                masts.move(to: CGPoint(x: body.midX, y: body.minY))
                masts.addLine(to: CGPoint(x: body.midX, y: body.minY - 6))
                beacons.append(CGPoint(x: body.midX, y: body.minY - 6))
            }
            var wy = body.minY + 2.2
            while wy < g.maxY - 2 {
                var wx = body.minX + 1.4
                while wx < body.maxX - 2 {
                    let roll = next(20)
                    let pane = CGRect(x: wx, y: wy, width: 1.3, height: 1.5)
                    if roll == 0 { neon.addRect(pane) } else if !dark || roll < 9 { panes.addRect(pane) }
                    wx += 2.6
                }
                wy += 3.1
            }
            x += width + 1 + next(2)
        }
        c.fill(near, with: vertical([tower.mix(.white, dark ? 0.05 : 0.14), tower.mix(.black, 0.12)], g.maxY - 40, g.maxY))
        c.stroke(masts, with: solid(tower), lineWidth: 0.5)
        if dark {
            c.fill(panes, with: solid(lampLight, 0.9))
            c.fill(neon, with: solid(p.cyan.mix(.white, 0.3)))
            // A train slips across an elevated track in front of the towers.
            let y = g.maxY - 6
            c.fill(Path(CGRect(x: g.minX, y: y, width: g.width, height: 1.6)), with: solid(tower))
            let start = g.minX - 54 + (g.width + 56) * (reduceMotion ? 0.65 : fract(time * 0.09))
            for i in 0..<3 {
                let x = start + Double(i) * 18
                c.fill(rounded(CGRect(x: x, y: y - 4.2, width: 17.7, height: 4.2), 1.4), with: solid(p.blue.mix(.black, 0.44)))
                c.fill(rounded(CGRect(x: x + 1, y: y - 3.4, width: 15.5, height: 1.8), 0.6), with: solid(lampLight))
            }
            glow(&c, pt(start + 54, y - 1), 5, p.cyan, 0.7)
            let blink = reduceMotion || fract(time / 1.6) < 0.5
            for beacon in beacons where blink {
                glow(&c, beacon, 3.5, PreviewRGB(1, 0.25, 0.2), 0.8)
                c.fill(circle(beacon, 0.6), with: solid(PreviewRGB(1, 0.4, 0.35)))
            }
        } else {
            c.fill(panes, with: solid(tower.mix(.black, 0.35), 0.5))
            c.fill(neon, with: .color(.white.opacity(0.6)))
            c.fill(Path(g), with: verticalFade(.white, [0, 0.3], g.maxY - 16, g.maxY))
        }
    }

    private func drawAlps(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB) {
        let dark = darkOutside
        let dusk = PreviewRGB(0.1, 0.13, 0.26)
        func tone(_ color: PreviewRGB) -> PreviewRGB { dark ? color.mix(dusk, 0.5) : color }
        // A far range in the haze.
        var range = Path()
        range.move(to: CGPoint(x: g.minX, y: g.maxY))
        for (px, py) in [(0.0, 0.5), (0.12, 0.36), (0.24, 0.5), (0.38, 0.3), (0.52, 0.48), (0.7, 0.34), (0.84, 0.5), (1.0, 0.4)] {
            range.addLine(to: CGPoint(x: g.minX + px * g.width, y: g.minY + py * g.height))
        }
        range.addLine(to: CGPoint(x: g.maxX, y: g.maxY))
        range.closeSubpath()
        c.fill(range, with: solid(tone(PreviewRGB(0.68, 0.76, 0.9)).mix(haze, 0.45)))
        // Near peaks: a lit face and a shaded one, split by a broken ridge.
        for (apexX, apexY, leftX, rightX) in [(0.26, 0.26, -0.1, 0.56), (0.7, 0.16, 0.36, 1.1)] {
            let apex = CGPoint(x: g.minX + apexX * g.width, y: g.minY + apexY * g.height)
            let left = CGPoint(x: g.minX + leftX * g.width, y: g.maxY), right = CGPoint(x: g.minX + rightX * g.width, y: g.maxY)
            let fall = g.maxY - apex.y
            let spine = [apex, CGPoint(x: apex.x + 2.4, y: apex.y + fall * 0.3), CGPoint(x: apex.x - 0.6, y: apex.y + fall * 0.52),
                         CGPoint(x: apex.x + 3.4, y: apex.y + fall * 0.76), CGPoint(x: apex.x + 1.4, y: g.maxY)]
            c.fill(poly(spine + [left]), with: vertical([tone(.white), tone(PreviewRGB(0.8, 0.87, 0.97))], apex.y, g.maxY))
            c.fill(poly(spine + [right]), with: vertical([tone(PreviewRGB(0.7, 0.79, 0.94)), tone(PreviewRGB(0.52, 0.62, 0.82))], apex.y, g.maxY))
        }
        let foothills = ridge(g, height: 16, roll: 3.5, wave: 8, phase: 0.6)
        c.fill(foothills, with: vertical([tone(.white), tone(PreviewRGB(0.43, 0.59, 0.88))], g.maxY - 20, g.maxY))
        // Snowed-in pines along a drift.
        let pine = tone(PreviewRGB(0.16, 0.34, 0.3)).mix(p.green, 0.12)
        for index in 0..<8 {
            let tx = g.minX + (Double(index) + 0.3 + hash(index, 31) * 0.5) * g.width / 8
            let height = 8 + hash(index, 32) * 6
            fir(&c, x: tx, base: g.maxY - 3, height: height, color: pine)
            c.fill(poly([CGPoint(x: tx, y: g.maxY - 3 - height), CGPoint(x: tx + height * 0.11, y: g.maxY - 3 - height * 0.72),
                         CGPoint(x: tx - height * 0.11, y: g.maxY - 3 - height * 0.72)]), with: solid(tone(.white)))
        }
        c.fill(ridge(g, height: 3.4, roll: 1.4, wave: 7, phase: 1), with: vertical([tone(.white), tone(PreviewRGB(0.82, 0.88, 0.97))], g.maxY - 6, g.maxY))
        // Snowfall: fine flakes far off, fat ones near the glass.
        for index in 0..<26 where !reduceMotion || index < 14 {
            let close = index % 3 == 0
            let fall = reduceMotion ? hash(index, 33) : fract(time * (close ? 0.12 : 0.07) * (0.8 + hash(index, 34) * 0.5) + hash(index, 33))
            let sx = g.minX + fract(hash(index, 35) + sin(time * 0.6 + Double(index)) * 0.03) * g.width
            c.fill(circle(CGPoint(x: sx, y: g.minY + fall * g.height), close ? 1 : 0.55), with: .color(.white.opacity(close ? 0.95 : 0.7)))
        }
    }

    private func drawForest(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB) {
        let dark = darkOutside
        let near = (dark ? PreviewRGB(0.04, 0.1, 0.08) : PreviewRGB(0.16, 0.4, 0.26)).mix(p.green, 0.2)
        // Tree lines stepping back into the mist.
        for (height, tooth, blend, salt) in [(22.0, 5.0, 0.66, 41), (15.0, 6.5, 0.38, 42)] {
            var line = Path()
            line.move(to: CGPoint(x: g.minX - 4, y: g.maxY))
            var x = g.minX - 4, index = 0
            while x < g.maxX + tooth {
                line.addLine(to: CGPoint(x: x, y: g.maxY - height + 3))
                line.addLine(to: CGPoint(x: x + tooth / 2, y: g.maxY - height - 3 - hash(index, salt) * 7))
                x += tooth
                index += 1
            }
            line.addLine(to: CGPoint(x: x, y: g.maxY))
            line.closeSubpath()
            c.fill(line, with: solid(near.mix(haze, blend)))
            c.fill(Path(g), with: verticalFade(dark ? haze : .white, [0, dark ? 0.2 : 0.3, 0], g.maxY - height - 2, g.maxY - height + 12))
        }
        if !dark {
            // Sun slanting through.
            for (offset, breadth) in [(10.0, 9.0), (30.0, 5.0), (46.0, 11.0)] {
                c.fill(poly([CGPoint(x: g.minX + offset, y: g.minY), CGPoint(x: g.minX + offset + breadth, y: g.minY),
                             CGPoint(x: g.minX + offset + breadth + 30, y: g.maxY), CGPoint(x: g.minX + offset + 30, y: g.maxY)]),
                       with: verticalFade(PreviewRGB(1, 0.97, 0.82), [0.2, 0.03], g.minY, g.maxY))
            }
        }
        c.fill(ridge(g, height: 4, roll: 1.6, wave: 4, phase: 2), with: solid(near.mix(.black, 0.2)))
        for i in 0...Int(g.width / 16) {
            let tx = 6 + Double(i) * 16 + hash(i, 3) * 3
            fir(&c, x: g.minX + tx, base: g.maxY - 2, height: 22 + hash(i, 8) * 13, color: near)
        }
        if dark {
            // Fireflies.
            for index in 0..<7 {
                let phase = hash(index, 43) * 20
                let fx = g.minX + (hash(index, 44) + (reduceMotion ? 0 : sin(time * 0.3 + phase) * 0.05)) * g.width
                let fy = g.maxY - 6 - hash(index, 45) * 20 + (reduceMotion ? 0 : cos(time * 0.4 + phase) * 1.5)
                let pulse = reduceMotion ? 0.7 : pow(max(0, sin(time * 1.1 + phase)), 3)
                glow(&c, CGPoint(x: fx, y: fy), 2.6, PreviewRGB(0.85, 1, 0.45), 0.8 * pulse)
                c.fill(circle(CGPoint(x: fx, y: fy), 0.45), with: solid(PreviewRGB(0.95, 1, 0.7), pulse))
            }
        }
    }

    private func drawOcean(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB) {
        let dark = darkOutside
        let horizon = g.minY + g.height * 0.56
        let deep = (dark ? PreviewRGB(0.02, 0.05, 0.13) : PreviewRGB(0.08, 0.3, 0.58)).mix(p.blue, 0.12)
        let shallow = (dark ? PreviewRGB(0.07, 0.14, 0.28) : PreviewRGB(0.24, 0.56, 0.8)).mix(p.cyan, 0.15)
        // A headland and its lighthouse, back in the haze.
        let land = (dark ? PreviewRGB(0.07, 0.1, 0.16) : PreviewRGB(0.44, 0.56, 0.52)).mix(haze, 0.35)
        var head = Path()
        head.move(to: CGPoint(x: g.minX, y: horizon))
        head.addLine(to: CGPoint(x: g.minX, y: horizon - 6))
        head.addQuadCurve(to: CGPoint(x: g.minX + 30, y: horizon), control: CGPoint(x: g.minX + 16, y: horizon - 10))
        head.closeSubpath()
        c.fill(head, with: solid(land))
        let lamp = CGPoint(x: g.minX + 9, y: horizon - 14)
        c.fill(poly([CGPoint(x: lamp.x - 1, y: lamp.y), CGPoint(x: lamp.x + 1, y: lamp.y),
                     CGPoint(x: lamp.x + 1.6, y: horizon - 6.5), CGPoint(x: lamp.x - 1.6, y: horizon - 6.5)]),
               with: solid(dark ? PreviewRGB(0.5, 0.52, 0.6) : .white))
        c.fill(Path(CGRect(x: lamp.x - 1.3, y: lamp.y + 2.4, width: 2.6, height: 1.4)), with: solid(p.red.mix(.black, dark ? 0.4 : 0.1)))
        if dark {
            let sweep = reduceMotion ? 0.6 : pow(max(0, sin(time * 0.9)), 6)
            glow(&c, lamp, 9, lampLight, 0.25 + 0.6 * sweep)
            c.fill(circle(lamp, 0.8), with: solid(lampLight.mix(.white, 0.5)))
        }
        c.fill(Path(CGRect(x: g.minX, y: horizon, width: g.width, height: g.maxY - horizon)), with: vertical([shallow, deep], horizon, g.maxY))
        c.fill(Path(CGRect(x: g.minX, y: horizon, width: g.width, height: 5)), with: verticalFade(haze, [0.5, 0], horizon, horizon + 5))
        if !dark {
            // A sail on the horizon.
            let bx = g.minX + fract(0.72 + (reduceMotion ? 0 : time * 0.004)) * (g.width + 16) - 8
            c.fill(poly([CGPoint(x: bx, y: horizon - 6), CGPoint(x: bx + 3, y: horizon - 0.8), CGPoint(x: bx, y: horizon - 0.8)]), with: .color(.white))
            c.fill(poly([CGPoint(x: bx - 0.5, y: horizon - 5), CGPoint(x: bx - 0.5, y: horizon - 0.8), CGPoint(x: bx - 2.4, y: horizon - 0.8)]), with: .color(.white.opacity(0.85)))
            c.fill(Path(CGRect(x: bx - 3, y: horizon - 0.8, width: 6.4, height: 1)), with: solid(PreviewRGB(0.3, 0.2, 0.18)))
        }
        // Light scattered down the swell: under the moon at night, under the sun's glare by day.
        let glitterX = dark ? g.maxX - 14 : g.minX + 20
        let spark = dark ? PreviewRGB(0.9, 0.93, 1) : PreviewRGB(1, 1, 0.94)
        for index in 0..<16 {
            let depth = Double(index) / 15
            let shimmer = reduceMotion ? 0.7 : 0.45 + 0.55 * sin(time * 2.4 + Double(index) * 1.9)
            let width = (2 + depth * 9) * (0.5 + hash(index, 51) * 0.6)
            let gx = glitterX + (hash(index, 52) - 0.5) * (3 + depth * 9)
            c.fill(rounded(CGRect(x: gx - width / 2, y: horizon + 1.4 + depth * (g.maxY - horizon - 8), width: width, height: 0.55 + depth * 0.4), 0.3),
                   with: solid(spark, (dark ? 0.55 : 0.75) * shimmer))
        }
        for line in 0..<5 {
            let ly = horizon + 3.5 + Double(line) * Double(line + 4) * 0.9
            let shift = reduceMotion ? 0 : time * (4 + Double(line) * 2.5)
            let length = 5.0 + Double(line) * 1.6
            var wave = Path()
            var wx = g.minX - length * 2 + shift.truncatingRemainder(dividingBy: length * 2)
            while wx < g.maxX + length {
                wave.move(to: CGPoint(x: wx, y: ly))
                wave.addQuadCurve(to: CGPoint(x: wx + length, y: ly), control: CGPoint(x: wx + length / 2, y: ly - 1.3 - Double(line) * 0.2))
                wx += length * 2
            }
            c.stroke(wave, with: .color(.white.opacity(0.2 + Double(line) * 0.05)), style: StrokeStyle(lineWidth: 0.5 + Double(line) * 0.08, lineCap: .round))
        }
        // The beach, and the wash sliding up and back.
        let sand = dark ? PreviewRGB(0.2, 0.19, 0.24) : PreviewRGB(0.95, 0.86, 0.66)
        let wash = reduceMotion ? 0.5 : (sin(time * 0.8) + 1) / 2
        var shore = Path()
        shore.move(to: CGPoint(x: g.minX, y: g.maxY))
        shore.addLine(to: CGPoint(x: g.minX, y: g.maxY - 3))
        shore.addQuadCurve(to: CGPoint(x: g.maxX, y: g.maxY - 7), control: CGPoint(x: g.midX, y: g.maxY - 2))
        shore.addLine(to: CGPoint(x: g.maxX, y: g.maxY))
        shore.closeSubpath()
        var foam = Path()
        foam.move(to: CGPoint(x: g.minX, y: g.maxY - 3.6 - wash * 1.6))
        foam.addQuadCurve(to: CGPoint(x: g.maxX, y: g.maxY - 7.6 - wash * 1.6), control: CGPoint(x: g.midX, y: g.maxY - 2.6 - wash * 1.6))
        c.stroke(foam, with: .color(.white.opacity(dark ? 0.4 : 0.85)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        c.fill(shore, with: solid(sand))
    }

    private func drawDesert(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB, sky: PreviewRGB) {
        let dark = darkOutside
        if room.feature == .eclipse {
            drawEclipse(&c, g, sky: sky)
        } else if !dark {
            // A low sun behind thin cloud.
            let sun = CGPoint(x: g.midX + 14, y: g.minY + g.height * 0.3)
            c.fill(circle(sun, 26), with: .radialGradient(Gradient(colors: [PreviewRGB(1, 0.9, 0.6).color(0.75), PreviewRGB(1, 0.9, 0.6).color(0)]),
                                                          center: sun, startRadius: 6, endRadius: 26))
            c.fill(circle(sun, 9), with: vertical([PreviewRGB(1, 0.93, 0.62), PreviewRGB(1, 0.66, 0.3).mix(p.yellow, 0.2)], sun.y - 9, sun.y + 9))
            for (dy, inset, alpha) in [(-1.5, 2.0, 0.55), (3.4, -3.0, 0.4)] {
                c.fill(rounded(CGRect(x: sun.x - 13 + inset, y: sun.y + dy, width: 26, height: 1.3), 0.65), with: solid(sky.mix(haze, 0.3), alpha))
            }
        }
        let sand = (dark ? PreviewRGB(0.32, 0.2, 0.26) : PreviewRGB(0.9, 0.62, 0.36)).mix(p.yellow, 0.15)
        // Mesas on the horizon.
        var mesas = Path()
        for (x0, x1, top) in [(0.02, 0.3, 17.0), (0.36, 0.44, 21.0), (0.82, 1.02, 15.0)] {
            let a = g.minX + x0 * g.width, b = g.minX + x1 * g.width
            mesas.addPath(poly([CGPoint(x: a - 3, y: g.maxY), CGPoint(x: a, y: g.maxY - top), CGPoint(x: b, y: g.maxY - top), CGPoint(x: b + 3, y: g.maxY)]))
        }
        c.fill(mesas, with: solid(sand.mix(.black, 0.3).mix(haze, 0.45)))
        // Dunes, each with a crest catching the light.
        for (height, lean, shade) in [(12.0, 0.36, 0.0), (7.0, 0.7, 0.14)] {
            let crest = CGPoint(x: g.minX + lean * g.width, y: g.maxY - height)
            var lit = Path()
            lit.move(to: CGPoint(x: g.minX - 2, y: g.maxY))
            lit.addLine(to: CGPoint(x: g.minX - 2, y: g.maxY - height * 0.45))
            lit.addQuadCurve(to: crest, control: CGPoint(x: crest.x - 18, y: crest.y + 1))
            lit.addQuadCurve(to: CGPoint(x: crest.x + 12, y: g.maxY), control: CGPoint(x: crest.x + 3, y: crest.y + 7))
            lit.closeSubpath()
            var lee = Path()
            lee.move(to: crest)
            lee.addQuadCurve(to: CGPoint(x: g.maxX + 2, y: g.maxY - height * 0.75), control: CGPoint(x: crest.x + 24, y: crest.y + 6))
            lee.addLine(to: CGPoint(x: g.maxX + 2, y: g.maxY))
            lee.addLine(to: CGPoint(x: crest.x + 12, y: g.maxY))
            lee.addQuadCurve(to: crest, control: CGPoint(x: crest.x + 3, y: crest.y + 7))
            c.fill(lee, with: solid(sand.mix(.black, 0.2 + shade)))
            c.fill(lit, with: vertical([sand.mix(.white, dark ? 0.06 : 0.2).mix(.black, shade), sand.mix(.black, shade)], crest.y, g.maxY))
        }
        if room.feature == .oasis { return drawOasis(&c, g) }
        // A saguaro.
        let cactus = (dark ? PreviewRGB(0.08, 0.14, 0.14) : PreviewRGB(0.22, 0.4, 0.3)).mix(p.green, 0.15)
        let cx = g.maxX - 13, base = g.maxY - 3
        var arms = Path()
        arms.move(to: CGPoint(x: cx - 4.2, y: base - 12))
        arms.addLine(to: CGPoint(x: cx - 4.2, y: base - 8))
        arms.addLine(to: CGPoint(x: cx, y: base - 8))
        arms.move(to: CGPoint(x: cx + 4, y: base - 15))
        arms.addLine(to: CGPoint(x: cx + 4, y: base - 11))
        arms.addLine(to: CGPoint(x: cx, y: base - 11))
        c.stroke(arms, with: solid(cactus), style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
        c.fill(rounded(CGRect(x: cx - 1.5, y: base - 19, width: 3, height: 20), 1.5), with: horizontal([cactus.mix(.white, dark ? 0.05 : 0.2), cactus], cx - 1.5, cx + 1.5))
    }

    private func drawNebula(_ c: inout GraphicsContext, _ g: CGRect) {
        var lit = c
        lit.blendMode = .plusLighter
        softEllipse(&lit, CGRect(x: g.minX - 6, y: g.minY + 2, width: 62, height: 38), p.magenta, 0.26)
        softEllipse(&lit, CGRect(x: g.midX - 4, y: g.midY - 4, width: 58, height: 34), p.blue, 0.24)
    }

    private func drawSpace(_ c: inout GraphicsContext, _ g: CGRect) {
        switch room.feature {
        case .aurora: break
        case .spiral: drawGalaxy(&c, g)
        case .stargazing: drawConstellations(&c, g)
        case .orbit: drawOrbiter(&c, g)
        default: drawRingedPlanet(&c, g)
        }
        if [.standard, .stargazing, .aurora].contains(room.feature) { drawAurora(&c, g) }
        drawSpaceHorizon(&c, g)
    }

    private func drawRingedPlanet(_ c: inout GraphicsContext, _ g: CGRect) {
        // A ringed planet: the ring's far half, the globe, then the near half.
        let planet = CGPoint(x: g.minX + g.width * 0.7, y: g.minY + g.height * 0.36)
        let ringColor = p.yellow.mix(.white, 0.4)
        var tilted = c
        tilted.translateBy(x: planet.x, y: planet.y)
        tilted.rotate(by: .degrees(-14))
        let ring = CGRect(x: -17, y: -4, width: 34, height: 8)
        var far = tilted
        far.clip(to: Path(CGRect(x: -20, y: -8, width: 40, height: 8)))
        far.stroke(Path(ellipseIn: ring), with: solid(ringColor, 0.55), lineWidth: 1.6)
        var globe = tilted
        globe.clip(to: circle(.zero, 9.5))
        globe.fill(circle(.zero, 9.5), with: .linearGradient(
            Gradient(colors: [p.magenta.mix(.white, 0.35).color(), p.magenta.mix(p.blue, 0.5).color(), p.blue.mix(.black, 0.45).color()]),
            startPoint: CGPoint(x: -7, y: -7), endPoint: CGPoint(x: 7, y: 8)))
        for (by, height, alpha) in [(-4.5, 1.6, 0.16), (0.5, 2.4, 0.12), (4.6, 1.2, 0.14)] {
            globe.fill(Path(ellipseIn: CGRect(x: -12, y: by, width: 24, height: height)), with: .color(.white.opacity(alpha)))
        }
        globe.fill(circle(CGPoint(x: 5.5, y: 4), 11), with: .radialGradient(
            Gradient(colors: [.black.opacity(0), .black.opacity(0.55)]), center: CGPoint(x: -4, y: -4), startRadius: 6, endRadius: 15))
        var near = tilted
        near.clip(to: Path(CGRect(x: -20, y: 0, width: 40, height: 8)))
        near.stroke(Path(ellipseIn: ring), with: solid(ringColor, 0.9), lineWidth: 1.6)
        near.stroke(Path(ellipseIn: ring.insetBy(dx: 2.6, dy: 0.9)), with: solid(ringColor.mix(p.red, 0.3), 0.5), lineWidth: 0.6)
        let moon = CGPoint(x: g.minX + 15, y: g.minY + 15)
        c.fill(circle(moon, 2.3), with: .linearGradient(Gradient(colors: [PreviewRGB(0.9, 0.9, 0.95).color(), PreviewRGB(0.3, 0.32, 0.42).color()]),
                                                        startPoint: CGPoint(x: moon.x - 2, y: moon.y - 2), endPoint: CGPoint(x: moon.x + 2, y: moon.y + 2)))
    }

    private func drawAurora(_ c: inout GraphicsContext, _ g: CGRect) {
        // Aurora in two curtains, soft-edged by stacking strokes.
        let sway = reduceMotion ? 0 : sin(time * 0.5) * 4
        for (lift, color, strength) in [(0.0, p.green, 1.0), (9.0, p.cyan.mix(p.magenta, 0.35), 0.6)] {
            var ribbon = Path()
            ribbon.move(to: CGPoint(x: g.minX - 2, y: g.minY + 36 + lift + sway))
            ribbon.addCurve(to: CGPoint(x: g.maxX + 2, y: g.minY + 30 + lift - sway), control1: CGPoint(x: g.minX + 25, y: g.minY + 18 + lift),
                            control2: CGPoint(x: g.maxX - 30, y: g.minY + 50 + lift))
            for (width, alpha) in [(9.0, 0.12), (5.5, 0.2), (2.4, 0.34)] {
                c.stroke(ribbon, with: .linearGradient(
                    Gradient(colors: [color.color(0), color.mix(.white, 0.25).color(alpha * strength), color.color(alpha * strength * 0.6), color.color(0)]),
                    startPoint: CGPoint(x: g.minX, y: 0), endPoint: CGPoint(x: g.maxX, y: 0)), lineWidth: width)
            }
        }
    }

    private func drawSpaceHorizon(_ c: inout GraphicsContext, _ g: CGRect) {
        if !reduceMotion {
            // Now and then, a shooting star.
            let flight = fract(time / 9) / 0.09
            if flight < 1 {
                let head = CGPoint(x: g.minX + 8 + 46 * flight, y: g.minY + 6 + 15 * flight)
                var streak = Path()
                streak.move(to: head)
                streak.addLine(to: CGPoint(x: head.x - 11, y: head.y - 3.6))
                c.stroke(streak, with: .linearGradient(Gradient(colors: [.white.opacity(0.9 * sin(flight * .pi)), .white.opacity(0)]),
                                                       startPoint: head, endPoint: CGPoint(x: head.x - 11, y: head.y - 3.6)),
                         style: StrokeStyle(lineWidth: 0.8, lineCap: .round))
            }
        }
        // A dead-quiet horizon, rim-lit.
        let surface = ridge(g, height: 5.5, roll: 2.6, wave: 5, phase: 0.8)
        c.fill(surface, with: solid(PreviewRGB(0.05, 0.05, 0.1)))
        c.stroke(surface, with: solid(p.cyan.mix(.white, 0.4), 0.35), lineWidth: 0.5)
    }

    private func drawRain(_ c: inout GraphicsContext, _ g: CGRect, haze: PreviewRGB) {
        let dark = darkOutside
        let cloudColor = dark ? PreviewRGB(0.03, 0.04, 0.07) : PreviewRGB(0.36, 0.4, 0.47)
        for (cx, cy, width) in [(0.2, 0.06, 56.0), (0.62, 0.02, 64.0), (0.95, 0.12, 48.0)] {
            softEllipse(&c, CGRect(x: g.minX + cx * g.width - width / 2, y: g.minY + cy * g.height - 10, width: width, height: 24), cloudColor, 0.75, core: 0.5)
        }
        let hill = dark ? PreviewRGB(0.05, 0.07, 0.09) : PreviewRGB(0.34, 0.42, 0.4)
        c.fill(ridge(g, height: 15, roll: 3, wave: 5, phase: 1.2), with: solid(hill.mix(haze, 0.6)))
        c.fill(ridge(g, height: 8, roll: 3, wave: 3.6, phase: 3.6), with: solid(hill.mix(haze, 0.2)))
        // Somebody is home across the valley.
        let home = CGPoint(x: g.minX + 56, y: g.maxY - 9)
        c.fill(Path(CGRect(x: home.x - 4, y: home.y - 4, width: 8, height: 5)), with: solid(hill.mix(.black, 0.35)))
        c.fill(poly([CGPoint(x: home.x - 5, y: home.y - 3.8), CGPoint(x: home.x, y: home.y - 7.8), CGPoint(x: home.x + 5, y: home.y - 3.8)]), with: solid(hill.mix(.black, 0.5)))
        c.fill(Path(CGRect(x: home.x - 2.6, y: home.y - 2.6, width: 1.8, height: 1.8)), with: solid(lampLight))
        c.fill(Path(CGRect(x: home.x + 0.9, y: home.y - 2.6, width: 1.8, height: 1.8)), with: solid(lampLight))
        glow(&c, CGPoint(x: home.x, y: home.y - 2), 8, lampLight, dark ? 0.4 : 0.2)
        c.fill(ridge(g, height: 3, roll: 1.5, wave: 4.4, phase: 5), with: solid(hill.mix(.black, 0.25)))

        // A string of amber lights receding down the valley.
        for i in 0..<11 {
            let t = hash(i, 82)
            let point = pt(g.minX + 48 * t, g.maxY - 6 - 6 * sin(t * 4) - 3 * hash(i, 83))
            c.fill(circle(point, 0.55), with: solid(lampLight))
            glow(&c, point, 3.2, lampLight, 0.28)
        }
        drawRainOnGlass(&c, g)
    }

    func drawRainOnGlass(_ c: inout GraphicsContext, _ g: CGRect) {
        let dark = darkOutside
        // Rain in two depths.
        var fine = Path(), heavy = Path()
        for index in 0..<40 {
            let close = index % 3 == 0
            let speed = close ? 1.9 : 1.3
            let fall = reduceMotion ? hash(index, 61) : fract(time * speed + hash(index, 61))
            let dx = g.minX + hash(index, 62) * (g.width + 12)
            let dy = g.minY + fall * (g.height + 12) - 10
            let length = close ? 7.0 : 4.0
            if close {
                heavy.move(to: CGPoint(x: dx, y: dy))
                heavy.addLine(to: CGPoint(x: dx - length * 0.28, y: dy + length))
            } else {
                fine.move(to: CGPoint(x: dx, y: dy))
                fine.addLine(to: CGPoint(x: dx - length * 0.28, y: dy + length))
            }
        }
        let streak = PreviewRGB(0.78, 0.87, 1)
        c.stroke(fine, with: solid(streak, 0.38), lineWidth: 0.45)
        c.stroke(heavy, with: solid(streak, 0.62), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
        // Drops beading on the glass and running down it.
        var beads = Path(), trails = Path()
        for index in 0..<16 {
            beads.addPath(circle(CGPoint(x: g.minX + hash(index, 63) * g.width, y: g.minY + hash(index, 64) * g.height), 0.4 + hash(index, 65) * 0.4))
        }
        for index in 0..<7 {
            let run = reduceMotion ? hash(index, 66) : fract(time * (0.04 + hash(index, 67) * 0.05) + hash(index, 66))
            let slide = run * run
            let dx = g.minX + (Double(index) + 0.5 + (hash(index, 68) - 0.5) * 0.6) * g.width / 7 + sin(slide * 9 + Double(index)) * 0.6
            let dy = g.minY + slide * (g.height + 4)
            trails.move(to: CGPoint(x: dx, y: dy - 9 * run))
            trails.addLine(to: CGPoint(x: dx, y: dy))
            beads.addEllipse(in: CGRect(x: dx - 0.8, y: dy - 1, width: 1.6, height: 2.2))
        }
        c.stroke(trails, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
        c.fill(beads, with: .color(.white.opacity(dark ? 0.3 : 0.45)))
        c.fill(Path(g), with: verticalFade(.white, [0, dark ? 0.06 : 0.16], g.maxY - 18, g.maxY))
    }

    // MARK: Sky pieces

    func drawStars(_ c: inout GraphicsContext, _ g: CGRect, count: Int) {
        var glints = Path()
        for index in 0..<count {
            let star = CGPoint(x: g.minX + hash(index, 21) * g.width, y: g.minY + hash(index, 22) * g.height * 0.74)
            let twinkle = reduceMotion ? 0.8 : 0.45 + 0.55 * sin(time * (1.2 + hash(index, 23) * 2.6) + Double(index))
            c.fill(circle(star, 0.3 + hash(index, 24) * 0.45), with: .color(.white.opacity(0.9 * twinkle)))
            if index % 8 == 0 {
                glints.move(to: CGPoint(x: star.x - 1.6, y: star.y))
                glints.addLine(to: CGPoint(x: star.x + 1.6, y: star.y))
                glints.move(to: CGPoint(x: star.x, y: star.y - 1.6))
                glints.addLine(to: CGPoint(x: star.x, y: star.y + 1.6))
            }
        }
        c.stroke(glints, with: .color(.white.opacity(0.4)), lineWidth: 0.3)
    }

    private func drawMoon(_ c: inout GraphicsContext, _ at: CGPoint) {
        glow(&c, at, 18, PreviewRGB(0.8, 0.86, 1), 0.34)
        c.fill(circle(at, 5.2), with: .radialGradient(
            Gradient(colors: [PreviewRGB(1, 0.99, 0.93).color(), PreviewRGB(0.88, 0.88, 0.83).color()]),
            center: CGPoint(x: at.x - 1.5, y: at.y - 1.5), startRadius: 0, endRadius: 7))
        for (dx, dy, radius) in [(-1.6, -1.2, 1.2), (1.5, 0.8, 0.9), (-0.4, 2.3, 0.7), (2.1, -2.0, 0.5)] {
            c.fill(circle(CGPoint(x: at.x + dx, y: at.y + dy), radius), with: solid(PreviewRGB(0.66, 0.68, 0.72), 0.35))
        }
    }

    private func cloud(_ c: inout GraphicsContext, _ center: CGPoint, _ scale: Double, shade: PreviewRGB) {
        let s = 7 * scale
        var puffs = Path()
        puffs.addRoundedRect(in: CGRect(x: center.x - s * 1.7, y: center.y - s * 0.1, width: s * 3.4, height: s * 0.95), cornerSize: CGSize(width: s * 0.47, height: s * 0.47))
        puffs.addEllipse(in: CGRect(x: center.x - s * 1.05, y: center.y - s * 0.8, width: s * 1.4, height: s * 1.4))
        puffs.addEllipse(in: CGRect(x: center.x - s * 0.2, y: center.y - s * 1.2, width: s * 1.65, height: s * 1.65))
        puffs.addEllipse(in: CGRect(x: center.x + s * 0.75, y: center.y - s * 0.5, width: s * 1.0, height: s * 1.0))
        c.fill(puffs, with: vertical([.white, .white, shade], center.y - s * 1.2, center.y + s * 0.95))
    }

    /// A rolling skyline across the glass, `height` above its foot with `roll` of swell.
    func ridge(_ g: CGRect, height: Double, roll: Double, wave: Double, phase: Double) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: g.minX - 2, y: g.maxY))
        var x = g.minX - 2
        while x <= g.maxX + 3 {
            let t = (x - g.minX) / g.width
            path.addLine(to: CGPoint(x: x, y: g.maxY - height - roll * (sin(t * wave + phase) * 0.6 + sin(t * wave * 2.3 + phase * 1.7) * 0.4)))
            x += 2.5
        }
        path.addLine(to: CGPoint(x: g.maxX + 3, y: g.maxY))
        path.closeSubpath()
        return path
    }

    /// A fir in three tiers on a short trunk.
    func fir(_ c: inout GraphicsContext, x: Double, base: Double, height: Double, color: PreviewRGB) {
        c.fill(Path(CGRect(x: x - height * 0.03, y: base - height * 0.2, width: height * 0.06, height: height * 0.2)), with: solid(color.mix(.black, 0.4)))
        var tiers = Path()
        for (foot, tip, half) in [(0.12, 0.6, 0.27), (0.36, 0.82, 0.21), (0.6, 1.0, 0.14)] {
            tiers.addPath(poly([CGPoint(x: x, y: base - height * tip), CGPoint(x: x + height * half, y: base - height * foot),
                                CGPoint(x: x - height * half, y: base - height * foot)]))
        }
        c.fill(tiers, with: horizontal([color.mix(.white, 0.08), color.mix(.black, 0.18)], x - height * 0.27, x + height * 0.27))
    }
}
