//
//  ThemeRoomPainter.swift
//  rootshell
//
//  Paints one theme's room in design units: the lit shell, each furnishing,
//  then the light that falls across all of it. The furnishings are in the
//  ThemeRoomPainter+ files beside this one.
//

import SwiftUI

/// Draws one room. `presence` gives each piece's pop, 0...1+, from the x of its center.
nonisolated struct ThemeRoomPainter {
    let state: ThemeRoomState
    let time: Double
    let reduceMotion: Bool
    let span: ClosedRange<Double>
    /// The top of the room in design units; below 0 when the frame is taller than the design.
    let ceiling: Double
    let presence: (Double) -> Double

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
        piece(&c, x: 248, anchor: CGPoint(x: 248, y: 50)) { drawWindow(&$0) }
        piece(&c, x: 96, anchor: CGPoint(x: 96, y: 45)) { drawArt(&$0) }
        piece(&c, x: 164, anchor: CGPoint(x: 164, y: 0)) { drawPendant(&$0) }
        piece(&c, x: 178, anchor: CGPoint(x: 178, y: 134)) { drawRug(&$0) }
        piece(&c, x: 34, anchor: CGPoint(x: 34, y: 120)) { drawCorner(&$0) }
        piece(&c, x: 180, anchor: CGPoint(x: 180, y: 120)) { drawCenter(&$0) }
        piece(&c, x: 320, anchor: CGPoint(x: 320, y: 122)) { drawSideTable(&$0) }
        piece(&c, x: 270, anchor: CGPoint(x: 270, y: 122)) { drawCompanion(&$0) }
    }

    private func piece(_ c: inout GraphicsContext, x: Double, anchor: CGPoint, _ body: (inout GraphicsContext) -> Void) {
        let amount = presence(x)
        guard amount > 0.01 else { return }
        var layer = c
        if abs(amount - 1) > 0.001 {
            layer.opacity = min(1, amount * 1.6)
            layer.translateBy(x: anchor.x, y: anchor.y)
            layer.scaleBy(x: amount, y: amount)
            layer.translateBy(x: -anchor.x, y: -anchor.y)
        }
        body(&layer)
    }

    // MARK: Light

    /// Lamp light: the theme's yellow, warmed toward white.
    var lampLight: PreviewRGB { p.yellow.mix(PreviewRGB(1, 0.84, 0.58), 0.5).mix(.white, 0.25) }

    /// Warm metal for rods, hooks, and lamp stands.
    var brass: PreviewRGB { PreviewRGB(0.78, 0.63, 0.36).mix(p.yellow, 0.2).mix(.black, night ? 0.3 : 0.05) }

    /// The view outside is dark: any night room, and space at any hour.
    var darkOutside: Bool { night || room.view == .space }

    /// What comes in through the window: sun, sunset, overcast, aurora, or moon.
    var windowLight: PreviewRGB {
        switch (room.view, night) {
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

    /// The window's four panes where their light lands on the floor.
    private var windowLightPanes: Path {
        let glass = ThemeRoomScene.windowGlass
        var path = Path()
        for (u0, u1) in [(glass.minX, glass.midX - 1.2), (glass.midX + 1.2, glass.maxX)] {
            for (d0, d1) in [(0.07, 0.5), (0.54, 0.97)] {
                path.move(to: floorPoint(u0 + Self.lightSkew * d0, d0))
                path.addLine(to: floorPoint(u1 + Self.lightSkew * d0, d0))
                path.addLine(to: floorPoint(u1 + Self.lightSkew * d1, d1))
                path.addLine(to: floorPoint(u0 + Self.lightSkew * d1, d1))
                path.closeSubpath()
            }
        }
        return path
    }

    /// Window light lying on the floor, or on whatever the context is clipped to.
    func fillWindowLight(_ c: inout GraphicsContext, strength: Double = 1) {
        let alpha = (darkOutside ? 0.2 : 0.24) * windowLightStrength * strength
        c.fill(windowLightPanes, with: verticalFade(windowLight, [alpha, alpha * 0.55], floorY, ThemeRoomScene.designHeight))
    }

    /// The pendant's light over everything beneath it, and the dark gathering at the frame's edges.
    func drawLight(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound, width = right - left
        if night {
            // The cone is feathered by nesting; its pool lies on the floor.
            var lit = c
            lit.blendMode = .plusLighter
            let x = 164.0
            for (reach, alpha) in [(52.0, 0.012), (41.0, 0.016), (30.0, 0.02), (19.0, 0.024)] {
                let cone = poly([pt(x - 11, 31), pt(x + 11, 31), pt(x + reach, 120), pt(x - reach, 120)])
                lit.fill(cone, with: verticalFade(lampLight, [alpha * 1.5, alpha, 0], 31, 120))
            }
            softEllipse(&lit, CGRect(x: x - 74, y: 112, width: 148, height: 28), lampLight, 0.1)
        }

        // Vignette.
        let edge = night ? 0.3 : 0.07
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

    // MARK: Shell

    static let wainscotTop = 90.0

    func drawShell(_ c: inout GraphicsContext) {
        drawWall(&c)
        drawFloor(&c)
    }

    private func drawWall(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound, width = right - left
        let top = ceiling - 2
        let wall = CGRect(x: left, y: top, width: width, height: floorY - top)
        c.fill(Path(wall), with: vertical([p.background.mix(p.foreground, 0.035), p.background,
                                           p.background.mix(.black, night ? 0.12 : 0.03)], ceiling, floorY))
        // Tone-on-tone wallpaper: a wide stripe and a pinstripe.
        var stripes = Path(), pins = Path()
        var x = (left / 14).rounded(.down) * 14
        while x < right {
            stripes.addRect(CGRect(x: x, y: ceiling, width: 6, height: Self.wainscotTop - ceiling))
            pins.addRect(CGRect(x: x + 9.8, y: ceiling, width: 0.4, height: Self.wainscotTop - ceiling))
            x += 14
        }
        c.fill(stripes, with: solid(p.foreground, p.isLight ? 0.035 : 0.028))
        c.fill(pins, with: solid(p.foreground, p.isLight ? 0.05 : 0.04))

        // Daylight falls off away from the window; at night the corners sink.
        let dim = night ? 0.28 : 0.085
        let fade = { (x: Double) in min(max((x - left) / width, 0), 1) }
        c.fill(Path(wall), with: .linearGradient(
            Gradient(stops: [.init(color: .black.opacity(dim), location: 0), .init(color: .black.opacity(0), location: fade(188)),
                             .init(color: .black.opacity(0), location: fade(306)), .init(color: .black.opacity(dim * 0.6), location: 1)]),
            startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: right, y: 0)))
        c.fill(Path(CGRect(x: left, y: top, width: width, height: 36)), with: verticalFade(.black, [dim * 0.8, 0], ceiling, ceiling + 34))

        if ceiling < -4 {
            // Crown molding where the raised wall meets the ceiling.
            c.fill(Path(CGRect(x: left, y: top, width: width, height: 7)),
                   with: vertical([p.trim.mix(.black, 0.2), p.trim.mix(.white, 0.1), p.trim.mix(.black, 0.06)], ceiling, ceiling + 5))
            c.fill(Path(CGRect(x: left, y: ceiling + 5, width: width, height: 0.5)), with: .color(.white.opacity(night ? 0.1 : 0.45)))
            c.fill(Path(CGRect(x: left, y: ceiling + 5.5, width: width, height: 7)), with: verticalFade(.black, [0.2, 0], ceiling + 5.5, ceiling + 12.5))
        }
        // Picture rail.
        c.fill(Path(CGRect(x: left, y: 8, width: width, height: 1.6)), with: solid(p.trim))
        c.fill(Path(CGRect(x: left, y: 8, width: width, height: 0.45)), with: .color(.white.opacity(night ? 0.1 : 0.4)))
        c.fill(Path(CGRect(x: left, y: 9.6, width: width, height: 2.5)), with: verticalFade(.black, [night ? 0.2 : 0.1, 0], 9.6, 12.1))

        // Wainscot: recessed panels, shadowed on top and left, lit on the bottom and right.
        let rail = Self.wainscotTop
        let panel = p.isLight ? p.background.mix(.white, 0.5).mix(.black, 0.035) : p.background.mix(p.foreground, 0.07)
        c.fill(Path(CGRect(x: left, y: rail, width: width, height: floorY - rail)),
               with: vertical([panel, panel.mix(.black, night ? 0.18 : 0.05)], rail, floorY))
        var shadowEdges = Path(), lightEdges = Path()
        var px = (left / 34).rounded(.down) * 34 + 3
        while px < right {
            let inset = CGRect(x: px, y: rail + 4.6, width: 28, height: 8.6)
            shadowEdges.move(to: CGPoint(x: inset.minX, y: inset.maxY))
            shadowEdges.addLine(to: CGPoint(x: inset.minX, y: inset.minY))
            shadowEdges.addLine(to: CGPoint(x: inset.maxX, y: inset.minY))
            lightEdges.move(to: CGPoint(x: inset.maxX, y: inset.minY))
            lightEdges.addLine(to: CGPoint(x: inset.maxX, y: inset.maxY))
            lightEdges.addLine(to: CGPoint(x: inset.minX, y: inset.maxY))
            px += 34
        }
        c.stroke(shadowEdges, with: .color(.black.opacity(night ? 0.32 : 0.16)), lineWidth: 0.5)
        c.stroke(lightEdges, with: .color(.white.opacity(night ? 0.07 : 0.7)), lineWidth: 0.5)
        c.fill(Path(CGRect(x: left, y: rail - 0.6, width: width, height: 2.4)),
               with: vertical([p.trim.mix(.white, 0.14), p.trim.mix(.black, 0.06)], rail - 0.6, rail + 1.8))
        c.fill(Path(CGRect(x: left, y: rail + 1.8, width: width, height: 2.6)), with: verticalFade(.black, [night ? 0.26 : 0.13, 0], rail + 1.8, rail + 4.4))

        // Baseboard, with a lit top edge and a shoe along the floor.
        c.fill(Path(CGRect(x: left, y: floorY - 7, width: width, height: 7)),
               with: vertical([p.trim.mix(.white, 0.12), p.trim, p.trim.mix(.black, 0.08)], floorY - 7, floorY))
        c.fill(Path(CGRect(x: left, y: floorY - 7, width: width, height: 0.5)), with: .color(.white.opacity(night ? 0.12 : 0.55)))
        c.fill(Path(CGRect(x: left, y: floorY - 1.7, width: width, height: 1.7)), with: solid(p.trim.mix(.black, 0.14)))
    }

    private func drawFloor(_ c: inout GraphicsContext) {
        let left = span.lowerBound, right = span.upperBound
        let bottom = ThemeRoomScene.designHeight + 2
        let floor = CGRect(x: left, y: floorY, width: right - left, height: bottom - floorY)
        var f = c
        f.clip(to: Path(floor))
        f.fill(Path(floor), with: vertical([p.wood.mix(.black, 0.16), p.wood, p.wood.mix(.white, 0.04)], floorY, bottom))

        // Boards run toward the viewer, each its own tone, with staggered end joints.
        let board = 9.0
        var tones = [Path(), Path(), Path()]
        var seams = Path(), grain = Path()
        var index = Int((left / board).rounded(.down))
        while Double(index) * board < right {
            let u0 = Double(index) * board, u1 = u0 + board
            let tone = Int(hash(index, 1) * 4)
            if tone < 3 {
                tones[tone].addPath(poly([floorPoint(u0, 0), floorPoint(u1, 0), floorPoint(u1, 1.1), floorPoint(u0, 1.1)]))
            }
            seams.move(to: floorPoint(u0, 0))
            seams.addLine(to: floorPoint(u0, 1.1))
            var joint = 0.12 + 0.5 * hash(index, 2)
            while joint < 1 {
                seams.move(to: floorPoint(u0, joint))
                seams.addLine(to: floorPoint(u1, joint))
                joint += 0.42 + 0.3 * hash(index, 3)
            }
            for line in 0..<2 {
                let across = u0 + board * (0.2 + 0.6 * hash(index, 4 + line))
                let start = hash(index, 6 + line) * 0.6
                grain.move(to: floorPoint(across, start))
                grain.addLine(to: floorPoint(across, start + 0.25 + 0.3 * hash(index, 8 + line)))
            }
            index += 1
        }
        f.fill(tones[0], with: .color(.black.opacity(0.085)))
        f.fill(tones[1], with: .color(.black.opacity(0.035)))
        f.fill(tones[2], with: .color(.white.opacity(0.05)))
        f.stroke(grain, with: .color(.black.opacity(0.07)), lineWidth: 0.35)
        f.stroke(seams, with: .color(.black.opacity(0.24)), lineWidth: 0.45)

        // The wall mirrored in the finish, the window's light, then shadow under the baseboard.
        f.fill(Path(floor), with: verticalFade(p.background, [night ? 0.3 : 0.2, 0], floorY, floorY + 15))
        fillWindowLight(&f)
        f.fill(Path(floor), with: verticalFade(.black, [0.34, 0], floorY, floorY + 4.5))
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
        softEllipse(&c, CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), .black, opacity, core: 0.45)
    }

    /// The shadow something flat on the wall casts down and away from the window.
    func wallShadow(_ c: inout GraphicsContext, _ rect: CGRect, radius: Double = 1, opacity: Double = 0.2) {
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
