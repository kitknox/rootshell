//
//  HolidayLightsPainter.swift
//  rootshell
//
//  Draws the light string. `drawStatic` is everything that never changes
//  (shadows, wire, sockets, unlit glass) and is rasterized once; `drawLit`
//  (HolidayLightsPainter+Light.swift) is the light itself and runs every
//  frame. All geometry is solved here, once, and released with the painter.
//

import SwiftUI

nonisolated struct HolidayLightsPainter {
    let string: HolidayLightString
    /// A light surface behind the logo.
    let onLight: Bool

    let shapes: Shapes
    let frames: [Frame]
    private let wirePath: Path
    /// The strand lying on top at each half twist, and the sliver of it that catches the light.
    private let wireTurns: Path
    private let wireGlints: Path

    /// One bulb's placement and everything that follows from it.
    struct Frame {
        /// Bulb space to design space: the socket clips on at the origin and the bulb points along +y.
        let transform: CGAffineTransform
        /// Middle of the glass, where its light comes from.
        let center: CGPoint
        let filament: CGPoint
        /// Room light as the bulb sees it, across its width.
        let lightAcross: Double
        /// Socket and glass outlines in design space.
        let socket: Path
        let glass: Path
        /// The room reflected in the glass: a window streak, a glint, and bounce on the far edge.
        let streak: Path
        let glint: Path
        let bounce: Path
        /// How unevenly its clear glass throws light around itself.
        let rays: Gradient
        /// What its light cannot reach behind each neighbor.
        let cuts: [Cut]
        /// Where each next-door bulb shows on this one.
        let kisses: [Kiss]
    }

    /// The shadow one bulb throws when another is lit, fading with distance.
    struct Cut {
        let wedge: Path
        let shading: GraphicsContext.Shading

        init(light: CGPoint, base: CGPoint, tip: CGPoint, depth: Double) {
            let reach = 26.0
            func away(_ point: CGPoint) -> CGPoint {
                let dx = point.x - light.x, dy = point.y - light.y
                let length = max(0.001, hypot(dx, dy))
                return CGPoint(x: point.x + dx / length * reach, y: point.y + dy / length * reach)
            }
            var wedge = Path()
            wedge.move(to: base)
            wedge.addLine(to: tip)
            wedge.addLine(to: away(tip))
            wedge.addLine(to: away(base))
            wedge.closeSubpath()
            self.wedge = wedge
            let from = CGPoint(x: (base.x + tip.x) / 2, y: (base.y + tip.y) / 2)
            shading = .linearGradient(Gradient(colors: [.black.opacity(depth), .black.opacity(0)]),
                                      startPoint: from, endPoint: away(from))
        }
    }

    /// A neighbor's light landing on this bulb, in bulb space.
    struct Kiss {
        let from: Int
        let glass: CGPoint
        let socket: CGPoint
    }

    /// The outlines every bulb shares, in bulb space.
    struct Shapes {
        let glass: Path
        let socket: Path
        let lip: Path
        let collar: Path
        /// Socket, lip and brass together, for light spilling back from the lamp.
        let socketMask: Path
        /// The two lead wires up from the base, and the coiled filament strung between them.
        let leads: Path
        let coil: Path
    }

    // MARK: Proportions, in design points

    static let glassRadius = 6.5
    static let glassLength = 21.0
    static let neckRadius = 3.5
    static let socketRadius = 4.5
    static let socketBack = -2.8
    static let socketMouth = 6.4
    static let collarHeight = 1.4
    static let glassBase = socketMouth + 0.9
    static let glassMiddle = glassBase + glassLength * 0.42
    static let filamentY = glassBase + glassLength * 0.38

    /// Toward the room's light, up and to the left.
    private static let roomLight = CGVector(dx: -0.5, dy: -0.866)

    private static let socketGreen = PreviewRGB(0.07, 0.30, 0.17)
    private static let wireGreen = PreviewRGB(0.05, 0.24, 0.13)
    private static let brass = PreviewRGB(0.74, 0.60, 0.30)

    init(string: HolidayLightString, onLight: Bool) {
        self.string = string
        self.onLight = onLight
        let shapes = Self.makeShapes()
        self.shapes = shapes
        (wirePath, wireTurns, wireGlints) = Self.twist(string.wire)

        let count = string.bulbs.count
        let transforms = string.bulbs.map { bulb in
            CGAffineTransform(translationX: bulb.anchor.x, y: bulb.anchor.y)
                .rotated(by: bulb.angle - .pi / 2).scaledBy(x: bulb.scale, y: bulb.scale)
        }
        func place(_ index: Int, _ y: Double) -> CGPoint { CGPoint(x: 0, y: y).applying(transforms[index]) }
        frames = string.bulbs.indices.map { index in
            let bulb = string.bulbs[index]
            let transform = transforms[index]
            let turn = bulb.angle - .pi / 2
            let across = Self.roomLight.dx * cos(turn) + Self.roomLight.dy * sin(turn)
            let along = Self.roomLight.dx * cos(bulb.angle) + Self.roomLight.dy * sin(bulb.angle)
            let center = place(index, Self.glassMiddle)

            let cuts = [-2, -1, 1, 2].map { step in
                let other = (index + step + count) % count
                return Cut(light: center, base: place(other, Self.socketBack), tip: place(other, Self.glassBase + Self.glassLength),
                           depth: abs(step) == 1 ? 0.85 : 0.6)
            }
            let inverse = transform.inverted()
            let kisses = [-1, 1].map { step in
                let other = (index + step + count) % count
                let toward = place(other, Self.glassMiddle).applying(inverse)
                let dx = toward.x, dy = toward.y - Self.glassMiddle
                let distance = max(1, hypot(dx, dy))
                return Kiss(from: other,
                            glass: CGPoint(x: dx / distance * Self.glassRadius * 0.9, y: Self.glassMiddle + dy / distance * Self.glassLength * 0.36),
                            socket: CGPoint(x: dx / distance * Self.socketRadius, y: Self.socketMouth - 2.5))
            }
            let spokes = 17
            let dips = (0..<spokes).map { 0.36 * HolidayLightString.noise(index, 40 + $0) }
            let rays = Gradient(stops: (0...spokes).map { spoke in
                Gradient.Stop(color: .black.opacity(dips[spoke % spokes]), location: Double(spoke) / Double(spokes))
            })
            let side = max(-0.7, min(0.7, across * 0.8))
            let glint = CGPoint(x: side * Self.profile(0.8) * Self.glassRadius * 0.62, y: Self.glassBase + Self.glassLength * 0.8)

            return Frame(transform: transform, center: center, filament: place(index, Self.filamentY), lightAcross: across,
                         socket: shapes.socket.applying(transform), glass: shapes.glass.applying(transform),
                         streak: Self.streak(across: across, along: along, reach: 0.4),
                         glint: Path(ellipseIn: CGRect(x: glint.x - 0.55, y: glint.y - 0.8, width: 1.1, height: 1.6)),
                         bounce: Self.streak(across: -across * 1.25, along: 0, reach: 0.5),
                         rays: rays, cuts: cuts, kisses: kisses)
        }
    }

    // MARK: - Static layer

    func drawStatic(_ context: inout GraphicsContext, size: CGSize) {
        let unit = size.width / HolidayLightString.side
        context.scaleBy(x: unit, y: unit)
        drawRoomShadows(context)
        drawWire(context)
        for (bulb, frame) in zip(string.bulbs, frames) {
            var local = context
            local.concatenate(frame.transform)
            drawSocket(local, frame)
            drawGlass(local, bulb, frame)
        }
    }

    /// What the room's light throws behind the string: a long soft shadow, then a tight one at the contact.
    private func drawRoomShadows(_ context: GraphicsContext) {
        let depth = onLight ? 1.0 : 1.5
        let passes: [(dx: Double, dy: Double, blur: Double, alpha: Double)] = [(2.8, 4.6, 3.4, 0.2), (1.1, 1.8, 1.2, 0.3)]
        for pass in passes {
            var layer = context
            layer.translateBy(x: pass.dx, y: pass.dy)
            layer.addFilter(.blur(radius: pass.blur))
            layer.drawLayer { shadow in
                let dark = Color.black.opacity(min(1, pass.alpha * depth))
                shadow.stroke(wirePath, with: .color(dark), lineWidth: 2.6)
                for (bulb, frame) in zip(string.bulbs, frames) {
                    shadow.fill(frame.socket, with: .color(dark))
                    // Colored glass lets some light through, tinted.
                    let tinted = bulb.hue.glass.mix(.black, 0.55).color(min(1, pass.alpha * depth * 0.8))
                    shadow.fill(frame.glass, with: .color(tinted))
                }
            }
        }
    }

    private func drawWire(_ context: GraphicsContext) {
        let round = StrokeStyle(lineWidth: 2.7, lineCap: .round, lineJoin: .round)
        context.stroke(wirePath, with: .color(Self.wireGreen.mix(.black, 0.6).color()), style: round)
        // Each turn gets a dark edge so the twist reads, then its insulation and a glint.
        context.stroke(wireTurns, with: .color(Self.wireGreen.mix(.black, 0.72).color()),
                       style: StrokeStyle(lineWidth: 1.85, lineCap: .round))
        context.stroke(wireTurns, with: .color(Self.wireGreen.color()), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        context.stroke(wireGlints, with: .color(Self.wireGreen.mix(.white, 0.45).color(0.55)),
                       style: StrokeStyle(lineWidth: 0.45, lineCap: .round))
    }

    private func drawSocket(_ context: GraphicsContext, _ frame: Frame) {
        let radius = Self.socketRadius
        let left = CGPoint(x: -radius, y: 0), right = CGPoint(x: radius, y: 0)
        context.fill(shapes.socket, with: .linearGradient(Self.cylinder(Self.socketGreen, across: frame.lightAcross, gloss: 0.5),
                                                          startPoint: left, endPoint: right))
        // Darker toward the wire, where the bulb above shades it.
        let shade = Gradient(colors: [.black.opacity(0.3), .black.opacity(0.04)])
        context.fill(shapes.socket, with: .linearGradient(shade, startPoint: CGPoint(x: 0, y: Self.socketBack),
                                                          endPoint: CGPoint(x: 0, y: Self.socketMouth)))
        // Molded grip ridges.
        for ridge in 0..<3 {
            let y = 0.6 + Double(ridge) * 1.5
            let inset = radius - 0.5
            context.stroke(Path { $0.move(to: CGPoint(x: -inset, y: y)); $0.addLine(to: CGPoint(x: inset, y: y)) },
                           with: .color(.black.opacity(0.38)), lineWidth: 0.45)
            context.stroke(Path { $0.move(to: CGPoint(x: -inset, y: y + 0.45)); $0.addLine(to: CGPoint(x: inset, y: y + 0.45)) },
                           with: .color(.white.opacity(0.09)), lineWidth: 0.35)
        }
        context.stroke(shapes.socket, with: .color(.black.opacity(0.5)), lineWidth: 0.4)

        let lipRadius = radius + 0.55
        context.fill(shapes.lip, with: .linearGradient(Self.cylinder(Self.socketGreen.mix(.white, 0.07), across: frame.lightAcross, gloss: 0.8),
                                                       startPoint: CGPoint(x: -lipRadius, y: 0), endPoint: CGPoint(x: lipRadius, y: 0)))
        context.stroke(shapes.lip, with: .color(.black.opacity(0.4)), lineWidth: 0.3)

        // The lamp's brass base, just showing above the socket.
        let collarRadius = Self.neckRadius + 0.45
        context.fill(shapes.collar, with: .linearGradient(Self.cylinder(Self.brass, across: frame.lightAcross, gloss: 1.4),
                                                          startPoint: CGPoint(x: -collarRadius, y: 0), endPoint: CGPoint(x: collarRadius, y: 0)))
    }

    /// Unlit glass: dark tinted, see-through at the middle, catching the room's light along one side.
    private func drawGlass(_ context: GraphicsContext, _ bulb: HolidayBulb, _ frame: Frame) {
        let radius = Self.glassRadius, length = Self.glassLength, base = Self.glassBase
        let tint = bulb.hue.glass
        var inside = context
        inside.clip(to: shapes.glass)
        inside.fill(shapes.glass, with: .linearGradient(Self.cylinder(tint, across: frame.lightAcross, gloss: 0, opacity: 0.9),
                                                        startPoint: CGPoint(x: -radius, y: 0), endPoint: CGPoint(x: radius, y: 0)))
        // Thicker glass at the rim reads darker.
        var rim = inside
        rim.addFilter(.blur(radius: 0.9))
        rim.stroke(shapes.glass, with: .color(tint.mix(.black, 0.7).color(0.6)), lineWidth: 2.4)
        // Light coming through the middle.
        var through = inside
        through.addFilter(.blur(radius: 1.6))
        through.fill(Path(ellipseIn: CGRect(x: -radius * 0.5, y: base + length * 0.2, width: radius, height: length * 0.5)),
                     with: .color(tint.mix(.white, 0.3).color(0.3)))
        inside.stroke(shapes.leads, with: .color(.white.opacity(0.13)), lineWidth: 0.35)
        inside.stroke(shapes.coil, with: .color(.white.opacity(0.24)), style: StrokeStyle(lineWidth: 0.4, lineJoin: .round))
        var bounce = inside
        bounce.addFilter(.blur(radius: 0.5))
        bounce.stroke(frame.bounce, with: .color(tint.mix(.white, 0.55).color(0.22)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
        drawHighlights(inside, frame, strength: 1)

        context.stroke(shapes.glass, with: .color(tint.mix(.black, 0.55).color(0.55)), lineWidth: 0.45)
        if !onLight {
            // A faint edge so dark glass still reads on a dark sheet.
            context.stroke(shapes.glass, with: .color(tint.mix(.white, 0.5).color(0.16)), lineWidth: 0.35)
        }
    }

    /// The room reflected in the glass. `context` is already clipped to it.
    func drawHighlights(_ context: GraphicsContext, _ frame: Frame, strength: Double) {
        var soft = context
        soft.addFilter(.blur(radius: 1.1))
        soft.stroke(frame.streak, with: .color(.white.opacity(0.22 * strength)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
        var sharp = context
        sharp.addFilter(.blur(radius: 0.3))
        sharp.stroke(frame.streak, with: .color(.white.opacity(0.85 * strength)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
        sharp.fill(frame.glint, with: .color(.white.opacity(0.55 * strength)))
    }

    // MARK: - Shapes

    /// Half-width of the C9 profile, 0 at the neck to 1 at the tip, as a fraction of the widest point.
    private static func profile(_ along: Double) -> Double {
        let neck = neckRadius / glassRadius
        let widest = 0.36
        if along <= widest {
            return neck + (1 - neck) * pow(sin(.pi / 2 * along / widest), 0.85)
        }
        let taper = (along - widest) / (1 - widest)
        return pow(max(0, 1 - pow(taper, 1.55)), 0.72)
    }

    private static func makeShapes() -> Shapes {
        var side: [CGPoint] = []
        let steps = 44
        for step in 0...steps {
            // Sample closer together toward the tip, where it curves hardest.
            let along = 1 - pow(1 - Double(step) / Double(steps), 1.7)
            side.append(CGPoint(x: profile(along) * glassRadius, y: glassBase + along * glassLength))
        }
        var glass = Path()
        glass.move(to: CGPoint(x: -side[0].x, y: side[0].y))
        for point in side.dropFirst() { glass.addLine(to: CGPoint(x: -point.x, y: point.y)) }
        for point in side.reversed() { glass.addLine(to: point) }
        glass.closeSubpath()

        let back = socketRadius - 0.6, mouth = socketRadius
        var socket = Path()
        socket.move(to: CGPoint(x: -back + 1.3, y: socketBack))
        socket.addLine(to: CGPoint(x: back - 1.3, y: socketBack))
        socket.addQuadCurve(to: CGPoint(x: back, y: socketBack + 1.3), control: CGPoint(x: back, y: socketBack))
        socket.addLine(to: CGPoint(x: mouth, y: socketMouth))
        socket.addLine(to: CGPoint(x: -mouth, y: socketMouth))
        socket.addLine(to: CGPoint(x: -back, y: socketBack + 1.3))
        socket.addQuadCurve(to: CGPoint(x: -back + 1.3, y: socketBack), control: CGPoint(x: -back, y: socketBack))
        socket.closeSubpath()

        let lipRect = CGRect(x: -socketRadius - 0.55, y: socketMouth - 1.7, width: socketRadius * 2 + 1.1, height: 1.9)
        let collarRect = CGRect(x: -neckRadius - 0.45, y: socketMouth, width: neckRadius * 2 + 0.9, height: collarHeight)
        var mask = socket
        mask.addRect(lipRect)
        mask.addRect(collarRect)

        var leads = Path()
        for side in [-1.0, 1.0] {
            leads.move(to: CGPoint(x: side * 0.8, y: glassBase + 0.4))
            leads.addLine(to: CGPoint(x: side * 2.0, y: filamentY))
        }
        var coil = Path()
        let teeth = 8
        for tooth in 0...teeth {
            let point = CGPoint(x: -2.0 + 4.0 * Double(tooth) / Double(teeth), y: filamentY + (tooth % 2 == 0 ? -0.4 : 0.4))
            if tooth == 0 { coil.move(to: point) } else { coil.addLine(to: point) }
        }
        return Shapes(glass: glass, socket: socket, lip: Path(roundedRect: lipRect, cornerRadius: 0.7), collar: Path(collarRect),
                      socketMask: mask, leads: leads, coil: coil)
    }

    /// A reflection running down the glass on the side `across` points to, hugging the outline.
    private static func streak(across: Double, along: Double, reach: Double) -> Path {
        let side = max(-0.72, min(0.72, across * 0.8))
        let middle = 0.4 + 0.14 * along
        var path = Path()
        let steps = 10
        for step in 0...steps {
            let at = middle + (Double(step) / Double(steps) - 0.5) * reach
            let point = CGPoint(x: side * profile(at) * glassRadius * 0.78, y: glassBase + at * glassLength)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// Shading across a cylinder lit from `across` (-1 left to 1 right), with an optional gloss line.
    private static func cylinder(_ base: PreviewRGB, across: Double, gloss: Double, opacity: Double = 1) -> Gradient {
        let lightX = across * 0.75, lightZ = 0.66
        let halfLength = (lightX * lightX + (lightZ + 1) * (lightZ + 1)).squareRoot()
        let halfX = lightX / halfLength, halfZ = (lightZ + 1) / halfLength
        let stops = (0...14).map { step -> Gradient.Stop in
            let t = Double(step) / 14
            let normalX = t * 2 - 1
            let normalZ = max(0, 1 - normalX * normalX).squareRoot()
            let shade = 0.34 + 0.8 * max(0, normalX * lightX + normalZ * lightZ)
            let shine = pow(max(0, normalX * halfX + normalZ * halfZ), 30) * gloss
            let color = (shade <= 1 ? base.mix(.black, 1 - shade) : base.mix(.white, min(1, shade - 1))).mix(.white, min(1, shine))
            return Gradient.Stop(color: color.color(opacity), location: t)
        }
        return Gradient(stops: stops)
    }

    /// The wire as a twisted pair: its centerline, then the strand lying on top at
    /// each half twist (a run of parallel diagonals, like rope) and a glint on each.
    private static func twist(_ points: [CGPoint]) -> (Path, Path, Path) {
        let count = points.count
        guard count > 2 else { return (Path(), Path(), Path()) }
        var lengths = [0.0]
        var center = Path()
        for index in 0..<count {
            let a = points[index], b = points[(index + 1) % count]
            lengths.append(lengths[index] + hypot(b.x - a.x, b.y - a.y))
            if index == 0 { center.move(to: a) } else { center.addLine(to: a) }
        }
        center.closeSubpath()

        // A whole number of half twists, so the loop closes cleanly.
        let total = lengths[count]
        let turns = max(2, Int((total / 2.5).rounded()))
        let pitch = total / Double(turns)
        var segment = 0
        /// Centerline point and unit normal at `distance` along the loop; distances only ever grow.
        func sample(_ distance: Double) -> (CGPoint, CGVector) {
            let wrapped = min(total, max(0, distance))
            while segment < count - 1, lengths[segment + 1] < wrapped { segment += 1 }
            let a = points[segment], b = points[(segment + 1) % count]
            let span = max(0.0001, lengths[segment + 1] - lengths[segment])
            let t = (wrapped - lengths[segment]) / span
            let dx = (b.x - a.x) / span, dy = (b.y - a.y) / span
            return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), CGVector(dx: -dy, dy: dx))
        }
        var top = Path(), glints = Path()
        let steps = 6
        for turn in 0..<turns {
            for step in 0...steps {
                // The upper strand swings from one side of the pair to the other.
                let phase = Double(step) / Double(steps)
                let (point, normal) = sample((Double(turn) + phase) * pitch)
                let swing = -0.85 * cos(.pi * phase)
                let at = CGPoint(x: point.x + normal.dx * swing, y: point.y + normal.dy * swing)
                if step == 0 { top.move(to: at) } else { top.addLine(to: at) }
                if step == 2 { glints.move(to: CGPoint(x: at.x - 0.2, y: at.y - 0.3)) }
                if step == 3 || step == 4 { glints.addLine(to: CGPoint(x: at.x - 0.2, y: at.y - 0.3)) }
            }
        }
        return (center, top, glints)
    }
}
