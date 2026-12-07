//
//  LunarLanternsPainter+Festival.swift
//  rootshell
//
//  The Lantern Festival's own sky: the year's first full moon rising
//  behind the logo, and paper sky lanterns drifting up past it at
//  several distances, each carried by its own small flame.
//

import SwiftUI

nonisolated extension LunarLanternsPainter {
    static let moonRadius = 54.0
    static let moonlight = PreviewRGB(1.0, 0.93, 0.78)

    /// The moon eases up from behind the logo when Settings opens.
    static func moonCenter(at time: Double) -> CGPoint {
        CGPoint(x: 0, y: -74 + 34 * (1 - smooth(time / 5)))
    }

    func drawMoon(_ context: GraphicsContext, time: Double) {
        let center = Self.moonCenter(at: time)
        let r = Self.moonRadius
        var halo = context
        halo.blendMode = onLight ? .normal : .plusLighter
        let reach = r * 1.6
        halo.fill(Path(ellipseIn: CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)),
                  with: .radialGradient(Gradient(stops: [
                    .init(color: Self.moonlight.color(onLight ? 0.18 : 0.3), location: r / reach * 0.96),
                    .init(color: Self.moonlight.color(onLight ? 0.06 : 0.1), location: (r / reach + 1) / 2 * 0.9),
                    .init(color: Self.moonlight.color(0), location: 1),
                  ]), center: center, startRadius: 0, endRadius: reach))

        let disc = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        var moon = context
        moon.clip(to: disc)
        // Brightest in the middle, a touch darker and warmer at the limb.
        moon.fill(disc, with: .radialGradient(Gradient(colors: [PreviewRGB(1, 0.98, 0.91).color(), PreviewRGB(0.96, 0.88, 0.7).color()]),
                                              center: center, startRadius: 0, endRadius: r))
        // The seas, roughly where they sit on the near side.
        let seas: [(x: Double, y: Double, size: Double, depth: Double)] = [
            (-0.32, -0.38, 0.36, 0.3), (0.12, -0.42, 0.22, 0.26), (0.34, -0.12, 0.24, 0.3),
            (0.46, 0.22, 0.17, 0.22), (-0.48, 0.05, 0.4, 0.24), (-0.12, 0.38, 0.22, 0.2), (0.05, -0.05, 0.12, 0.16),
        ]
        let sea = PreviewRGB(0.66, 0.6, 0.5)
        for patch in seas {
            let at = CGPoint(x: center.x + patch.x * r, y: center.y + patch.y * r)
            let size = patch.size * r
            moon.fill(Path(ellipseIn: CGRect(x: at.x - size, y: at.y - size, width: size * 2, height: size * 2)),
                      with: .radialGradient(Gradient(colors: [sea.color(patch.depth * 1.3), sea.color(patch.depth * 0.75), sea.color(0)]),
                                            center: at, startRadius: 0, endRadius: size))
        }
        if onLight {
            context.stroke(disc, with: .color(PreviewRGB(0.85, 0.7, 0.45).color(0.5)), lineWidth: 0.6)
        }
    }

    func drawSkyLanterns(_ context: GraphicsContext, time show: Double) {
        let time = show + SkyLantern.lead
        for lantern in SkyLantern.flying(at: time) {
            let (point, lean) = lantern.place(at: time)
            // In over the title and out before the card's top edge.
            let fade = Self.smooth((SkyLantern.bottom - point.y) / 30) * Self.smooth((point.y - SkyLantern.top) / 40)
            guard fade > 0.01 else { continue }
            let flame = 0.86 + 0.08 * sin(time * 11 + Double(lantern.seed)) + 0.06 * sin(time * 5.3 + Double(lantern.seed) * 1.7)
            // Distance thins the color and the light.
            let near = 0.45 + 0.55 * lantern.depth
            let strength = fade * near * flame
            let h = lantern.height

            var glow = context
            glow.blendMode = onLight ? .normal : .plusLighter
            let reach = h * 2.3
            let middle = CGPoint(x: point.x, y: point.y - h * 0.45)
            glow.fill(Path(ellipseIn: CGRect(x: middle.x - reach, y: middle.y - reach, width: reach * 2, height: reach * 2)),
                      with: .radialGradient(Self.falloff(Self.candle, strength * (onLight ? 0.12 : 0.32)), center: middle, startRadius: 0, endRadius: reach))

            var paper = context
            paper.translateBy(x: point.x, y: point.y)
            paper.rotate(by: .radians(lean))
            paper.opacity = fade
            let top = h * 0.8, bottom = h * 0.56
            var shell = Path()
            shell.move(to: CGPoint(x: -bottom / 2, y: 0))
            shell.addLine(to: CGPoint(x: -top / 2, y: -h * 0.84))
            shell.addQuadCurve(to: CGPoint(x: top / 2, y: -h * 0.84), control: CGPoint(x: 0, y: -h * 1.1))
            shell.addLine(to: CGPoint(x: bottom / 2, y: 0))
            shell.closeSubpath()
            let haze = onLight ? PreviewRGB(0.97, 0.95, 0.92) : PreviewRGB(0.16, 0.15, 0.2)
            let distance = 0.45 * (1 - lantern.depth)
            paper.fill(shell, with: .linearGradient(Gradient(stops: [
                .init(color: PreviewRGB(1, 0.86, 0.5).mix(haze, distance).color(), location: 0),
                .init(color: PreviewRGB(1, 0.58, 0.22).mix(haze, distance).color(), location: 0.45),
                .init(color: PreviewRGB(0.86, 0.3, 0.1).mix(haze, distance).color(), location: 1),
            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: -h)))
            // Seams down the paper, and the flame showing through the open bottom.
            if lantern.depth > 0.35 {
                var seams = Path()
                for side in [-1.0, 1.0] {
                    seams.move(to: CGPoint(x: side * bottom * 0.18, y: 0))
                    seams.addLine(to: CGPoint(x: side * top * 0.2, y: -h * 0.9))
                }
                paper.stroke(seams, with: .color(PreviewRGB(0.6, 0.18, 0.05).color(0.3)), lineWidth: 0.3)
            }
            var fire = paper
            fire.blendMode = .plusLighter
            let flameSize = h * 0.12 * flame
            fire.fill(Path(ellipseIn: CGRect(x: -flameSize, y: -h * 0.12 - flameSize * 1.3, width: flameSize * 2, height: flameSize * 2.6)),
                      with: .radialGradient(Gradient(colors: [PreviewRGB(1, 0.95, 0.7).color(), PreviewRGB(1, 0.6, 0.2).color(0)]),
                                            center: CGPoint(x: 0, y: -h * 0.12), startRadius: 0, endRadius: flameSize * 1.6))
        }
    }
}
