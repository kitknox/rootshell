#if !os(visionOS) && !targetEnvironment(macCatalyst)
import UIKit

/// The Mechanical style's surfaces: low keycaps standing in openings milled
/// through a metal deck, all in the terminal theme's own colors. Rendered once
/// by `MechanicalKeyboard.metal` and cached; typing only moves them.
@MainActor
enum MechanicalArtwork {
    typealias RGB = TerminalTouchSteampunkMechanics.RGB
    typealias Job = TerminalTouchBakedSurface.Job

    enum Tone: Int { case letter, utility, accent }

    /// The preferred color, moved only as far as it takes to read, so it keeps the theme's hue.
    fileprivate static func separated(_ preferred: RGB, from face: RGB, minimum: Double) -> RGB {
        guard preferred.contrast(face) < minimum else { return preferred }
        let end: RGB = face.contrast(.black) >= face.contrast(.white) ? .black : .white
        var low = 0.0, high = 1.0
        for _ in 0..<12 {
            let middle = (low + high) / 2
            if preferred.mix(end, middle).contrast(face) >= minimum { high = middle } else { low = middle }
        }
        return preferred.mix(end, high)
    }

    /// The theme's surfaces as plastic and metal.
    struct Theme: Equatable {
        let dark: Bool
        let base: RGB
        let ink: RGB
        let accent: RGB

        init(palette: TerminalTouchKeyboardPalette?, traits: UITraitCollection) {
            if let palette {
                dark = !palette.isLight
                base = RGB(palette.background, traits: traits)
                ink = RGB(palette.toolbarInk, traits: traits)
                accent = RGB(palette.accent, traits: traits)
            } else {
                dark = traits.userInterfaceStyle == .dark
                base = RGB(TerminalTouchKeyboardAppearance.background, traits: traits)
                ink = RGB(.label, traits: traits)
                accent = RGB(.systemBlue, traits: traits)
            }
        }

        func plastic(_ tone: Tone) -> RGB {
            switch tone {
            case .letter: dark ? separated(base.mix(ink, 0.18), from: metal, minimum: 1.35) : base.mix(.white, 0.62).mix(ink, 0.03)
            case .utility: dark ? separated(base.mix(ink, 0.10), from: metal, minimum: 1.12) : plastic(.letter).mix(metal, 0.42)
            // A dyed cap is never as bright as a lit one.
            case .accent: accent.mix(base, dark ? 0.26 : 0.14)
            }
        }
        var metal: RGB { dark ? base.mix(.black, 0.12).mix(ink, 0.04) : base.mix(ink, 0.24) }
        var floor: RGB { dark ? base.mix(.black, 0.82) : base.mix(ink, 0.72) }
        /// The lamp under a key: a modifier that is on, or any key as it goes down.
        var lamp: RGB { dark ? accent.mix(.white, 0.10) : accent }
        var cacheKey: String { "\(dark)/\(base.cacheKey)/\(ink.cacheKey)/\(accent.cacheKey)" }
    }

    struct Material: Equatable {
        let face: RGB
        let ink: RGB
        let lamp: RGB
        let dark: Bool
        let lit: Bool
        let highContrast: Bool
        var cacheKey: String { "\(face.cacheKey)/\(lamp.cacheKey)/\(dark)/\(lit)" }

        init(_ theme: Theme, tone: Tone, lit: Bool = false, highContrast: Bool = false) {
            self.lit = lit; self.highContrast = highContrast
            dark = theme.dark; lamp = theme.lamp
            let color = lit ? theme.lamp : theme.plastic(tone), minimum = highContrast ? 7 : 4.5
            let colored = lit || tone == .accent
            // A color that nearly carries white, such as the system blue, is dyed deep enough to.
            let carriesWhite = colored && (theme.dark ? 4.5 : 3) <= color.contrast(.white)
            face = carriesWhite ? separated(color, from: .white, minimum: minimum) : color
            ink = separated(carriesWhite ? .white : colored ? theme.base.mix(.black, theme.dark ? 0.4 : 0.85) : theme.ink,
                            from: face, minimum: minimum)
        }
    }

    /// One cap's proportions in points, inside the opening it stands in.
    struct Shape: Equatable {
        let side: CGFloat, back: CGFloat, front: CGFloat
        let height: CGFloat
        let gap: CGFloat
        /// How far the cap moves on screen when it bottoms out; whole pixels keep legends sharp.
        let travel: CGFloat

        init(size: CGSize, small: Bool, scale: CGFloat) {
            let small = small || size.height < 32
            let short = min(1, min(size.width, size.height) / (small ? 30 : 36))
            side = (small ? 1.7 : 2.1) * short
            back = (small ? 1.0 : 1.2) * short
            front = (small ? 2.4 : 3.4) * short
            height = (small ? 4 : 5.4) * short
            gap = (0.8 * scale).rounded() / scale
            travel = ((small ? 1.7 : 2.7) * scale).rounded() / scale
        }

        /// The face's middle, up from the middle of the opening.
        var lift: CGFloat { (front - back) / 2 }
    }

    static let openingRadius: CGFloat = 7.5
    /// How far a lamp's light reaches past its opening.
    static let glowReach: CGFloat = 6

    private static func radius(_ size: CGSize) -> CGFloat { min(openingRadius, min(size.width, size.height) / 4) }

    // MARK: - Baked surfaces

