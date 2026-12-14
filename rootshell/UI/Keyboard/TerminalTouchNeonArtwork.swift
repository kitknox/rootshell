#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit

/// Neon Grid's surfaces: edge-lit glass keys on a glossy floor under a low sun.
/// The bed is the still scene; the haze sits over the live grid and carries
/// every soft light, so far grid lines dissolve instead of piling up.
extension TerminalTouchRetroArtwork {
    private typealias Brass = TerminalTouchSteampunkArtwork

    /// A typing key as a light source on the floor.
    struct KeyLight: Equatable {
        let rect: CGRect
        let tone: Neon.Tone
        var cacheKey: String { "\(rect.minX),\(rect.minY),\(rect.width),\(rect.height),\(tone.rawValue)" }
    }

    /// Where the sun sits: a wide arc resting on the horizon behind the toolbar.
    struct NeonScene: Equatable {
        let top: CGFloat
        let horizon: CGFloat
        let sun: CGPoint
        let radius: CGFloat
        /// Half the sun's width where it meets the horizon.
        var chord: CGFloat { sqrt(max(0, radius * radius - (sun.y - horizon) * (sun.y - horizon))) }
        /// The part of the sun above the horizon.
        var sunFrame: CGRect {
            CGRect(x: sun.x - radius, y: sun.y - radius, width: radius * 2, height: max(0, horizon - (sun.y - radius)))
        }

        init(rows: [CGRect], size: CGSize) {
            top = max(0, rows.first?.minY ?? 0)
            horizon = TerminalTouchRetroArtwork.neonHorizon(rows: rows, height: size.height)
            let sky = max(1, horizon - top)
            radius = min(size.width * 0.21, sky * 1.7)
            let visible = min(sky * 0.8, radius * 0.62)
            sun = CGPoint(x: size.width / 2, y: horizon + radius - visible)
        }
    }

    // MARK: - Keycaps

    static func neonCap(_ c: CGContext, rect: CGRect, radius: CGFloat, material: Material, role: Role, pressed: Bool) {
        let accent = material.accent, detail = material.detail
        let lit = material.selected
        let line: CGFloat = role == .toolbar ? 1.25 : (role == .preview ? 1.7 : 1.5)
        let inset = line / 2 + 0.25
        let tube = UIBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: max(1, radius - inset))
        let minimum = material.highContrast ? 7.0 : 4.5
        if material.highContrast {
            material.face.ui.setFill(); tube.fill()
            Brass.stroke(c, path: tube, color: material.ink.ui, width: 1.5)
            return
        }
        let glassAlpha: CGFloat = material.solid || role == .preview ? 1 : (material.dark ? 0.8 : 0.84)

        if lit {
            // A held modifier is the whole panel alight, not just its rim.
            c.saveGState()
            c.setShadow(offset: .zero, blur: 6, color: material.face.ui.withAlphaComponent(material.dark ? 0.8 : 0.6).cgColor)
            material.face.ui.setFill(); tube.fill()
            c.restoreGState()
            c.saveGState(); tube.addClip()
            vertical(c, colors: [material.face.lit(toward: .white, amount: 0.34, ink: material.ink, minimum: minimum).ui,
                                 material.face.ui,
                                 material.face.lit(toward: detail, amount: 0.55, ink: material.ink, minimum: minimum).ui],
                     stops: [0, 0.42, 1], rect: rect)
            c.restoreGState()
            Brass.stroke(c, path: tube, color: material.face.mix(.white, 0.6).ui.withAlphaComponent(0.9), width: 1)
            sheen(c, rect: rect, radius: radius, inset: inset + 1.1, strength: 0.5)
            return
        }

