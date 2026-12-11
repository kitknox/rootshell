//
//  HolidayLightsPainter.swift
//  rootshell
//
//  The strand and the outer surface of the glass are static layers.
//  HolidayLightsPainter+Light draws the changing light between them.
//

import SwiftUI

nonisolated struct HolidayLightsPainter {
    let string: HolidayLightString
    /// A light surface behind the logo.
    let onLight: Bool

    let shapes: Shapes
    let frames: [Frame]
    private let wirePath: Path
    private let wireBack: Path
    private let wireFront: Path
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
        /// Exposed cable on both sides of this socket, facing the lamp.
        let wireRim: Path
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
        let spill: GraphicsContext.Shading
        let glint: Path
        let socket: GraphicsContext.Shading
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
    static let collarHeight = 2.0
    static let glassBase = socketMouth + 1.8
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
        (wirePath, wireBack, wireFront, wireGlints) = Self.twist(string.wire)
        let exposedWire = wireFront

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
            let center = place(index, Self.glassMiddle)
            let wireRim = Self.wireReflection(exposedWire, anchor: bulb.anchor, light: center)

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
                // Follow the curvature on the side facing this neighbor.
                // Keep the image of its filament just inside the absorbing rim.
                let along = 0.42 + 0.23 * dy / distance
                let side = dx < 0 ? -0.72 : 0.72
                let glass = CGPoint(x: side * Self.profile(along) * Self.glassRadius,
                                    y: Self.glassBase + along * Self.glassLength)
                let socket = CGPoint(x: dx / distance * Self.socketRadius, y: Self.socketMouth - 2.5)
                let tint = string.bulbs[other].hue.lit
                let fade = Gradient(colors: [tint.color(), tint.color(0)])
                return Kiss(from: other,
                            spill: .radialGradient(fade, center: glass, startRadius: 0, endRadius: 7),
                            glint: Self.reflection(position: side, width: 0.23, start: along - 0.16, end: along + 0.16),
                            socket: .radialGradient(fade, center: socket, startRadius: 0, endRadius: 6))
            }
            let spokes = 17
            let dips = (0..<spokes).map { 0.36 * HolidayLightString.noise(index, 40 + $0) }
            let rays = Gradient(stops: (0...spokes).map { spoke in
                Gradient.Stop(color: .black.opacity(dips[spoke % spokes]), location: Double(spoke) / Double(spokes))
            })
            return Frame(transform: transform, center: center, filament: place(index, Self.filamentY), lightAcross: across,
                         socket: shapes.socket.applying(transform), glass: shapes.glass.applying(transform), wireRim: wireRim,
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
                shadow.stroke(wirePath, with: .color(dark), lineWidth: 3.2)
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
        // Round insulation with a dark seam at the crossing and a narrow
        // reflection on the side facing the room light.
        func strand(_ path: Path, color: PreviewRGB) {
            context.stroke(path, with: .color(color.mix(.black, 0.83).color()),
                           style: StrokeStyle(lineWidth: 2.05, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(color.color()),
                           style: StrokeStyle(lineWidth: 1.46, lineCap: .round, lineJoin: .round))
            var sheen = context
            sheen.translateBy(x: Self.roomLight.dx * 0.4, y: Self.roomLight.dy * 0.4)
            sheen.stroke(path, with: .color(color.mix(.white, 0.27).color(0.72)), lineWidth: 0.55)
        }
        strand(wireBack, color: Self.wireGreen.mix(.black, 0.44))
        strand(wireFront, color: Self.wireGreen)
        context.stroke(wireGlints, with: .color(.white.opacity(0.44)), style: StrokeStyle(lineWidth: 0.35, lineCap: .round))
    }

    private func drawSocket(_ context: GraphicsContext, _ frame: Frame) {
        let radius = Self.socketRadius
        // Contact shadow where the socket grips the two wires.
        let contact = CGRect(x: -radius - 2, y: -3.5, width: 2 * radius + 4, height: 7)
        context.fill(Path(ellipseIn: contact), with: .radialGradient(Gradient(colors: [.black.opacity(0.84), .clear]),
                                                                   center: .zero, startRadius: radius - 1, endRadius: radius + 2))
        let left = CGPoint(x: -radius, y: 0), right = CGPoint(x: radius, y: 0)
        context.fill(shapes.socket, with: .linearGradient(Self.cylinder(Self.socketGreen, across: frame.lightAcross, gloss: 0.5),
                                                          startPoint: left, endPoint: right))
        // Darker toward the wire, where the bulb above shades it.
        let shade = Gradient(colors: [.black.opacity(0.3), .black.opacity(0.04)])
        context.fill(shapes.socket, with: .linearGradient(shade, startPoint: CGPoint(x: 0, y: Self.socketBack),
                                                          endPoint: CGPoint(x: 0, y: Self.socketMouth)))
        // The rolled edges of each grip ridge catch a thin line of light.
        for ridge in 0..<3 {
            let y = 0.1 + Double(ridge) * 1.5
            let inset = radius - 0.4
            let groove = Path {
                $0.move(to: CGPoint(x: -inset, y: y))
                $0.addQuadCurve(to: CGPoint(x: inset, y: y), control: CGPoint(x: 0, y: y + 1.25))
            }
            context.stroke(groove, with: .color(.black.opacity(0.68)), lineWidth: 0.7)
            var edge = context
            edge.translateBy(x: 0, y: 0.53)
            edge.stroke(groove, with: .color(.white.opacity(0.24)), lineWidth: 0.35)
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
        let seam = Path { path in
            path.move(to: CGPoint(x: -collarRadius, y: Self.socketMouth + 0.55))
            path.addLine(to: CGPoint(x: collarRadius, y: Self.socketMouth + 1.32))
        }
        context.stroke(seam, with: .color(.black.opacity(0.75)), lineWidth: 0.52)
        context.stroke(shapes.collar, with: .color(.black.opacity(0.65)), lineWidth: 0.35)
    }

    /// Unlit glass: dark tinted, see-through at the middle, catching the room's light along one side.
    private func drawGlass(_ context: GraphicsContext, _ bulb: HolidayBulb, _ frame: Frame) {
        let radius = Self.glassRadius
        let tint = bulb.hue.glass
        var inside = context
        inside.clip(to: shapes.glass)
        inside.fill(shapes.glass, with: .linearGradient(Self.cylinder(tint, across: frame.lightAcross, gloss: 0, opacity: 0.9),
                                                        startPoint: CGPoint(x: -radius, y: 0), endPoint: CGPoint(x: radius, y: 0)))
        let through = Gradient(colors: [tint.mix(.white, 0.42).color(0.42), tint.color(0)])
        inside.fill(shapes.glass, with: .radialGradient(through, center: CGPoint(x: 0, y: Self.glassMiddle),
                                                       startRadius: 0, endRadius: radius))
    }

    /// The outside of the glass sees the same room even when the lamp is
    /// hot. Composite this surface once above the variable filament light.
    func drawReflections(_ context: inout GraphicsContext, size: CGSize) {
        let unit = size.width / HolidayLightString.side
        context.scaleBy(x: unit, y: unit)
        for (bulb, frame) in zip(string.bulbs, frames) {
            var glass = context
            glass.concatenate(frame.transform)
            glass.clip(to: shapes.glass)
            let tint = bulb.hue.lit
            // A longer optical path through the curved wall absorbs more
            // light at the rim. Inside it the opposite wall reflects a fine arc.
            var rim = glass
            rim.addFilter(.blur(radius: 0.95))
            rim.stroke(shapes.glass, with: .color(tint.mix(.black, 0.79).color(0.66)), lineWidth: 2.8)
            glass.stroke(shapes.glass, with: .color(tint.mix(.white, 0.55).color(0.44)), lineWidth: 0.54)
            let neck = CGPoint(x: 0, y: Self.glassBase)
            let shade = Gradient(colors: [.black.opacity(0.54), .clear])
            glass.fill(shapes.glass, with: .linearGradient(shade, startPoint: neck,
                                                          endPoint: CGPoint(x: 0, y: neck.y + 3.4)))

            let side = frame.lightAcross < 0 ? -1.0 : 1.0
            let along = Self.roomLight.dx * cos(bulb.angle) + Self.roomLight.dy * sin(bulb.angle)
            let offset = 0.12 * along
            let x = side * 0.39 + frame.lightAcross * 0.26
            // The window and its bright edge pinch in toward the tip.
            func reflection(_ position: Double, _ width: Double, _ start: Double, _ end: Double, _ color: Color) {
                let path = Self.reflection(position: position, width: width, start: start, end: end)
                glass.fill(path, with: .color(color))
            }
            reflection(x, 0.40, 0.18 + offset, 0.74 + offset, .white.opacity(0.16))
            reflection(x, 0.18, 0.22 + offset, 0.46 + offset, .white.opacity(0.90))
            reflection(x, 0.12, 0.49 + offset, 0.69 + offset, .white.opacity(0.68))
            reflection(-side * 0.77, 0.12, 0.19, 0.81, tint.mix(.white, 0.70).color(0.40))
            reflection(-side * 0.44, 0.22, 0.76, 0.93, .white.opacity(0.53))
        }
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
        return pow(max(0, 1 - pow(taper, 1.65)), 0.62)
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
        let teeth = 12
        for tooth in 0...teeth {
            let t = Double(tooth) / Double(teeth)
            let point = CGPoint(x: -2 + 4 * t, y: filamentY + sin(.pi * t) * 1.3 + (tooth % 2 == 0 ? -0.24 : 0.24))
            if tooth == 0 { coil.move(to: point) } else { coil.addLine(to: point) }
        }
        return Shapes(glass: glass, socket: socket, lip: Path(roundedRect: lipRect, cornerRadius: 0.7), collar: Path(collarRect),
                      socketMask: mask, leads: leads, coil: coil)
    }

    /// Project a reflected strip onto the changing width of the bulb.
    private static func reflection(position: Double, width: Double, start: Double, end: Double) -> Path {
        var path = Path()
        let steps = 12
        for step in 0...steps * 2 {
            let t = Double(min(step, steps * 2 - step)) / Double(steps)
            let at = start + t * (end - start)
            let half = width * 0.5 * pow(sin(.pi * t), 0.4)
            let x = (position + (step < steps ? half : -half)) * profile(at) * glassRadius
            let point = CGPoint(x: x, y: glassBase + at * glassLength)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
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

    /// Follow the side of the cable that catches the lamp's light. Skip
    /// the part hidden by the socket and stop short of the next socket.
    private static func wireReflection(_ front: Path, anchor: CGPoint, light: CGPoint) -> Path {
        var path = Path()
        var drawing = false
        front.forEach { element in
            let point: CGPoint
            switch element {
            case .move(let start):
                drawing = false
                point = start
            case .line(let next):
                point = next
            default: return
            }
            let distance = hypot(point.x - anchor.x, point.y - anchor.y)
            guard (4.5...19).contains(distance) else {
                drawing = false
                return
            }
            let dx = light.x - point.x, dy = light.y - point.y
            let scale = 0.48 / max(1, hypot(dx, dy))
            let edge = CGPoint(x: point.x + dx * scale, y: point.y + dy * scale)
            if drawing { path.addLine(to: edge) } else { path.move(to: edge) }
            drawing = true
        }
        return path
    }

    /// Project both sides of a twisted pair along the wire's arc length.
    private static func twist(_ points: [CGPoint]) -> (Path, Path, Path, Path) {
        let count = points.count
        guard count > 2 else { return (Path(), Path(), Path(), Path()) }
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
        let turns = max(2, Int((total / 5.2).rounded()))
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
        var back = Path(), top = Path(), glints = Path()
        let steps = 6
        for turn in 0..<turns {
            for step in 0...steps {
                // The upper strand swings from one side of the pair to the other.
                let phase = Double(step) / Double(steps)
                let (point, normal) = sample((Double(turn) + phase) * pitch)
                let swing = -0.92 * cos(.pi * phase)
                let under = CGPoint(x: point.x - normal.dx * swing, y: point.y - normal.dy * swing)
                if step == 0 { back.move(to: under) } else { back.addLine(to: under) }
                let at = CGPoint(x: point.x + normal.dx * swing, y: point.y + normal.dy * swing)
                if step == 0 { top.move(to: at) } else { top.addLine(to: at) }
                if step == 2 { glints.move(to: CGPoint(x: at.x - 0.2, y: at.y - 0.3)) }
                if step == 3 || step == 4 { glints.addLine(to: CGPoint(x: at.x - 0.2, y: at.y - 0.3)) }
            }
        }
        return (center, back, top, glints)
    }
}