    /// A cap in an image the size of its opening. Space is crowned, F and J carry a bar.
    static func cap(opening size: CGSize, scale: CGFloat, material: Material, shape: Shape, crowned: Bool = false, homing: Bool = false) -> UIImage? {
        guard size.width > 6, size.height > 6 else { return nil }
        let foot = CGSize(width: size.width - shape.gap * 2, height: size.height - shape.gap * 2)
        let radius = radius(size) - shape.gap
        let face = foot.height - shape.front - shape.back
        let uniforms = CapUniforms(
            frame: SIMD4(Float(foot.width), Float(foot.height), Float(size.width), Float(size.height)),
            shape: SIMD4(Float(shape.height), Float(radius), Float(radius + 0.6), crowned ? -0.9 : 1.15),
            skirt: SIMD4(Float(shape.side), Float(shape.back), Float(shape.front), Float(scale)),
            face: SIMD4(material.face.linear, material.lit ? 1 : 0),
            light: SIMD4(material.lamp.linear, material.dark ? 1 : 0),
            mark: SIMD4(homing ? Float(face / 2 - 3.6) : 0, 3.4, 0, 0))
        return TerminalTouchBakedSurface.image(Job(
            key: "mechanical-cap/\(material.cacheKey)/\(shape)/\(crowned)/\(homing)/\(size.width)/\(size.height)/\(scale)",
            kernel: "mechanicalCapKernel", uniforms: uniforms, size: size, scale: scale))
    }

    static func deck(size: CGSize, scale: CGFloat, openings: [CGRect], bands: [CGRect], theme: Theme) -> UIImage? {
        let rects = (openings + bands).map { SIMD4(Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)) }
        let uniforms = DeckUniforms(
            frame: SIMD4(Float(size.width), Float(size.height), Float(scale), Float(openings.count)),
            metal: SIMD4(theme.metal.linear, theme.dark ? 1 : 0),
            floor: SIMD4(theme.floor.linear, Float(bands.count)),
            edge: SIMD4(Float(bands.first?.minY ?? 0), Float(openingRadius), 0, 0))
        let geometry = rects.map { "\($0.x),\($0.y),\($0.z),\($0.w)" }.joined(separator: ";")
        return TerminalTouchBakedSurface.image(Job(
            key: "mechanical-deck/\(openings.count)/\(geometry)/\(theme.cacheKey)/\(size.width)/\(size.height)/\(scale)",
            kernel: "mechanicalDeckKernel", uniforms: uniforms, rects: rects, size: size, scale: scale))
    }

    // MARK: - Drawn once in Core Graphics

    /// The opening's rim shading a cap that has gone down into it.
    static func shade(opening size: CGSize, scale: CGFloat, dark: Bool) -> UIImage? {
        TerminalTouchRetroArtwork.image("mechanical-shade/\(dark)", size: size, scale: scale) { c in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: rect, cornerRadius: radius(size)).addClip()
            let rim = UIBezierPath(rect: rect.insetBy(dx: -20, dy: -20))
            rim.append(UIBezierPath(roundedRect: rect, cornerRadius: radius(size)))
            rim.usesEvenOddFillRule = true
            c.setShadow(offset: CGSize(width: 0.8, height: 3), blur: 6, color: UIColor.black.withAlphaComponent(dark ? 0.6 : 0.34).cgColor)
            UIColor.black.setFill()
            rim.fill()
        }
    }

    /// Light escaping from under a cap, in an image `glowReach` wider than its opening on every side.
    static func glow(opening size: CGSize, scale: CGFloat, lamp: RGB) -> UIImage? {
        let padded = CGSize(width: size.width + glowReach * 2, height: size.height + glowReach * 2)
        return TerminalTouchRetroArtwork.image("mechanical-glow/\(lamp.cacheKey)", size: padded, scale: scale) { c in
            let path = UIBezierPath(roundedRect: CGRect(origin: CGPoint(x: glowReach, y: glowReach), size: size), cornerRadius: radius(size))
            c.setShadow(offset: .zero, blur: glowReach, color: lamp.ui.withAlphaComponent(0.55).cgColor)
            lamp.ui.setFill()
            path.fill()
        }
    }
}

/// These mirror the structs in the shader.
private struct CapUniforms { var frame, shape, skirt, face, light, mark: SIMD4<Float> }
private struct DeckUniforms { var frame, metal, floor, edge: SIMD4<Float> }

/// The deck under the keys. Key openings are part of its one image.
@MainActor
final class MechanicalDeckView: UIImageView {
    private struct Prepared: Equatable {
        let size: CGSize
        let scale: CGFloat
        let openings: [CGRect]
        let bands: [CGRect]
        let theme: MechanicalArtwork.Theme
        let highContrast: Bool
    }
    private var prepared: Prepared?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(palette: TerminalTouchKeyboardPalette?, openings: [CGRect], bands: [CGRect], highContrast: Bool) {
        let next = Prepared(size: bounds.size, scale: max(1, traitCollection.displayScale), openings: highContrast ? [] : openings,
                            bands: bands, theme: .init(palette: palette, traits: traitCollection), highContrast: highContrast)
        // Still without its image, the next layout asks again.
        guard next != prepared || image == nil, bounds.width > 1, bounds.height > 1 else { return }
        prepared = next
        image = MechanicalArtwork.deck(size: next.size, scale: next.scale, openings: next.openings, bands: bands, theme: next.theme)
    }
}
#endif