        if !material.dark {
            // On a pale floor a tube casts color instead of glowing.
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: pressed ? 1 : 2.5), blur: pressed ? 4 : 6,
                        color: accent.mix(detail, 0.5).ui.withAlphaComponent(pressed ? 0.6 : 0.42).cgColor)
            material.face.ui.withAlphaComponent(glassAlpha).setFill(); tube.fill()
            c.restoreGState()
        }

        // Glass, darker through the middle where the legend sits.
        c.saveGState(); tube.addClip()
        if material.dark {
            vertical(c, colors: [material.face.lit(toward: .white, amount: 0.07, ink: material.ink, minimum: minimum).ui,
                                 material.face.ui,
                                 material.face.lit(toward: detail, amount: 0.14, ink: material.ink, minimum: minimum).ui]
                        .map { $0.withAlphaComponent(glassAlpha) },
                     stops: [0, 0.5, 1], rect: rect)
        } else {
            vertical(c, colors: [material.face.lit(toward: .white, amount: 0.6, ink: material.ink, minimum: minimum).ui,
                                 material.face.lit(toward: detail, amount: 0.07, ink: material.ink, minimum: minimum).ui]
                        .map { $0.withAlphaComponent(glassAlpha) },
                     rect: rect)
        }
        if pressed {
            // A struck key floods with its tube's light, strongest at the rim.
            vertical(c, colors: [accent.ui.withAlphaComponent(material.dark ? 0.30 : 0.20),
                                 accent.mix(detail, 0.5).ui.withAlphaComponent(material.dark ? 0.14 : 0.10),
                                 detail.ui.withAlphaComponent(material.dark ? 0.34 : 0.22)], stops: [0, 0.5, 1], rect: rect)
        }
        // The tube lights the glass from its edge.
        c.setShadow(offset: .zero, blur: pressed ? 11 : 5,
                    color: accent.ui.withAlphaComponent(material.dark ? (pressed ? 1 : 0.42) : (pressed ? 0.6 : 0.22)).cgColor)
        Brass.stroke(c, path: tube, color: accent.ui.withAlphaComponent(material.dark ? (pressed ? 0.9 : 0.5) : 0.4), width: line + 1)
        if pressed {
            Brass.stroke(c, path: tube, color: detail.ui.withAlphaComponent(material.dark ? 0.7 : 0.3), width: line + 1)
        }
        c.restoreGState()
        sheen(c, rect: rect, radius: radius, inset: inset + line / 2 + 0.6, strength: material.dark ? 0.16 : 0.9)

        if material.dark {
            // Bloom: a wide soft halo under a tight bright one.
            for (blur, alpha) in [(6.0, pressed ? 0.9 : 0.36), (2.2, pressed ? 1 : 0.8)] {
                c.saveGState()
                c.setShadow(offset: .zero, blur: blur, color: accent.mix(detail, 0.25).ui.withAlphaComponent(alpha).cgColor)
                Brass.stroke(c, path: tube, color: accent.ui, width: line)
                c.restoreGState()
            }
        }
        gradientStroke(c, path: tube, width: line, colors: [accent.ui, detail.ui], rect: rect)
        // The hot core of the tube, brightest where the light catches it from above.
        let core: RGB = material.dark ? .white : accent.mix(.white, 0.5)
        gradientStroke(c, path: tube, width: line * (pressed ? 0.62 : 0.4),
                       colors: [accent.mix(core, pressed ? 0.95 : 0.85).ui.withAlphaComponent(material.dark ? 0.95 : 0.7),
                                detail.mix(core, pressed ? 0.8 : 0.45).ui.withAlphaComponent(material.dark ? 0.75 : 0.45)],
                       rect: rect)
    }

    /// A soft highlight across the top of the glass and a hairline along its upper edge.
    private static func sheen(_ c: CGContext, rect: CGRect, radius: CGFloat, inset: CGFloat, strength: CGFloat) {
        let inner = rect.insetBy(dx: inset, dy: inset)
        guard inner.width > 4, inner.height > 4 else { return }
        let r = max(1, radius - inset)
        c.saveGState()
        UIBezierPath(roundedRect: inner, cornerRadius: r).addClip()
        let wash = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: inner.height * 0.5)
        c.clip(to: wash)
        vertical(c, colors: [UIColor.white.withAlphaComponent(0.32 * strength), UIColor.white.withAlphaComponent(0.06 * strength),
                             UIColor.white.withAlphaComponent(0)], stops: [0, 0.45, 1], rect: wash)
        c.restoreGState()
        // The hairline fades out before the corners so it reads as a reflection, not a second outline.
        let y = inner.minY + 0.35
        let colors = [UIColor.white.withAlphaComponent(0), UIColor.white.withAlphaComponent(min(1, 1.5 * strength)),
                      UIColor.white.withAlphaComponent(0)]
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray,
                                        locations: [0, 0.5, 1]) else { return }
        c.saveGState()
        c.clip(to: CGRect(x: inner.minX + r * 0.7, y: y - 0.3, width: inner.width - r * 1.4, height: 0.6))
        c.drawLinearGradient(gradient, start: CGPoint(x: inner.minX + r * 0.7, y: y), end: CGPoint(x: inner.maxX - r * 0.7, y: y),
                             options: [])
        c.restoreGState()
    }

    private static func gradientStroke(_ c: CGContext, path: UIBezierPath, width: CGFloat, colors: [UIColor], rect: CGRect) {
        c.saveGState()
        c.addPath(path.cgPath); c.setLineWidth(width); c.replacePathWithStrokedPath(); c.clip()
        vertical(c, colors: colors, rect: rect)
        c.restoreGState()
    }

    // MARK: - Bed

    /// Sky, stars, ridgelines, the sun and the bare floor. Nothing here moves.
    static func neonBed(_ c: CGContext, size: CGSize, scale: CGFloat, rows: [CGRect], theme: Theme, alpha: CGFloat,
                        highContrast: Bool) {
        let dark = theme.dark
        let scene = NeonScene(rows: rows, size: size)
        let horizon = scene.horizon
        let sky = CGRect(x: 0, y: scene.top, width: size.width, height: max(1, horizon - scene.top))
        let floorRect = CGRect(x: 0, y: horizon, width: size.width, height: max(0, size.height - horizon))
        let floor = neonFloor(theme)

        c.saveGState(); c.clip(to: sky)
        // Night on dark themes, a pastel dusk on light ones; both warm toward the horizon.
        // The top edge starts at the terminal's own color, so the sky rises out of it without a seam.
        let colors = dark
            ? [theme.base, theme.base.mix(RGB(0.02, 0.012, 0.07), 0.84), RGB(0.085, 0.03, 0.20), RGB(0.30, 0.06, 0.37), RGB(0.60, 0.13, 0.42)]
            : [theme.base, theme.base.mix(RGB(0.74, 0.83, 1.0), 0.75), RGB(0.92, 0.84, 0.99), RGB(1.0, 0.81, 0.89), RGB(1.0, 0.74, 0.76)]
        vertical(c, colors: colors.map { $0.ui.withAlphaComponent(alpha) }, stops: [0, 0.3, 0.6, 0.86, 1], rect: sky)
        if !highContrast {
            if dark { neonStars(c, sky: sky, scene: scene) }
            // The sun's bloom, squashed along the horizon.
            c.saveGState()
            c.translateBy(x: scene.sun.x, y: horizon); c.scaleBy(x: 1.9, y: 1)
            radial(c, center: .zero, radius: sky.height * 1.25,
                   colors: dark ? [RGB(1.0, 0.50, 0.45).ui.withAlphaComponent(0.55), RGB(0.95, 0.22, 0.58).ui.withAlphaComponent(0.2),
                                   UIColor.clear]
                       : [RGB(1.0, 0.93, 0.80).ui.withAlphaComponent(0.85), RGB(1.0, 0.85, 0.82).ui.withAlphaComponent(0.3),
                          UIColor.white.withAlphaComponent(0)])
            c.restoreGState()
            neonRidge(c, sky: sky, scene: scene, seed: 0x51F1_5EED, height: 0.62, step: 9,
                      fill: dark ? RGB(0.24, 0.07, 0.36) : RGB(0.86, 0.76, 0.96),
                      rim: (dark ? RGB(1.0, 0.45, 0.80) : RGB(1, 1, 1)).ui.withAlphaComponent(dark ? 0.28 : 0.7))
            neonRidge(c, sky: sky, scene: scene, seed: 0x0BAD_CAFE, height: 0.34, step: 6,
                      fill: dark ? RGB(0.055, 0.02, 0.12) : RGB(0.72, 0.64, 0.92),
                      rim: (dark ? RGB(0.75, 0.40, 1.0) : RGB(1, 1, 1)).ui.withAlphaComponent(dark ? 0.4 : 0.6))
        }
        c.restoreGState()

        guard floorRect.height > 0 else { return }
        c.saveGState(); c.clip(to: floorRect)
        if highContrast {
            Brass.fill(c, rect: floorRect, radius: 0, color: floor.ui.withAlphaComponent(alpha))
        } else {
            let glow: RGB = dark ? RGB(0.30, 0.07, 0.36) : RGB(1.0, 0.86, 0.92)
            vertical(c, colors: [floor.mix(glow, dark ? 0.3 : 0.7), floor, floor.mix(dark ? .black : RGB(0.90, 0.88, 1.0), dark ? 0.3 : 0.5)]
                        .map { $0.ui.withAlphaComponent(alpha) }, stops: [0, 0.4, 1], rect: floorRect)
        }
        c.restoreGState()
        guard !highContrast, let grain = neonGrain(scale: scale)?.cgImage else { return }
        // Grain keeps the long dark gradients from banding.
        c.saveGState(); c.clip(to: CGRect(origin: .zero, size: size))
        c.setAlpha(dark ? 0.5 : 0.3)
        c.draw(grain, in: CGRect(x: 0, y: 0, width: 64, height: 64), byTiling: true)
        c.restoreGState()
    }

    static func neonFloor(_ theme: Theme) -> RGB {
        theme.base.mix(theme.dark ? RGB(0.03, 0.014, 0.075) : RGB(0.965, 0.94, 1.0), theme.dark ? 0.8 : 0.72)
    }

    private struct Random {
        var seed: UInt32
        mutating func next() -> CGFloat {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return CGFloat(seed >> 16 & 0xFFFF) / 65535
        }
    }

    private static func neonGrain(scale: CGFloat) -> UIImage? {
        image("neon-grain", size: CGSize(width: 64, height: 64), scale: scale) { c in
            var random = Random(seed: 0x9E37_79B9)
            let pixel = 1 / scale
            for _ in 0..<Int(64 * 64 * scale * scale / 5) {
                let x = floor(random.next() * 64 * scale) * pixel, y = floor(random.next() * 64 * scale) * pixel
                let value = random.next()
                c.setFillColor((value < 0.5 ? UIColor.black : UIColor.white).withAlphaComponent(0.03 + abs(value - 0.5) * 0.08).cgColor)
                c.fill(CGRect(x: x, y: y, width: pixel, height: pixel))
            }
        }
    }

    /// Sparse and uneven, thinning toward the horizon; a few carry a glint.
    private static func neonStars(_ c: CGContext, sky: CGRect, scene: NeonScene) {
        var random = Random(seed: 0x2545_F491)
        for index in 0..<Int(sky.width * sky.height / 230) {
            let x = sky.minX + random.next() * sky.width
            let depth = pow(random.next(), 1.7)
            // Below the strip where the sky is still the terminal's color.
            let y = sky.minY + sky.height * (0.2 + depth * 0.62)
            let size = 0.3 + pow(random.next(), 3) * 0.45
            let tint = random.next()
            guard hypot(x - scene.sun.x, y - scene.sun.y) > scene.radius * 1.12 else { continue }
            let color: RGB = tint < 0.2 ? RGB(0.75, 0.90, 1.0) : (tint > 0.82 ? RGB(1.0, 0.80, 0.92) : .white)
            let alpha = (0.3 + random.next() * 0.6) * (1 - depth * 0.75)
            c.setFillColor(color.ui.withAlphaComponent(alpha).cgColor)
            c.fillEllipse(in: CGRect(x: x - size, y: y - size, width: size * 2, height: size * 2))
            guard index % 19 == 7, depth < 0.5 else { continue }
            let reach = 2.2 + size * 1.5
            for (dx, dy) in [(reach, CGFloat(0)), (CGFloat(0), reach)] {
                Brass.line(c, from: CGPoint(x: x - dx, y: y - dy), to: CGPoint(x: x + dx, y: y + dy),
                           color: color.ui.withAlphaComponent(alpha * 0.55), width: 0.35)
            }
        }
    }

    /// A faceted ridgeline that rises away from the sun, with a lit upper edge.
    private static func neonRidge(_ c: CGContext, sky: CGRect, scene: NeonScene, seed: UInt32, height: CGFloat, step: CGFloat,
                                  fill: RGB, rim: UIColor) {
        var random = Random(seed: seed)
        let phases = (0..<3).map { _ in random.next() }
        func triangle(_ t: CGFloat) -> CGFloat { 1 - abs(2 * (t - floor(t)) - 1) }
        func peak(_ x: CGFloat) -> CGFloat {
            let away = abs(x - scene.sun.x) - scene.chord * 1.04
            let envelope = min(1, max(0, away / max(1, sky.width * 0.26)))
            let shape = 0.5 * triangle(x / 71 + phases[0]) + 0.32 * triangle(x / 29 + phases[1]) + 0.18 * triangle(x / 13 + phases[2])
            return sky.height * height * envelope * envelope * (3 - 2 * envelope) * (0.35 + 0.65 * shape)
        }
        let outline = UIBezierPath(), crest = UIBezierPath()
        outline.move(to: CGPoint(x: sky.minX, y: sky.maxY))
        var x = sky.minX
        while x < sky.maxX + step {
            // Jitter the facets so the ridge never reads as a regular zigzag.
            let jitter = (random.next() - 0.5) * step * 0.6
            let px = min(sky.maxX, max(sky.minX, x + (x == sky.minX ? 0 : jitter)))
            let point = CGPoint(x: px, y: sky.maxY - peak(px))
            outline.addLine(to: point)
            if crest.isEmpty { crest.move(to: point) } else { crest.addLine(to: point) }
            x += step
        }
        outline.addLine(to: CGPoint(x: sky.maxX, y: sky.maxY)); outline.close()
        fill.ui.setFill(); outline.fill()
        c.saveGState(); outline.addClip()
        // Haze at the foot of the ridge sets it back from the floor.
        vertical(c, colors: [UIColor.clear, fill.mix(RGB(0.95, 0.30, 0.60), 0.35).ui.withAlphaComponent(0.55)],
                 rect: CGRect(x: sky.minX, y: sky.maxY - sky.height * height * 0.5, width: sky.width, height: sky.height * height * 0.5))
        c.restoreGState()
        Brass.stroke(c, path: crest, color: rim, width: 0.5)
    }

    /// The sun's face above the horizon, unslit; the backdrop masks the slits so they can drift.
    static func neonSun(scale: CGFloat, scene: NeonScene, dark: Bool) -> UIImage? {
        let frame = scene.sunFrame
        guard scene.radius > 6, frame.height > 3 else { return nil }
        return image("neon-sun/\(scene.radius)/\(frame.height)/\(dark)", size: frame.size, scale: scale) { c in
            let center = CGPoint(x: scene.radius, y: scene.radius)
            UIBezierPath(arcCenter: center, radius: scene.radius, startAngle: 0, endAngle: .pi * 2, clockwise: true).addClip()
            vertical(c, colors: dark ? [RGB(1.0, 0.82, 0.40).ui, RGB(1.0, 0.50, 0.36).ui, RGB(0.98, 0.22, 0.54).ui]
                         : [RGB(1.0, 0.97, 0.84).ui, RGB(1.0, 0.80, 0.66).ui, RGB(1.0, 0.60, 0.70).ui],
                     stops: [0, 0.5, 1], rect: CGRect(origin: .zero, size: frame.size))
            // A brighter limb along the top edge, as if lit from behind.
            let limb = UIBezierPath(arcCenter: center, radius: scene.radius - 0.5, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            Brass.stroke(c, path: limb, color: UIColor.white.withAlphaComponent(dark ? 0.5 : 0.8), width: 1)
        }
    }

    /// The lit bands of the sun, in `sunFrame` coordinates. Slits open thin under
    /// the crown and widen as they sink to the horizon; `phase` in 0..<1 loops.
    static func neonSunBands(scene: NeonScene, phase: Double) -> CGPath {
        let frame = scene.sunFrame
        let path = UIBezierPath(rect: CGRect(origin: .zero, size: frame.size))
        let crown = frame.height * 0.42, span = frame.height - crown
        let count = max(3, Int((span / 4.2).rounded()))
        for index in 0..<count {
            let u = (CGFloat(index) + CGFloat(phase - phase.rounded(.down))) / CGFloat(count)
            let thickness = span / CGFloat(count) * 0.74 * u
            guard thickness > 0.2 else { continue }
            path.append(UIBezierPath(rect: CGRect(x: 0, y: crown + span * u, width: frame.width, height: thickness)))
        }
        path.usesEvenOddFillRule = true
        return path.cgPath
    }

    // MARK: - Haze

    /// Everything soft that lies over the grid: distance haze, the horizon's glow,
    /// the sun's reflection, each key's light on the floor, and the vignette.
    /// Drawn at 1x; none of it has an edge.
    static func neonHaze(size: CGSize, rows: [CGRect], keys: [KeyLight], theme: Theme, solid: Bool) -> UIImage? {
        let geometry = rows.map { "\($0.minX),\($0.minY),\($0.width),\($0.height)" }.joined(separator: ";")
        let lights = keys.map(\.cacheKey).joined(separator: ";")
        return image("neon-haze/\(geometry)/\(lights)/\(theme.cacheKey)/\(solid)", size: size, scale: 1) { c in
            let dark = theme.dark
            let scene = NeonScene(rows: rows, size: size)
            let horizon = scene.horizon
            let depth = size.height - horizon
            guard depth > 1 else { return }
            let floorRect = CGRect(x: 0, y: horizon, width: size.width, height: depth)
            let floor = neonFloor(theme).mix(dark ? RGB(0.30, 0.07, 0.36) : RGB(1.0, 0.86, 0.92), dark ? 0.3 : 0.7)
            c.saveGState(); c.clip(to: floorRect)
            // Far grid lines dissolve into the air instead of crowding the horizon.
            vertical(c, colors: [floor.ui, floor.ui.withAlphaComponent(0.72), floor.ui.withAlphaComponent(0.25), floor.ui.withAlphaComponent(0)],
                     stops: [0, 0.3, 0.68, 1], rect: CGRect(x: 0, y: horizon, width: size.width, height: min(depth, max(26, depth * 0.34))))
            let pink = Neon.pink(dark: dark)
            vertical(c, colors: [pink.ui.withAlphaComponent(dark ? 0.34 : 0.2), pink.ui.withAlphaComponent(dark ? 0.08 : 0.05),
                                 pink.ui.withAlphaComponent(0)],
                     stops: [0, 0.4, 1], rect: CGRect(x: 0, y: horizon, width: size.width, height: min(depth, 30)))
            // The sun on a glossy floor: a warm column that fades toward the viewer.
            c.saveGState()
            c.translateBy(x: scene.sun.x, y: horizon)
            c.scaleBy(x: max(0.2, scene.chord * 1.25 / max(1, depth * 0.62)), y: 1)
            radial(c, center: .zero, radius: depth * 0.62,
                   colors: dark ? [RGB(1.0, 0.62, 0.42).ui.withAlphaComponent(0.5), RGB(1.0, 0.30, 0.55).ui.withAlphaComponent(0.16),
                                   UIColor.clear]
                       : [RGB(1.0, 0.90, 0.72).ui.withAlphaComponent(0.8), RGB(1.0, 0.80, 0.84).ui.withAlphaComponent(0.3),
                          UIColor.white.withAlphaComponent(0)])
            c.restoreGState()

            // Each key throws its tube's color on the floor just below it.
            for key in keys where key.rect.width > 6 && key.rect.height > 6 && key.rect.maxY > horizon {
                let tube = Neon.tube(key.tone, dark: dark)
                let radius = min(9, min(key.rect.width, key.rect.height) * 0.3)
                let shape = UIBezierPath(roundedRect: key.rect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: radius)
                c.saveGState()
                let outside = UIBezierPath(rect: floorRect)
                outside.append(UIBezierPath(roundedRect: key.rect, cornerRadius: radius))
                outside.usesEvenOddFillRule = true
                outside.addClip()
                c.setShadow(offset: CGSize(width: 0, height: dark ? 5 : 4), blur: dark ? 8 : 9,
                            color: tube.top.mix(tube.bottom, 0.6).ui.withAlphaComponent(dark ? 0.32 : 0.2).cgColor)
                UIColor.black.setFill(); shape.fill()
                c.restoreGState()
            }

            if dark {
                // Light falls off toward the sides and the near edge.
                let edge = UIColor.black.withAlphaComponent(0.42), clear = UIColor.black.withAlphaComponent(0)
                if let sides = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                          colors: [edge, clear, clear, edge].map(\.cgColor) as CFArray, locations: [0, 0.2, 0.8, 1]) {
                    c.drawLinearGradient(sides, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size.width, y: 0), options: [])
                }
                vertical(c, colors: [clear, clear, UIColor.black.withAlphaComponent(0.4)], stops: [0, 0.62, 1], rect: floorRect)
            }
            c.restoreGState()
        }
    }

    /// The anamorphic streak where the sun meets the horizon. Typing brightens it.
    static func neonFlare(scale: CGFloat, dark: Bool) -> UIImage? {
        image("neon-flare/\(dark)", size: CGSize(width: 96, height: 12), scale: scale) { c in
            c.translateBy(x: 48, y: 6); c.scaleBy(x: 1, y: 0.125)
            radial(c, center: .zero, radius: 48,
                   colors: dark ? [UIColor.white.withAlphaComponent(0.95), RGB(1.0, 0.72, 0.62).ui.withAlphaComponent(0.6),
                                   RGB(1.0, 0.35, 0.70).ui.withAlphaComponent(0.2), UIColor.clear]
                       : [UIColor.white, UIColor.white.withAlphaComponent(0.7), RGB(1.0, 0.80, 0.86).ui.withAlphaComponent(0.3),
                          UIColor.white.withAlphaComponent(0)])
        }
    }
}
#endif
