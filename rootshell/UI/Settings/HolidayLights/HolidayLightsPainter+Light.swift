//
//  HolidayLightsPainter+Light.swift
//  rootshell
//
//  The per-frame half of the light string: light pooling on the surface
//  behind with the shadows bulbs throw across it, the glass alight, lit
//  neighbors catching in dark glass, and the glare over everything.
//

import SwiftUI

nonisolated extension HolidayLightsPainter {
    /// `levels` runs 0 (dark) to 1 (full) for each bulb.
    func drawLit(_ context: inout GraphicsContext, size: CGSize, levels: [Double]) {
        let unit = size.width / HolidayLightString.side
        context.scaleBy(x: unit, y: unit)
        // Filaments are far brighter near full than a linear ramp shows.
        let glow = levels.map { pow(max(0, min(1, $0)), 1.4) }
        drawPools(context, glow)
        let count = frames.count
        for index in frames.indices {
            // Dark bulbs still pick up a lit neighbor.
            let beside = max(glow[(index + 1) % count], glow[(index + count - 1) % count])
            if glow[index] > Self.dark || beside > 0.02 {
                drawLitGlass(context, index, glow)
            }
        }
        drawBloom(context, glow)
    }

    /// Below this a bulb is off and costs nothing.
    private static var dark: Double { 0.012 }

    /// Light landing on the surface behind, less what never reaches it.
    private func drawPools(_ context: GraphicsContext, _ glow: [Double]) {
        let reach = 58.0
        // Falloff of a small lamp a little above a flat surface.
        let height = 20.0
        func falloff(_ r: Double) -> Double { pow(1 + (r / height) * (r / height), -1.5) }
        let floor = falloff(reach)
        let profile = (0...12).map { (falloff(Double($0) / 12 * reach) - floor) / (1 - floor) }

        for index in frames.indices where glow[index] > Self.dark {
            let frame = frames[index]
            let color = string.bulbs[index].hue.lit
            let strength = glow[index] * (onLight ? 0.42 : 0.78)
            let stops = profile.indices.map { Gradient.Stop(color: color.color(strength * profile[$0]), location: Double($0) / 12) }
            let bounds = CGRect(x: frame.center.x - reach, y: frame.center.y - reach, width: reach * 2, height: reach * 2)
            let disc = Path(ellipseIn: bounds)
            var pool = context
            pool.clip(to: Path(bounds))
            pool.blendMode = .plusLighter
            pool.drawLayer { layer in
                layer.fill(disc, with: .radialGradient(Gradient(stops: stops), center: frame.center, startRadius: 0, endRadius: reach))
                layer.blendMode = .destinationOut
                // Clear glass throws its light in soft, uneven rays.
                layer.fill(disc, with: .conicGradient(frame.rays, center: frame.center))
                // One blur for all that sits in shadow: its own socket, behind
                // the lamp, and the ground beyond each neighbor.
                layer.addFilter(.blur(radius: 2.6))
                layer.drawLayer { shade in
                    shade.fill(frame.socket, with: .color(.black.opacity(0.75)))
                    for cut in frame.cuts {
                        shade.fill(cut.wedge, with: cut.shading)
                        shade.stroke(cut.wedge, with: cut.shading, style: StrokeStyle(lineWidth: 6, lineJoin: .round))
                    }
                }
            }
        }
    }

    private func drawLitGlass(_ context: GraphicsContext, _ index: Int, _ glow: [Double]) {
        let frame = frames[index]
        let level = glow[index]
        var local = context
        local.concatenate(frame.transform)
        var inside = local
        inside.clip(to: shapes.glass)
        if level > Self.dark {
            drawFilament(local, inside, string.bulbs[index].hue, level)
        }

        // Lit neighbors show in the glass on the side facing them, and down that side of the socket.
        for kiss in frame.kisses where glow[kiss.from] > 0.02 {
            let tint = string.bulbs[kiss.from].hue.lit
            var glass = inside
            glass.blendMode = .plusLighter
            glass.fill(Path(ellipseIn: CGRect(x: kiss.glass.x - 7, y: kiss.glass.y - 7, width: 14, height: 14)),
                       with: .radialGradient(Gradient(colors: [tint.color(0.8 * glow[kiss.from] * (1 - 0.55 * level)), tint.color(0)]),
                                             center: kiss.glass, startRadius: 0, endRadius: 7))
            var socket = local
            socket.clip(to: shapes.socketMask)
            socket.blendMode = .plusLighter
            socket.fill(shapes.socketMask, with: .radialGradient(Gradient(colors: [tint.color(0.28 * glow[kiss.from]), tint.color(0)]),
                                                                 center: kiss.socket, startRadius: 0, endRadius: 6))
        }
        if level > Self.dark {
            drawHighlights(inside, frame, strength: 0.25 + 0.5 * level)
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

        // The coil shows first, a dull orange, well before the glass fills with light.
        let heat = min(1, level.squareRoot() * 1.3)
        let ember = PreviewRGB(1, 0.62, 0.3).mix(.white, level)
        var halo = inside
        halo.addFilter(.blur(radius: 0.9))
        halo.stroke(shapes.coil, with: .color(ember.color(heat * 0.8)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        inside.stroke(shapes.coil, with: .color(ember.mix(.white, 0.5).color(heat)), style: StrokeStyle(lineWidth: 0.5, lineJoin: .round))
    }

    /// Glare around each lit bulb, over everything.
    private func drawBloom(_ context: GraphicsContext, _ glow: [Double]) {
        for index in frames.indices where glow[index] > Self.dark {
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
            let strength = level * (onLight ? 0.5 : 0.62)
            let stops = [Gradient.Stop(color: color.mix(.white, 0.2).color(strength), location: 0),
                         Gradient.Stop(color: color.color(strength * 0.42), location: 0.25),
                         Gradient.Stop(color: color.color(strength * 0.11), location: 0.55),
                         Gradient.Stop(color: color.color(0), location: 1)]
            local.fill(Path(ellipseIn: CGRect(x: -radius, y: middle.y - radius, width: radius * 2, height: radius * 2)),
                       with: .radialGradient(Gradient(stops: stops), center: middle, startRadius: 0, endRadius: radius))

            // Faint diffraction spikes off the hottest filaments, square to the viewer.
            let flare = (level - 0.7) / 0.3 * (0.45 + 0.55 * string.bulbs[index].seed)
            guard flare > 0 else { continue }
            var spikes = context
            spikes.blendMode = .plusLighter
            let reach = 3.5 + 6 * flare
            let fade = Gradient(colors: [.white.opacity(0), color.mix(.white, 0.7).color(0.42 * flare), .white.opacity(0)])
            let at = frame.filament
            for (dx, dy) in [(1.0, 0.0), (0.0, 1.0)] {
                let from = CGPoint(x: at.x - dx * reach, y: at.y - dy * reach)
                let to = CGPoint(x: at.x + dx * reach, y: at.y + dy * reach)
                spikes.stroke(Path { $0.move(to: from); $0.addLine(to: to) },
                              with: .linearGradient(fade, startPoint: from, endPoint: to), lineWidth: 0.55)
            }
        }
    }
}
