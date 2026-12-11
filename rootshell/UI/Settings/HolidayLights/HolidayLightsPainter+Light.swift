//
//  HolidayLightsPainter+Light.swift
//  rootshell
//
//  The light string’s illumination: light pooling on the surface
//  behind with the shadows bulbs throw across it, the glass alight, lit
//  neighbors catching in dark glass, and the glare over everything.
//

import SwiftUI

nonisolated extension HolidayLightsPainter {
    /// Filaments, reflections and glare over the physical strand.
    func drawLit(_ context: inout GraphicsContext, size: CGSize, glow: [Double]) {
        let unit = size.width / HolidayLightString.side
        context.scaleBy(x: unit, y: unit)
        for index in frames.indices {
            drawLitGlass(context, index, glow)
        }
        drawBloom(context, glow)
    }

    static let poolRadius = 50.0

    /// The surface under one bulb at full power. The shadow and refraction
    /// pattern are fixed, so only this layer's opacity needs to animate.
    func drawPool(_ context: inout GraphicsContext, index: Int) {
        let frame = frames[index]
        let reach = Self.poolRadius
        let color = string.bulbs[index].hue.lit
        let strength = onLight ? 0.42 : 0.74
        context.translateBy(x: reach - frame.center.x, y: reach - frame.center.y)
        let disc = Path(ellipseIn: CGRect(x: frame.center.x - reach, y: frame.center.y - reach,
                                         width: reach * 2, height: reach * 2))

        // Falloff of a small lamp a little above a flat surface.
        func falloff(_ r: Double) -> Double { pow(1 + (r / 19) * (r / 19), -1.5) }
        let floor = falloff(reach)
        let stops = (0...12).map { step in
            let t = Double(step) / 12
            let intensity = (falloff(t * reach) - floor) / (1 - floor)
            return Gradient.Stop(color: color.color(strength * intensity), location: t)
        }
        context.fill(disc, with: .radialGradient(Gradient(stops: stops), center: frame.center, startRadius: 0, endRadius: reach))
        context.blendMode = .destinationOut
        context.fill(disc, with: .conicGradient(frame.rays, center: frame.center))
        context.addFilter(.blur(radius: 2.6))
        context.drawLayer { shade in
            shade.fill(frame.socket, with: .color(.black.opacity(0.75)))
            for cut in frame.cuts {
                shade.fill(cut.wedge, with: cut.shading)
                shade.stroke(cut.wedge, with: cut.shading, style: StrokeStyle(lineWidth: 6, lineJoin: .round))
            }
        }
    }

    private func drawLitGlass(_ context: GraphicsContext, _ index: Int, _ glow: [Double]) {
        let frame = frames[index]
        let level = glow[index]
        let color = string.bulbs[index].hue.lit
        let reflected = Gradient(colors: [color.mix(.white, 0.20).color(0.56 * level), color.color(0)])
        context.stroke(frame.wireRim, with: .radialGradient(reflected, center: frame.center, startRadius: 14, endRadius: 26),
                       style: StrokeStyle(lineWidth: 0.85, lineCap: .round, lineJoin: .round))
        var local = context
        local.concatenate(frame.transform)
        var inside = local
        inside.clip(to: shapes.glass)
        drawFilament(local, inside, string.bulbs[index].hue, level)

        // The diffuse spill is strongest on dim glass. The sharper surface
        // reflection keeps the neighbor's color even over a hot filament.
        var socket = local
        socket.clip(to: shapes.socketMask)
        socket.blendMode = .plusLighter
        for kiss in frame.kisses {
            let incoming = glow[kiss.from]
            let tint = string.bulbs[kiss.from].hue.lit
            var glass = inside
            glass.blendMode = .plusLighter
            glass.opacity = 0.8 * incoming * (1 - 0.55 * level)
            glass.fill(shapes.glass, with: kiss.spill)
            let highlight = tint.mix(.white, 0.32).color(incoming * (1 - 0.5 * level))
            inside.fill(kiss.glint, with: .color(highlight))
            socket.opacity = 0.28 * incoming
            socket.fill(shapes.socketMask, with: kiss.socket)
        }
    }

    /// The lamp alight: light filling the glass, the coil, and spill on its socket.
    private func drawFilament(_ local: GraphicsContext, _ inside: GraphicsContext, _ hue: HolidayBulbHue, _ level: Double) {
        // The socket's mouth and the brass catch the lamp's own light.
        var mouth = local
        mouth.clip(to: shapes.socketMask)
        mouth.blendMode = .plusLighter
        let throat = CGPoint(x: 0, y: Self.glassBase + 1.5)
        mouth.fill(shapes.socketMask, with: .radialGradient(Gradient(colors: [hue.lit.mix(.white, 0.25).color(0.5 * level), hue.lit.color(0)]),
                                                            center: throat, startRadius: 0, endRadius: 6.5))

        // A dim filament runs deeper and warmer; a hot one bleaches the middle.
        let deep = hue.lit.mix(.black, 0.3 * (1 - level))
        let stops = [Gradient.Stop(color: deep.mix(.white, 0.86 * level).color(), location: 0),
                     Gradient.Stop(color: deep.mix(.white, 0.5 * level).color(), location: 0.18),
                     Gradient.Stop(color: deep.mix(.white, 0.14 * level).color(), location: 0.42),
                     Gradient.Stop(color: deep.color(), location: 0.7),
                     Gradient.Stop(color: deep.mix(.black, 0.26).color(), location: 1)]
        var body = inside
        body.opacity = min(1, level * 1.2)
        // Stretch the falloff down the length of the bulb.
        let stretch = 1.55
        body.scaleBy(x: 1, y: stretch)
        let middle = CGPoint(x: 0, y: Self.filamentY / stretch)
        body.fill(Path(CGRect(x: -10, y: -2, width: 20, height: 26)),
                  with: .radialGradient(Gradient(stops: stops), center: middle, startRadius: 0, endRadius: Self.glassRadius * 1.5))

        // The support wires silhouette against the inner glow.
        inside.stroke(shapes.leads, with: .color(.black.opacity(0.52 - 0.32 * level)), lineWidth: 0.42)
        let core = CGPoint(x: 0, y: Self.filamentY)
        let heat = min(1, level.squareRoot() * 1.3)
        let aureole = Gradient(colors: [PreviewRGB(1, 0.83, 0.50).color(0.86 * heat), hue.lit.color(0)])
        inside.fill(shapes.glass, with: .radialGradient(aureole, center: core, startRadius: 0, endRadius: 3.8 + 1.8 * level))

        // The coil shows first, a dull orange, well before the glass fills with light.
        let ember = PreviewRGB(1, 0.62, 0.3).mix(.white, level)
        inside.stroke(shapes.coil, with: .color(ember.color(heat * 0.42)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        inside.stroke(shapes.coil, with: .color(ember.mix(.white, 0.65).color(heat)), style: StrokeStyle(lineWidth: 0.55, lineJoin: .round))
    }

    /// Glare around each lit bulb, over everything.
    private func drawBloom(_ context: GraphicsContext, _ glow: [Double]) {
        for index in frames.indices {
            let frame = frames[index]
            let level = glow[index]
            let color = string.bulbs[index].hue.lit
            var local = context
            local.concatenate(frame.transform)
            local.blendMode = .plusLighter
            // Longer down the bulb than across it.
            local.scaleBy(x: 1, y: 1.3)
            let middle = CGPoint(x: 0, y: (Self.glassMiddle + 1.5) / 1.3)
            let radius = 15 + 9 * level
            let strength = level * (onLight ? 0.50 : 0.60)
            let stops = [Gradient.Stop(color: color.mix(.white, 0.2).color(strength), location: 0),
                         Gradient.Stop(color: color.color(strength * 0.42), location: 0.25),
                         Gradient.Stop(color: color.color(strength * 0.11), location: 0.55),
                         Gradient.Stop(color: color.color(0), location: 1)]
            local.fill(Path(ellipseIn: CGRect(x: -radius, y: middle.y - radius, width: radius * 2, height: radius * 2)),
                       with: .radialGradient(Gradient(stops: stops), center: middle, startRadius: 0, endRadius: radius))

            // Only a passing crest catches the glass in a four-point glint.
            let flare = (level - 0.82) / 0.18
            guard flare > 0 else { continue }
            let reach = (9 + 5 * string.bulbs[index].seed) * flare.squareRoot()
            var star = context
            star.translateBy(x: frame.filament.x, y: frame.filament.y)
            star.scaleBy(x: reach * 0.78, y: reach)
            star.fill(Self.glint, with: .color(.white.opacity(0.36 * flare)))
        }
    }

    private static let glint = Path { path in
        path.move(to: CGPoint(x: 0, y: -1))
        path.addCurve(to: CGPoint(x: 1, y: 0), control1: .zero, control2: .zero)
        path.addCurve(to: CGPoint(x: 0, y: 1), control1: .zero, control2: .zero)
        path.addCurve(to: CGPoint(x: -1, y: 0), control1: .zero, control2: .zero)
        path.addCurve(to: CGPoint(x: 0, y: -1), control1: .zero, control2: .zero)
    }
}
