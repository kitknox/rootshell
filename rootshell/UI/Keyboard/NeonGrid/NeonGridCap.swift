//
//  NeonGridCap.swift
//  rootshell
//
//  Neon Grid's keys: smoked glass with a neon tube bent around the rim. Drawn on
//  the CPU, because keys can be made while the app is in the background, where
//  the GPU is off limits.
//

#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit

extension TerminalTouchRetroArtwork {
    /// Colors here are Display P3, like the scene behind the keys.
    static let neonSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private static func color(_ c: SIMD3<Float>, _ alpha: CGFloat) -> CGColor {
        CGColor(colorSpace: neonSpace, components: [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), alpha]) ?? UIColor.clear.cgColor
    }
    private static func color(_ c: RGB, _ alpha: CGFloat) -> CGColor {
        color(SIMD3(Float(c.r), Float(c.g), Float(c.b)), alpha)
    }

    /// Light at a distance from a glowing tube, exposed like film: it burns to
    /// white at the core, keeps its color on the shoulder, and thins out slowly.
    private struct Tube {
        let top: SIMD3<Float>
        let bottom: SIMD3<Float>
        let width: Float
        let power: Float
        let halo: Float
        let reach: Float

        func light(_ d: Float) -> Float {
            let x = d / width
            let edge = max(0, 1 - d / reach)
            return power * (3.4 * exp(-x * x * 2.2) + halo * (0.34 * exp(-d / (width * 1.0)) + 0.060 * exp(-d / 2.2)) * edge * edge * (3 - 2 * edge))
        }

        /// Premultiplied color with only as much coverage as it has light, so it adds to what's behind it.
        func exposed(_ d: Float, v: Float) -> (SIMD3<Float>, CGFloat) {
            let l = light(d)
            var c = (top + (bottom - top) * v) * l
            c += SIMD3(0.10, 0.09, 0.10) * max(0, l - 0.9)
            func film(_ x: Float) -> Float {
                let y = 1 - exp(-1.25 * max(0, x))
                return y <= 0.0031308 ? y * 12.92 : 1.055 * pow(y, 1 / 2.4) - 0.055
            }
            let out = SIMD3(film(c.x), film(c.y), film(c.z))
            let alpha = max(out.x, max(out.y, out.z))
            guard alpha > 0.002 else { return (.zero, 0) }
            return (out / alpha, CGFloat(min(1, alpha)))
        }

        /// Nested strokes from the outside in, each replacing the last, trace the falloff exactly.
        private func rings(_ c: CGContext, path: CGPath, v: Float) {
            c.setBlendMode(.copy)
            var d = reach
            while true {
                let (rgb, alpha) = exposed(d, v: v)
                c.addPath(path)
                c.setLineWidth(CGFloat(max(0.12, d * 2)))
                c.setStrokeColor(TerminalTouchRetroArtwork.color(rgb, alpha))
                c.strokePath()
                if d <= 0.06 { break }
                d = max(0.05, d > width * 1.6 ? max(width * 1.6, d * 0.82) : d - 0.17)
            }
        }

        /// The tube in its top color dissolves into the tube in its bottom color.
        func draw(_ c: CGContext, path: CGPath, rect: CGRect) {
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            for (v, from, to) in [(Float(0), 1.0, 0.0), (Float(1), 0.0, 1.0)] {
                c.saveGState()
                c.setBlendMode(.plusLighter)
                c.beginTransparencyLayer(auxiliaryInfo: nil)
                rings(c, path: path, v: v)
                c.setBlendMode(.destinationIn)
                TerminalTouchRetroArtwork.fill(c, [TerminalTouchRetroArtwork.color(RGB.black, from), TerminalTouchRetroArtwork.color(RGB.black, to)],
                                               [0, 1], from: CGPoint(x: 0, y: rect.minY), to: CGPoint(x: 0, y: rect.maxY))
                c.endTransparencyLayer()
                c.restoreGState()
            }
            c.endTransparencyLayer()
        }
    }

    private static func fill(_ c: CGContext, _ colors: [CGColor], _ stops: [CGFloat], from a: CGPoint, to b: CGPoint) {
        guard let gradient = CGGradient(colorsSpace: neonSpace, colors: colors as CFArray, locations: stops) else { return }
        c.drawLinearGradient(gradient, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func pool(_ c: CGContext, _ colors: [CGColor], center: CGPoint, radius: CGSize) {
        guard let gradient = CGGradient(colorsSpace: neonSpace, colors: colors as CFArray, locations: nil), radius.width > 0 else { return }
        c.saveGState()
        c.translateBy(x: center.x, y: center.y)
        c.scaleBy(x: 1, y: radius.height / radius.width)
        c.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius.width, options: [])
        c.restoreGState()
    }

    /// Shadows ignore a bitmap context's transform, so points become pixels here.
    private static func neonShadow(_ c: CGContext, down: CGFloat, blur: CGFloat, color: CGColor) {
        let scale = abs(c.ctm.a)
        c.setShadow(offset: CGSize(width: 0, height: -down * scale), blur: blur * scale, color: color)
    }

    static func neonCap(_ c: CGContext, rect: CGRect, radius: CGFloat, material: Material, role: Role, pressed: Bool) {
        let inset: CGFloat = role == .toolbar ? 1.0 : 1.2
        let rim = rect.insetBy(dx: inset, dy: inset)
        let outline = CGPath(roundedRect: rim, cornerWidth: max(1, radius - inset), cornerHeight: max(1, radius - inset), transform: nil)
        if material.highContrast {
            c.addPath(outline); c.setFillColor(color(material.face, 1)); c.fillPath()
            c.addPath(outline); c.setStrokeColor(color(material.ink, 1)); c.setLineWidth(1.5); c.strokePath()
            return
        }
        if material.selected {
            neonLitPanel(c, outline: outline, rim: rim, material: material)
        } else if material.dark {
            neonNightKey(c, outline: outline, rim: rim, material: material, role: role, pressed: pressed)
        } else {
            neonDayKey(c, outline: outline, rim: rim, material: material, role: role, pressed: pressed)
        }
    }

    // MARK: Night

    private static func neonNightKey(_ c: CGContext, outline: CGPath, rim: CGRect, material: Material, role: Role, pressed: Bool) {
        let accent = material.accent, detail = material.detail
        let smoke = material.face.mix(.black, 0.25)
        let opaque = material.solid || role == .preview
        // Fills dim less than the tube, so a struck key still shows at the lowest setting.
        let fills = CGFloat(0.35 + 0.65 * material.brightness)
        c.saveGState()
        c.addPath(outline); c.clip()
        // Thick through the middle, where the legend is, and clearer at the bevel.
        c.setFillColor(color(smoke, opaque ? 1 : 0.50)); c.fill(rim)
        if !opaque {
            pool(c, [color(smoke, 0.52), color(smoke, 0.42), color(smoke, 0)], center: CGPoint(x: rim.midX, y: rim.midY),
                 radius: CGSize(width: rim.width * 0.72, height: rim.height * 0.72))
        } else {
            fill(c, [color(smoke.mix(accent, 0.20), 1), color(smoke, 1), color(smoke.mix(detail, 0.16), 1)], [0, 0.55, 1],
                 from: CGPoint(x: 0, y: rim.minY), to: CGPoint(x: 0, y: rim.maxY))
        }
        if pressed {
            // The struck tube floods its glass, brightest at the rim so the legend keeps its contrast.
            pool(c, [color(accent.mix(detail, 0.35), 0.44 * fills), color(accent, 0.50 * fills), color(accent.mix(.white, 0.25), 0.66 * fills)],
                 center: CGPoint(x: rim.midX, y: rim.midY), radius: CGSize(width: rim.width * 0.8, height: rim.height * 0.8))
        }
        // Light collects along the foot of the slab.
        pool(c, [color(detail.mix(accent, 0.3), (pressed ? 0.75 : 0.36) * fills), color(detail, (pressed ? 0.3 : 0.11) * fills), color(detail, 0)],
             center: CGPoint(x: rim.midX, y: rim.maxY), radius: CGSize(width: rim.width * 0.62, height: min(16, rim.height * 0.42)))
        c.restoreGState()

        let heavy = role == .preview
        Tube(top: NeonGridLight.linear(accent), bottom: NeonGridLight.linear(detail),
             width: (role == .toolbar ? 0.78 : (heavy ? 1.05 : 0.9)) * (pressed ? 1.25 : 1), power: (pressed ? 2.6 : 1) * Neon.gain(material.brightness, dark: true),
             halo: pressed ? 1.5 : 1, reach: Float(padding + inset(role)))
            .draw(c, path: outline, rect: rim)
        neonGloss(c, rim: rim, strength: (pressed ? 0.5 : (role == .toolbar ? 0.26 : 0.32)) * fills)
    }

    private static func inset(_ role: Role) -> CGFloat { role == .toolbar ? 1.0 : 1.2 }

    /// A crescent of sky caught in the bevel, just inside the tube.
    private static func neonGloss(_ c: CGContext, rim: CGRect, strength: CGFloat) {
        let inner = rim.insetBy(dx: 2.1, dy: 2.1)
        guard inner.width > 8, inner.height > 8 else { return }
        let r = min(7, min(inner.width, inner.height) * 0.28)
        let slab = CGPath(roundedRect: inner, cornerWidth: r, cornerHeight: r, transform: nil)
        c.saveGState()
        c.addPath(slab); c.clip()
        // Everything between the slab's edge and the same edge moved down a little.
        let crescent = CGMutablePath()
        crescent.addPath(slab)
        crescent.addPath(slab, transform: CGAffineTransform(translationX: 0, y: 0.75))
        c.addPath(crescent); c.clip(using: .evenOdd)
        fill(c, [color(RGB.white, strength * 1.7), color(RGB.white, strength * 0.3), color(RGB.white, 0)], [0, 0.3, 0.6],
             from: CGPoint(x: 0, y: inner.minY), to: CGPoint(x: 0, y: inner.maxY))
        c.restoreGState()
        c.saveGState()
        c.addPath(slab); c.clip()
        fill(c, [color(RGB.white, strength * 0.30), color(RGB.white, 0)], [0, 1],
             from: CGPoint(x: 0, y: inner.minY), to: CGPoint(x: 0, y: inner.minY + inner.height * 0.42))
        c.restoreGState()
    }

    // MARK: Day

    private static func neonDayKey(_ c: CGContext, outline: CGPath, rim: CGRect, material: Material, role: Role, pressed: Bool) {
        let accent = material.accent, detail = material.detail
        let opaque = material.solid || role == .preview
        // On a pale floor a tube casts color instead of glowing.
        c.saveGState()
        neonShadow(c, down: pressed ? 0.6 : 2, blur: pressed ? 6 : 5, color: color(accent.mix(detail, 0.6), pressed ? 0.75 : 0.42))
        c.addPath(outline); c.setFillColor(color(material.face, opaque ? 1 : 0.70)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(outline); c.clip()
        fill(c, [color(RGB.white, 0.75), color(RGB.white, 0.16), color(accent.mix(.white, 0.6), 0.20)], [0, 0.5, 1],
             from: CGPoint(x: 0, y: rim.minY), to: CGPoint(x: 0, y: rim.maxY))
        if pressed {
            pool(c, [color(accent.mix(.white, 0.55), 0.7), color(accent.mix(.white, 0.35), 0.55), color(detail.mix(.white, 0.3), 0.5)],
                 center: CGPoint(x: rim.midX, y: rim.midY), radius: CGSize(width: rim.width * 0.8, height: rim.height * 0.8))
        }
        pool(c, [color(detail, pressed ? 0.5 : 0.24), color(detail, 0.07), color(detail, 0)],
             center: CGPoint(x: rim.midX, y: rim.maxY), radius: CGSize(width: rim.width * 0.62, height: min(15, rim.height * 0.4)))
        // The rim tints the glass beside it.
        for (width, alpha) in [(7.0, 0.05), (4.6, 0.09), (3.0, 0.14)] {
            c.addPath(outline); c.setLineWidth(width); c.setStrokeColor(color(accent, pressed ? alpha * 2 : alpha)); c.strokePath()
        }
        c.restoreGState()
        let line: CGFloat = role == .toolbar ? 1.3 : 1.6
        for (width, top, bottom) in [(line, accent, detail),
                                     (line * 0.42, accent.mix(.white, pressed ? 0.85 : 0.6), detail.mix(.white, pressed ? 0.7 : 0.4))] {
            c.saveGState()
            c.addPath(outline); c.setLineWidth(width); c.replacePathWithStrokedPath(); c.clip()
            fill(c, [color(top, 1), color(bottom, 1)], [0, 1], from: CGPoint(x: 0, y: rim.minY), to: CGPoint(x: 0, y: rim.maxY))
            c.restoreGState()
        }
        neonGloss(c, rim: rim, strength: 0.6)
    }

    // MARK: Lit

    /// A held modifier is the whole panel alight, brightest in the middle like a lit sign.
    private static func neonLitPanel(_ c: CGContext, outline: CGPath, rim: CGRect, material: Material) {
        let face = material.face, detail = material.detail, glow = CGFloat(material.brightness)
        c.saveGState()
        neonShadow(c, down: 0, blur: 6, color: color(face, (material.dark ? 0.95 : 0.7) * glow))
        c.addPath(outline); c.setFillColor(color(face, 1)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(outline); c.clip()
        fill(c, [color(face.mix(.white, 0.22), 1), color(face, 1), color(face.mix(detail, 0.72), 1)], [0, 0.45, 1],
             from: CGPoint(x: 0, y: rim.minY), to: CGPoint(x: 0, y: rim.maxY))
        // The legend is dark, so more light behind it only helps.
        pool(c, [color(face.mix(.white, 0.78), 0.95 * glow), color(face.mix(.white, 0.5), 0.55 * glow), color(face, 0)],
             center: CGPoint(x: rim.midX, y: rim.midY), radius: CGSize(width: max(rim.width * 0.5, 14), height: rim.height * 0.62))
        c.restoreGState()
        c.saveGState()
        c.addPath(outline); c.setLineWidth(1.3); c.replacePathWithStrokedPath(); c.clip()
        fill(c, [color(face.mix(.white, 0.9), 1), color(face.mix(.white, 0.55), 1)], [0, 1],
             from: CGPoint(x: 0, y: rim.minY), to: CGPoint(x: 0, y: rim.maxY))
        c.restoreGState()
        neonGloss(c, rim: rim, strength: 0.5)
    }
}
#endif
