//
//  FireworksPainter+Logo.swift
//  rootshell
//
//  The show lighting the logo from behind: the bezel's edge catches each
//  burst on the side facing it, and a faint wash of its color spills
//  across the face.
//

import SwiftUI

nonisolated extension FireworksPainter {
    func drawLogoLight(_ context: GraphicsContext, _ bursts: [Burst]) {
        let lit = bursts.filter { $0.light > 0.02 }
        guard !lit.isEmpty else { return }
        let icon = FireworksStage.icon
        let half = FireworksStage.iconSide / 2
        var face = context
        face.clip(to: icon)
        face.blendMode = .plusLighter
        // The outer lip of the bezel, where light from behind wraps around.
        let inset = 3.2
        var rim = icon
        rim.addPath(Path(roundedRect: CGRect(x: -half + inset, y: -half + inset, width: (half - inset) * 2, height: (half - inset) * 2),
                         cornerRadius: (half - inset) * 2 * 0.2237, style: .continuous))
        var edge = face
        edge.clip(to: rim, style: FillStyle(eoFill: true))

        for burst in lit {
            let center = burst.center
            // Distance from the light to the nearest point of the logo.
            let outside = CGVector(dx: max(0, abs(center.x) - half), dy: max(0, abs(center.y) - half))
            let near = hypot(outside.dx, outside.dy)
            let color = burst.shell.primary.lit.mix(.white, 0.35)
            let strength = burst.light * (onLight ? 0.6 : 0.85)
            let reach = 46 + burst.shell.radius * 0.6
            edge.fill(rim, with: .radialGradient(Self.falloff(color, strength), center: center, startRadius: near, endRadius: near + reach))
            face.fill(icon, with: .radialGradient(Self.falloff(color, strength * 0.16), center: center,
                                                  startRadius: near, endRadius: near + reach * 2.4))
        }
    }
}
