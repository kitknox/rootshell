//
//  LunarLanternsPainter.swift
//  rootshell
//
//  Draws one instant of the lanterns around the logo: warm light thrown on
//  the sheet, the red cord, and each silk lantern swaying on it with its
//  candle flickering inside. On the Lantern Festival the full moon and the
//  sky lanterns go behind it all (LunarLanternsPainter+Festival.swift).
//

import SwiftUI

nonisolated struct LunarLanternsPainter {
    let occasion: LunarNewYearSeason.Occasion
    /// A light surface behind the logo.
    let onLight: Bool

    /// The paper cut for each lantern's face, in lantern space; the left one faces the logo.
    private let motifs: [Path]
    private let cord: Path
    private let ribs: Path
    private let tassel: Path

    static let silk = PreviewRGB(0.86, 0.09, 0.06)
    static let gold = PreviewRGB(0.95, 0.7, 0.24)
    static let candle = PreviewRGB(1.0, 0.5, 0.2)
    /// Lanterns are drawn this much larger than their design in `LanternShape`.
    static let scale = 1.25

    init(occasion: LunarNewYearSeason.Occasion, onLight: Bool) {
        self.occasion = occasion
        self.onLight = onLight

        // Scale the cut to sit inside the face, then turn the left one to look at the logo.
        let cut = PaperCut.motif(for: occasion.sign)
        let width = 31.0
        let scale = width / PaperCut.box.width
        let place = CGAffineTransform(translationX: -width / 2, y: LanternShape.bodyCenter - PaperCut.box.height * scale / 2 + 1)
            .scaledBy(x: scale, y: scale)
        let facingRight = cut.applying(place)
        let facingLeft = facingRight.applying(CGAffineTransform(scaleX: -1, y: 1))
        motifs = [facingRight, facingLeft]

        var line = Path()
        for (index, point) in LanternStage.cord().enumerated() {
            if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        cord = line

        // The bamboo ribs show through the silk as meridians.
        var ribs = Path()
        let top = LanternShape.bodyCenter - LanternShape.bodyRadiusY + 1.5
        let bottom = LanternShape.bodyCenter + LanternShape.bodyRadiusY - 1.5
        for rib in -3...3 {
            let lean = sin(Double(rib) * .pi / 8)
            for step in 0...16 {
                let y = top + (bottom - top) * Double(step) / 16
                let point = CGPoint(x: lean * LanternShape.halfWidth(at: y), y: y)
                if step == 0 { ribs.move(to: point) } else { ribs.addLine(to: point) }
            }
        }
        self.ribs = ribs

        // Silk threads, gathered under a gold band and spreading a little as they fall.
        var threads = Path()
        let start = LanternShape.bead + 3.5
        for thread in 0..<13 {
            let spread = (Double(thread) / 12 - 0.5)
            threads.move(to: CGPoint(x: spread * 4.2, y: start))
            threads.addQuadCurve(to: CGPoint(x: spread * 9 + sin(Double(thread) * 2.1) * 0.5, y: start + LanternShape.tasselLength - abs(spread) * 3),
                                 control: CGPoint(x: spread * 5, y: start + LanternShape.tasselLength * 0.55))
        }
        tassel = threads
    }

    var isLanternFestival: Bool {
        if case .lanternFestival = occasion { return true }
        return false
    }

    func draw(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let unit = size.width / LanternStage.side
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: unit, y: unit)

        let lanterns = LanternStage.pivots.indices.map { pose($0, time: time) }

        if isLanternFestival {
            drawMoon(context, time: time)
            drawSkyLanterns(context, time: time)
        }
        drawPools(context, lanterns)

        // Everything so far is behind the logo.
        var cut = context
        cut.blendMode = .destinationOut
        cut.fill(LanternStage.icon, with: .color(.black))

        drawLogoLight(context, lanterns, time: time)
        drawCord(context)
        for lantern in lanterns {
            drawLantern(context, lantern)
        }
    }

    // MARK: - Motion

    /// One lantern at the moment being drawn.
    struct Pose {
        let index: Int
        /// Lantern space to design space.
        let transform: CGAffineTransform
        /// How far the tassel trails the swing, in radians.
        let trail: Double
        /// Candle brightness, around 1.
        let flame: Double
        /// Middle of the glowing body, in design space.
        let glow: CGPoint
    }

    private func pose(_ index: Int, time: Double) -> Pose {
        let phase = Double(index) * 2.1
        // A slow pendulum, nudged by a second, slower swell of air.
        func swing(_ t: Double) -> Double {
            0.05 * sin(2 * .pi * t / 3.6 + phase) + 0.022 * sin(2 * .pi * t / 8.3 + phase * 1.7)
        }
        let angle = swing(time)
        let trail = (swing(time - 0.32) - angle) * 1.6
        let flame = 0.9 + 0.05 * sin(time * 9.3 + phase) + 0.035 * sin(time * 17.1 + phase * 3) + 0.03 * sin(time * 3.7 + phase * 5)
        let pivot = LanternStage.pivots[index]
        let transform = CGAffineTransform(scaleX: Self.scale, y: Self.scale)
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        return Pose(index: index, transform: transform, trail: trail, flame: flame * (isLanternFestival ? 1.12 : 1),
                    glow: CGPoint(x: 0, y: LanternShape.bodyCenter + 2).applying(transform))
    }

    // MARK: - Light

    /// Warm light thrown on the sheet around each lantern.
    private func drawPools(_ context: GraphicsContext, _ lanterns: [Pose]) {
        var light = context
        light.blendMode = onLight ? .normal : .plusLighter
        for lantern in lanterns {
            let radius = 72.0
            let strength = lantern.flame * (onLight ? 0.13 : 0.34)
            light.fill(Path(ellipseIn: CGRect(x: lantern.glow.x - radius, y: lantern.glow.y - radius, width: radius * 2, height: radius * 2)),
                       with: .radialGradient(Self.falloff(Self.candle, strength), center: lantern.glow, startRadius: 0, endRadius: radius))
        }
    }

    /// The logo's bezel catching each lantern on its near side, and the moon along its top.
    private func drawLogoLight(_ context: GraphicsContext, _ lanterns: [Pose], time: Double) {
        let icon = LanternStage.icon
        let half = LanternStage.iconSide / 2
        var face = context
        face.clip(to: icon)
        face.blendMode = .plusLighter
        let inset = 3.2
        var rim = icon
        rim.addPath(Path(roundedRect: CGRect(x: -half + inset, y: -half + inset, width: (half - inset) * 2, height: (half - inset) * 2),
                         cornerRadius: (half - inset) * 2 * 0.2237, style: .continuous))
        var edge = face
        edge.clip(to: rim, style: FillStyle(eoFill: true))

        var lights = lanterns.map { (center: $0.glow, color: Self.candle.mix(.white, 0.2), strength: $0.flame * (onLight ? 0.5 : 0.75), reach: 70.0) }
        if isLanternFestival {
            let moon = Self.moonCenter(at: time)
            lights.append((center: moon, color: Self.moonlight, strength: onLight ? 0.25 : 0.45, reach: 60))
        }
        for light in lights {
            let outside = CGVector(dx: max(0, abs(light.center.x) - half), dy: max(0, abs(light.center.y) - half))
            let near = hypot(outside.dx, outside.dy)
            edge.fill(rim, with: .radialGradient(Self.falloff(light.color, light.strength), center: light.center,
                                                 startRadius: near, endRadius: near + light.reach))
            face.fill(icon, with: .radialGradient(Self.falloff(light.color, light.strength * 0.14), center: light.center,
                                                  startRadius: near, endRadius: near + light.reach * 2.2))
        }
    }

    // MARK: - Cord and lanterns

    /// A twisted red silk cord.
    private func drawCord(_ context: GraphicsContext) {
        context.stroke(cord, with: .color(Self.silk.mix(.black, 0.55).color()), style: StrokeStyle(lineWidth: 2.3, lineCap: .round, lineJoin: .round))
        context.stroke(cord, with: .color(Self.silk.mix(.black, 0.1).color()), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        context.stroke(cord, with: .color(Self.silk.mix(.white, 0.45).color(0.55)),
                       style: StrokeStyle(lineWidth: 0.45, lineCap: .round, lineJoin: .round, dash: [1.4, 1.1]))
    }

    private func drawLantern(_ context: GraphicsContext, _ pose: Pose) {
        var local = context
        local.concatenate(pose.transform)
        let flame = pose.flame

        // The drop from the line, with a knot partway down.
        var drop = Path()
        drop.move(to: .zero)
        drop.addLine(to: CGPoint(x: 0, y: LanternShape.capTop + 0.5))
        local.stroke(drop, with: .color(Self.silk.mix(.black, 0.45).color()), lineWidth: 1.3)
        drawKnot(local, at: CGPoint(x: 0, y: LanternShape.knot))

        drawTassel(local, pose)
        drawBody(local, pose)
        drawCap(local, y: LanternShape.capTop, radius: LanternShape.capRadius, flame: flame, below: false)
        drawCap(local, y: LanternShape.bottomCap, radius: LanternShape.bottomCapRadius, flame: flame, below: true)

        // Glare off the hot silk, over everything.
        var glare = local
        glare.blendMode = .plusLighter
        let middle = CGPoint(x: 0, y: LanternShape.bodyCenter + 2)
        let radius = 36.0
        glare.fill(Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2)),
                   with: .radialGradient(Self.falloff(Self.candle.mix(.white, 0.25), flame * (onLight ? 0.1 : 0.2)),
                                         center: middle, startRadius: LanternShape.bodyRadiusY * 0.6, endRadius: radius))
    }

    /// Silk lit from inside: hottest low in the middle where the candle sits, deep red at the rim.
    private func drawBody(_ context: GraphicsContext, _ pose: Pose) {
        let body = LanternShape.body
        let flame = pose.flame
        var silk = context
        silk.clip(to: body)
        let rx = LanternShape.bodyRadiusX, ry = LanternShape.bodyRadiusY
        let center = CGPoint(x: 0, y: LanternShape.bodyCenter + 3)

        var lit = silk
        // Stretch the glow to the body's oval.
        lit.translateBy(x: 0, y: center.y)
        lit.scaleBy(x: 1, y: ry / rx)
        lit.translateBy(x: 0, y: -center.y)
        let rim = PreviewRGB(0.42, 0.02, 0.03)
        lit.fill(Path(CGRect(x: -rx * 1.2, y: center.y - rx * 1.6, width: rx * 2.4, height: rx * 3.2)),
                 with: .radialGradient(Gradient(stops: [
                    .init(color: PreviewRGB(1.0, 0.56, 0.24).color(), location: 0),
                    .init(color: PreviewRGB(0.98, 0.3, 0.12).color(), location: 0.3),
                    .init(color: Self.silk.color(), location: 0.62),
                    .init(color: Self.silk.mix(rim, 0.55).color(), location: 0.88),
                    .init(color: rim.color(), location: 1),
                 ]), center: center, startRadius: 0, endRadius: rx * 1.02))
        // The flame itself, breathing.
        var heat = lit
        heat.blendMode = .plusLighter
        heat.fill(Path(CGRect(x: -rx, y: center.y - rx, width: rx * 2, height: rx * 2)),
                  with: .radialGradient(Gradient(colors: [PreviewRGB(1, 0.78, 0.42).color(0.75 * flame), PreviewRGB(1, 0.5, 0.2).color(0)]),
                                        center: CGPoint(x: 0, y: center.y + 3), startRadius: 0, endRadius: rx * 0.62 * flame))

        // Gathered silk at top and bottom holds back the light.
        let top = LanternShape.bodyCenter - ry, bottom = LanternShape.bodyCenter + ry
        silk.fill(body, with: .linearGradient(Gradient(stops: [
            .init(color: .black.opacity(0.45), location: 0),
            .init(color: .black.opacity(0), location: 0.24),
            .init(color: .black.opacity(0), location: 0.7),
            .init(color: .black.opacity(0.5), location: 1),
        ]), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))

        silk.stroke(ribs, with: .color(PreviewRGB(0.35, 0.02, 0.02).color(0.42)), lineWidth: 0.7)
        silk.stroke(ribs.offsetBy(dx: 0.55, dy: 0), with: .color(PreviewRGB(1, 0.6, 0.35).color(0.1 * flame)), lineWidth: 0.4)

        drawMotif(silk, pose)

        // The room's light on the silk's sheen, up and to the left.
        let sheen = CGPoint(x: -rx * 0.42, y: LanternShape.bodyCenter - ry * 0.5)
        silk.fill(Path(ellipseIn: CGRect(x: sheen.x - 9, y: sheen.y - 6, width: 18, height: 12)),
                  with: .radialGradient(Gradient(colors: [.white.opacity(0.22), .white.opacity(0)]), center: sheen, startRadius: 0, endRadius: 9))
        context.stroke(body, with: .color(rim.mix(.black, 0.3).color(0.7)), lineWidth: 0.55)
    }

    /// Gold foil: opaque, so it shows by the room's light, edged where the silk glows past it.
    private func drawMotif(_ context: GraphicsContext, _ pose: Pose) {
        let motif = motifs[pose.index]
        let bounds = motif.boundingRect
        var halo = context
        halo.blendMode = .plusLighter
        halo.stroke(motif, with: .color(PreviewRGB(1, 0.6, 0.3).color(0.16 * pose.flame)), lineWidth: 1.2)
        context.fill(motif, with: .linearGradient(Gradient(colors: [Self.gold.mix(.white, 0.2).color(), Self.gold.color(), Self.gold.mix(.black, 0.38).color()]),
                                                  startPoint: CGPoint(x: bounds.minX, y: bounds.minY), endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY)))
        context.stroke(motif, with: .color(PreviewRGB(0.38, 0.14, 0.02).color(0.8)), lineWidth: 0.35)
    }

    /// A lacquered cap banded in gold, lit along its edge by the lantern.
    private func drawCap(_ context: GraphicsContext, y: Double, radius: Double, flame: Double, below: Bool) {
        let rect = CGRect(x: -radius, y: y, width: radius * 2, height: LanternShape.capHeight)
        let cap = Path(roundedRect: rect, cornerRadius: 1.2)
        let lacquer = PreviewRGB(0.16, 0.05, 0.03)
        context.fill(cap, with: .linearGradient(Self.cylinder(lacquer), startPoint: CGPoint(x: -radius, y: 0), endPoint: CGPoint(x: radius, y: 0)))
        // Gold bands at each edge.
        for band in [y + 0.35, y + LanternShape.capHeight - 0.35] {
            context.stroke(Path { $0.move(to: CGPoint(x: -radius + 0.6, y: band)); $0.addLine(to: CGPoint(x: radius - 0.6, y: band)) },
                           with: .linearGradient(Self.cylinder(Self.gold), startPoint: CGPoint(x: -radius, y: 0), endPoint: CGPoint(x: radius, y: 0)),
                           lineWidth: 0.75)
        }
        // The edge facing the silk catches its glow.
        let lit = below ? y + 0.2 : y + LanternShape.capHeight - 0.2
        var glow = context
        glow.blendMode = .plusLighter
        glow.stroke(Path { $0.move(to: CGPoint(x: -radius + 1, y: lit)); $0.addLine(to: CGPoint(x: radius - 1, y: lit)) },
                    with: .color(Self.candle.color(0.45 * flame)), lineWidth: 0.6)
    }

    /// A Chinese knot: a diamond of woven cord with a loop at each corner.
    private func drawKnot(_ context: GraphicsContext, at center: CGPoint) {
        var knot = context
        knot.translateBy(x: center.x, y: center.y)
        let side = 6.6
        let cord = Self.silk.mix(.black, 0.12)
        var loops = Path()
        for corner in 0..<4 {
            let angle = Double(corner) * .pi / 2
            let at = CGPoint(x: cos(angle) * side * 0.78, y: sin(angle) * side * 0.78)
            loops.addEllipse(in: CGRect(x: at.x - 1.9, y: at.y - 1.9, width: 3.8, height: 3.8))
        }
        knot.stroke(loops, with: .color(cord.mix(.black, 0.4).color()), lineWidth: 1.3)
        knot.stroke(loops, with: .color(cord.color()), lineWidth: 0.8)
        knot.rotate(by: .degrees(45))
        let diamond = Path(roundedRect: CGRect(x: -side / 2, y: -side / 2, width: side, height: side), cornerRadius: 1)
        knot.fill(diamond, with: .linearGradient(Gradient(colors: [cord.mix(.white, 0.2).color(), cord.mix(.black, 0.35).color()]),
                                                 startPoint: CGPoint(x: -side / 2, y: -side / 2), endPoint: CGPoint(x: side / 2, y: side / 2)))
        // The weave.
        var weave = Path()
        for step in 1...3 {
            let at = -side / 2 + side * Double(step) / 4
            weave.move(to: CGPoint(x: at, y: -side / 2)); weave.addLine(to: CGPoint(x: at, y: side / 2))
            weave.move(to: CGPoint(x: -side / 2, y: at)); weave.addLine(to: CGPoint(x: side / 2, y: at))
        }
        knot.stroke(weave, with: .color(cord.mix(.black, 0.55).color(0.7)), lineWidth: 0.35)
        knot.stroke(diamond, with: .color(cord.mix(.black, 0.5).color()), lineWidth: 0.4)
    }

    /// Red silk threads under a gold bead, trailing the swing.
    private func drawTassel(_ context: GraphicsContext, _ pose: Pose) {
        var hang = context
        let top = CGPoint(x: 0, y: LanternShape.bead)
        hang.translateBy(x: top.x, y: top.y)
        hang.rotate(by: .radians(pose.trail))
        hang.translateBy(x: -top.x, y: -top.y)
        let red = Self.silk.mix(.black, 0.15)
        hang.stroke(tassel, with: .color(red.mix(.black, 0.45).color()), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        hang.stroke(tassel, with: .linearGradient(Gradient(colors: [red.mix(.black, 0.3).color(), red.color(), red.mix(.black, 0.2).color(0.8)]),
                                                  startPoint: CGPoint(x: 0, y: top.y), endPoint: CGPoint(x: 0, y: top.y + LanternShape.tasselLength)),
                    style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
        // A gold band gathering the threads, and the bead above it.
        let band = CGRect(x: -2.6, y: top.y + 2.4, width: 5.2, height: 2.6)
        hang.fill(Path(roundedRect: band, cornerRadius: 0.8),
                  with: .linearGradient(Self.cylinder(Self.gold), startPoint: CGPoint(x: band.minX, y: 0), endPoint: CGPoint(x: band.maxX, y: 0)))
        let bead = CGRect(x: -2, y: top.y - 1.6, width: 4, height: 4)
        hang.fill(Path(ellipseIn: bead), with: .radialGradient(Gradient(colors: [Self.gold.mix(.white, 0.5).color(), Self.gold.mix(.black, 0.35).color()]),
                                                               center: CGPoint(x: bead.midX - 0.7, y: bead.midY - 0.7), startRadius: 0, endRadius: 2.4))
    }

    // MARK: - Helpers

    /// Shading across a cylinder lit from the upper left, with a gloss line.
    static func cylinder(_ base: PreviewRGB) -> Gradient {
        Gradient(stops: (0...10).map { step in
            let t = Double(step) / 10
            let normal = t * 2 - 1
            let facing = max(0, 1 - normal * normal).squareRoot()
            let shade = 0.4 + 0.75 * max(0, -normal * 0.45 + facing * 0.85)
            let shine = pow(max(0, 1 - abs(normal + 0.35) * 3.2), 3) * 0.6
            let color = (shade <= 1 ? base.mix(.black, 1 - shade) : base.mix(.white, min(1, shade - 1))).mix(.white, shine)
            return Gradient.Stop(color: color.color(), location: t)
        })
    }

    /// A soft radial light: bright middle, long gentle tail.
    static func falloff(_ color: PreviewRGB, _ strength: Double) -> Gradient {
        Gradient(stops: [
            Gradient.Stop(color: color.color(strength), location: 0),
            Gradient.Stop(color: color.color(strength * 0.6), location: 0.18),
            Gradient.Stop(color: color.color(strength * 0.27), location: 0.42),
            Gradient.Stop(color: color.color(strength * 0.08), location: 0.7),
            Gradient.Stop(color: color.color(0), location: 1),
        ])
    }

    static func smooth(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }
}
