//
//  RetrieverPortrait.swift
//  rootshell
//
//  The theme room's golden retriever, painted from life: broad flat skull,
//  long square muzzle, small hooded eyes set wide, and a red-gold coat laid
//  down strand by strand along the way it grows. Painted once and kept.
//

import SwiftUI

nonisolated struct RetrieverPortrait {
    /// The pieces that move on their own, back to front.
    enum Layer: CaseIterable {
        case tail, body, head, tongue, face, lids

        /// The part of the canvas each one covers, stray hairs included.
        var frame: CGRect {
            switch self {
            case .tail: CGRect(x: 1020, y: 1580, width: 770, height: 550)
            case .body: CGRect(x: 160, y: 500, width: 1260, height: 1630)
            case .head, .face: CGRect(x: 180, y: 0, width: 1120, height: 1100)
            case .tongue: CGRect(x: 780, y: 620, width: 220, height: 240)
            case .lids: CGRect(x: 560, y: 230, width: 480, height: 150)
            }
        }
    }

    /// How the dog is holding itself, all zero when sitting still.
    struct Pose {
        /// Degrees: the tail about its root, the head about the neck.
        var wag = 0.0, tilt = 0.0
        /// 0 to 1, the tongue at its longest.
        var pant = 0.0
        var blink = false
    }

    /// The dog as painted once, ready to be posed each frame.
    struct Picture: Sendable {
        fileprivate let layers: [Layer: Image]

        func draw(_ context: inout GraphicsContext, in rect: CGRect, pose: Pose) {
            var c = context
            c.translateBy(x: rect.minX, y: rect.minY)
            c.scaleBy(x: rect.width / RetrieverPortrait.size.width, y: rect.height / RetrieverPortrait.size.height)
            var tail = c
            RetrieverPortrait.turn(&tail, about: CGPoint(x: 1180, y: 1950), degrees: pose.wag)
            place(.tail, in: tail)
            place(.body, in: c)
            var head = c
            RetrieverPortrait.turn(&head, about: CGPoint(x: 745, y: 760), degrees: pose.tilt)
            place(.head, in: head)
            // It lengthens from inside the mouth, behind the lips.
            var tongue = head
            tongue.translateBy(x: 0, y: 668)
            tongue.scaleBy(x: 1, y: 1 + 0.16 * pose.pant)
            tongue.translateBy(x: 0, y: -668)
            place(.tongue, in: tongue)
            place(.face, in: head)
            if pose.blink { place(.lids, in: head) }
        }

        private func place(_ layer: Layer, in context: GraphicsContext) {
            if let image = layers[layer] { context.draw(image, in: layer.frame) }
        }
    }

    @MainActor private static var painted: [Layer: Image] = [:]

    /// Painted the first time a room needs it, then kept. Never from inside a view's body.
    @MainActor static var picture: Picture {
        for layer in Layer.allCases { paint(layer) }
        return Picture(layers: painted)
    }

    /// Paints ahead of need, a piece at a time, so no single frame pays for the whole dog.
    @MainActor static func prepare() async {
        for layer in Layer.allCases where painted[layer] == nil {
            guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
            paint(layer)
        }
    }

    @MainActor private static func paint(_ layer: Layer) {
        guard painted[layer] == nil else { return }
        let frame = layer.frame
        let renderer = ImageRenderer(content: Canvas { context, _ in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            RetrieverPortrait().draw(&context, layer)
        }.frame(width: frame.width, height: frame.height))
        renderer.scale = 0.5
        painted[layer] = renderer.cgImage.flatMap(reduced).map { Image(decorative: $0, scale: 0.5 * reduction) }
    }

    /// Averaged down once to about twice the room's size. Shrinking the full painting every frame would skip hairs, and the moving tail would sparkle.
    private static let reduction = 0.28
    private static func reduced(_ image: CGImage) -> CGImage? {
        let width = Int((Double(image.width) * reduction).rounded()), height = Int((Double(image.height) * reduction).rounded())
        guard let space = image.colorSpace, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func turn(_ c: inout GraphicsContext, about pivot: CGPoint, degrees: Double) {
        c.translateBy(x: pivot.x, y: pivot.y)
        c.rotate(by: .degrees(degrees))
        c.translateBy(x: -pivot.x, y: -pivot.y)
    }

    /// The canvas, in the units everything here is measured in. The feet stand on its lower edge.
    static let size = CGSize(width: 1790, height: 2130)

    private let gold = PreviewRGB(0.80, 0.54, 0.28), light = PreviewRGB(0.92, 0.71, 0.43), pale = PreviewRGB(0.97, 0.87, 0.68)
    private let amber = PreviewRGB(0.63, 0.38, 0.18), umber = PreviewRGB(0.40, 0.23, 0.11), deep = PreviewRGB(0.22, 0.12, 0.06)
    private let frost = PreviewRGB(0.95, 0.92, 0.86)

    // MARK: Brushes

    /// One patch of color; the coat blends between all the patches near a point.
    private struct Patch {
        let x: Double, y: Double, rx: Double, ry: Double
        let color: PreviewRGB
        var weight = 1.0
    }

    private func blend(_ patches: [Patch], _ x: Double, _ y: Double) -> PreviewRGB {
        var r = 0.0, g = 0.0, b = 0.0, total = 1e-6
        for patch in patches {
            let dx = (x - patch.x) / patch.rx, dy = (y - patch.y) / patch.ry
            let w = patch.weight * exp(-(dx * dx + dy * dy))
            r += patch.color.r * w; g += patch.color.g * w; b += patch.color.b * w; total += w
        }
        return PreviewRGB(r / total, g / total, b / total)
    }

    private struct Dice {
        var seed: UInt64
        mutating func roll() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
    }

    /// Smooth noise, -1 to 1, so neighbouring hairs lean together and gather into locks.
    private func drift(_ x: Double, _ y: Double) -> Double {
        func cell(_ i: Double, _ j: Double) -> Double { let v = sin(i * 127.1 + j * 311.7) * 43758.5453; return (v - v.rounded(.down)) * 2 - 1 }
        let i = x.rounded(.down), j = y.rounded(.down)
        let u = (x - i) * (x - i) * (3 - 2 * (x - i)), v = (y - j) * (y - j) * (3 - 2 * (y - j))
        return (cell(i, j) * (1 - u) + cell(i + 1, j) * u) * (1 - v) + (cell(i, j + 1) * (1 - u) + cell(i + 1, j + 1) * u) * v
    }

    private func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    /// A closed curve through `points`.
    private func smooth(_ points: [(Double, Double)]) -> Path {
        var path = Path()
        let n = points.count
        func p(_ i: Int) -> CGPoint { let q = points[(i % n + n) % n]; return pt(q.0, q.1) }
        path.move(to: p(0))
        for i in 0..<n {
            let a = p(i - 1), b = p(i), c = p(i + 1), d = p(i + 2)
            path.addCurve(to: c, control1: pt(b.x + (c.x - a.x) / 6, b.y + (c.y - a.y) / 6), control2: pt(c.x - (d.x - b.x) / 6, c.y - (d.y - b.y) / 6))
        }
        path.closeSubpath()
        return path
    }

    /// Covers `region` in hair. `flow` is the direction it lies at a point, in degrees clockwise from straight down.
    private func fur(_ c: inout GraphicsContext, _ region: Path, count: Int, seed: UInt64, length: Double, width: Double, patches: [Patch],
                     contrast: Double = 0.16, opacity: Double = 0.85, wave: Double = 0, within: Bool = false, flow: (Double, Double) -> Double) {
        var dice = Dice(seed: seed)
        let box = region.boundingRect
        var c = c
        // Short coat lies flat: nothing stands proud of the outline by more than its own fuzz.
        if within { c.clip(to: region.union(region.strokedPath(StrokeStyle(lineWidth: 14)))) }
        var strands: [(CGPoint, Double)] = []
        var tries = 0
        while strands.count < count, tries < count * 6 {
            tries += 1
            let p = pt(box.minX + dice.roll() * box.width, box.minY + dice.roll() * box.height)
            if region.contains(p) { strands.append((p, dice.roll())) }
        }
        // Each lies over the ones that grow below it.
        strands.sort { $0.0.y > $1.0.y }
        for (p, luck) in strands {
            let lean = drift(p.x / (length * 0.75), p.y / (length * 1.6))
            let angle = (flow(p.x, p.y) + (luck - 0.5) * 16 + lean * (14 + wave)) * .pi / 180
            let long = length * (0.6 + 0.8 * dice.roll()), curl = (dice.roll() - 0.5) * 0.5 + lean * wave * 0.05
            let dx = -sin(angle), dy = cos(angle)
            let tip = pt(p.x + dx * long, p.y + dy * long)
            let bend = pt(p.x + dx * long * 0.5 - dy * long * curl * 0.3, p.y + dy * long * 0.5 + dx * long * curl * 0.3)
            let tone = blend(patches, p.x, p.y), shift = ((dice.roll() - 0.48) * 1.3 + drift(p.x / (length * 0.3) + 9, p.y / (length * 1.8)) * 0.8) * contrast
            let color = shift > 0 ? tone.mix(pale, shift) : tone.mix(deep, -shift)
            let w = width * (0.6 + 0.8 * dice.roll())
            var hair = Path()
            hair.move(to: pt(p.x + dy * w / 2, p.y - dx * w / 2))
            hair.addQuadCurve(to: tip, control: pt(bend.x + dy * w * 0.4, bend.y - dx * w * 0.4))
            hair.addQuadCurve(to: pt(p.x - dy * w / 2, p.y + dx * w / 2), control: pt(bend.x - dy * w * 0.4, bend.y + dx * w * 0.4))
            hair.closeSubpath()
            c.fill(hair, with: .linearGradient(Gradient(colors: [color.color(opacity * 0.55), color.color(opacity)]), startPoint: p, endPoint: tip))
        }
    }

    /// Soft tone under the hair, so gaps between strands are coat and not background.
    private func ground(_ c: inout GraphicsContext, _ region: Path, _ patches: [Patch], step: Double = 26) {
        var under = c
        under.clip(to: region)
        let box = region.boundingRect.insetBy(dx: -step, dy: -step)
        under.addFilter(.blur(radius: step * 0.55))
        under.drawLayer { layer in
            for y in stride(from: box.minY, to: box.maxY, by: step) {
                for x in stride(from: box.minX, to: box.maxX, by: step) {
                    layer.fill(Path(CGRect(x: x, y: y, width: step + 1, height: step + 1)), with: .color(blend(patches, x + step / 2, y + step / 2).mix(deep, 0.10).color()))
                }
            }
        }
    }

    private func shadow(_ c: inout GraphicsContext, _ rect: CGRect, _ opacity: Double, _ color: PreviewRGB? = nil) {
        let tone = color ?? deep
        var soft = c
        soft.translateBy(x: rect.midX, y: rect.midY)
        soft.scaleBy(x: rect.width / 2, y: rect.height / 2)
        soft.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
            Gradient(colors: [tone.color(opacity), tone.color(opacity * 0.45), tone.color(0)]), center: .zero, startRadius: 0, endRadius: 1))
    }

    // MARK: Portrait

    private func draw(_ context: inout GraphicsContext, _ piece: Layer) {
        context.drawLayer { layer in
            switch piece {
            case .tail: drawTail(&layer)
            case .body: drawBody(&layer)
            case .head: drawHead(&layer)
            case .tongue: drawTongue(&layer)
            case .face: drawFace(&layer)
            case .lids: drawLids(&layer)
            }
            var lit = layer
            lit.blendMode = .sourceAtop
            let all = Path(CGRect(origin: .zero, size: Self.size))
            lit.fill(all, with: .linearGradient(Gradient(stops: [.init(color: umber.color(0.34), location: 0), .init(color: umber.color(0), location: 0.5)]), startPoint: pt(240, 1100), endPoint: pt(1330, 860)))
            lit.fill(all, with: .linearGradient(Gradient(stops: [.init(color: PreviewRGB(1, 0.86, 0.60).color(0), location: 0.62), .init(color: PreviewRGB(1, 0.86, 0.60).color(0.34), location: 1)]), startPoint: pt(280, 1200), endPoint: pt(1300, 760)))
            if piece == .face { drawEyesAndNose(&layer) }
        }
    }

    /// Where the head's own frame sits, and the line the body is built about.
    private let headX = 214.0, headY = -36.0, middle = 745.0

    /// The great cream plume, lying round on the floor with its tip lifted.
    func drawTail(_ c: inout GraphicsContext) {
        let tail = smooth([(1130, 1960), (1230, 2050), (1370, 2070), (1500, 2010), (1580, 1890), (1590, 1770), (1540, 1720), (1480, 1780), (1400, 1850), (1290, 1870), (1170, 1850)])
        let patches = [Patch(x: 1160, y: 1920, rx: 130, ry: 120, color: gold), Patch(x: 1330, y: 1900, rx: 130, ry: 80, color: light), Patch(x: 1540, y: 1790, rx: 110, ry: 120, color: pale), Patch(x: 1400, y: 2040, rx: 200, ry: 60, color: pale.mix(gold, 0.3))]
        ground(&c, tail, patches)
        fur(&c, tail, count: 2200, seed: 77, length: 104, width: 8, patches: patches, contrast: 0.16, wave: 14) { x, y in x > 1440 ? -128 + (y - 1720) * 0.30 : -58 - (y - 1860) * 0.06 }
    }

    func drawBody(_ c: inout GraphicsContext) {
        let m = middle
        // Belly and inner thighs, in shade behind the forelegs, so nothing of the room shows through.
        let under = smooth([(m - 250, 1440), (m + 250, 1440), (m + 280, 1800), (m + 240, 2030), (m, 2050), (m - 240, 2030), (m - 280, 1800)])
        let dusk = [Patch(x: m, y: 1740, rx: 150, ry: 300, color: deep.mix(umber, 0.55), weight: 1.3), Patch(x: m - 260, y: 1760, rx: 110, ry: 260, color: umber), Patch(x: m + 260, y: 1760, rx: 110, ry: 260, color: umber.mix(amber, 0.3))]
        ground(&c, under, dusk)
        fur(&c, under, count: 900, seed: 9, length: 60, width: 8, patches: dusk, contrast: 0.1) { _, _ in 0 }
        // Haunches: round thighs folded up beside the ribs, each running down to a hind foot.
        for side in [-1.0, 1.0] {
            let x = m + side * 318
            foot(&c, x: x + side * 40, y: 2040, width: 236, height: 116, seed: 31 + UInt64(x))
            let haunch = smooth([(x - side * 150, 1420), (x + side * 20, 1370), (x + side * 140, 1450), (x + side * 208, 1610), (x + side * 214, 1790), (x + side * 170, 1940), (x + side * 60, 2010), (x - side * 90, 2000), (x - side * 170, 1880)])
            let tones = [Patch(x: x + side * 110, y: 1540, rx: 110, ry: 150, color: side < 0 ? gold.mix(amber, 0.35) : light.mix(gold, 0.5)), Patch(x: x + side * 60, y: 1740, rx: 110, ry: 150, color: gold.mix(amber, side < 0 ? 0.45 : 0.15)),
                         Patch(x: x - side * 130, y: 1700, rx: 90, ry: 280, color: umber, weight: 1.2), Patch(x: x + side * 190, y: 1830, rx: 60, ry: 160, color: amber), Patch(x: x, y: 1985, rx: 200, ry: 50, color: umber.mix(amber, 0.4))]
            ground(&c, haunch, tones)
            fur(&c, haunch, count: 2000, seed: 11 + UInt64(x), length: 64, width: 8, patches: tones, contrast: 0.16, wave: 12) { px, py in side * -(14 + (py - 1400) * 0.05) }
        }
        // Neck, shoulders and chest in one mass: sloping out to the elbow, then in to the legs.
        let coat = [Patch(x: m, y: 760, rx: 300, ry: 130, color: umber), Patch(x: m - 300, y: 900, rx: 110, ry: 160, color: amber), Patch(x: m + 290, y: 900, rx: 110, ry: 170, color: gold.mix(amber, 0.2)),
                    Patch(x: m - 340, y: 1200, rx: 110, ry: 190, color: amber.mix(umber, 0.25)), Patch(x: m + 330, y: 1180, rx: 110, ry: 200, color: gold), Patch(x: m - 160, y: 1080, rx: 100, ry: 170, color: gold),
                    Patch(x: m + 160, y: 1060, rx: 110, ry: 170, color: light.mix(gold, 0.35)), Patch(x: m, y: 1050, rx: 70, ry: 150, color: gold.mix(light, 0.4)), Patch(x: m, y: 1290, rx: 80, ry: 130, color: light),
                    Patch(x: m - 200, y: 1400, rx: 110, ry: 130, color: gold.mix(amber, 0.45)), Patch(x: m + 200, y: 1400, rx: 110, ry: 130, color: gold.mix(light, 0.2)), Patch(x: m, y: 1560, rx: 110, ry: 130, color: umber, weight: 1.1)]
        let trunk = smooth([(m - 240, 520), (m - 292, 700), (m - 366, 880), (m - 412, 1080), (m - 404, 1280), (m - 330, 1460), (m - 240, 1600), (m + 240, 1600), (m + 330, 1460), (m + 404, 1280), (m + 412, 1080), (m + 366, 880), (m + 292, 700), (m + 240, 520)])
        ground(&c, trunk, coat)
        fur(&c, trunk, count: 3600, seed: 5, length: 82, width: 9.5, patches: coat, contrast: 0.17, wave: 16) { x, y in (x - m) * (y < 1080 ? -0.06 : 0.035) }
        // Forelegs: straight and solid from the elbow, close together, feathered down the back.
        for side in [-1.0, 1.0] {
            let x = m + side * 124
            shadow(&c, CGRect(x: x - 150, y: 1400, width: 300, height: 660), 0.44)
            foot(&c, x: x + side * 6, y: 2052, width: 236, height: 132, seed: side < 0 ? 50 : 52)
            let leg = smooth([(x - 118, 1300), (x + 118, 1300), (x + 106, 1500), (x + 88, 1740), (x + 84, 1900), (x + 92, 2010), (x - 92, 2010), (x - 84, 1900), (x - 88, 1740), (x - 106, 1500)])
            let tones = [Patch(x: x - 84, y: 1600, rx: 50, ry: 360, color: amber), Patch(x: x - 4, y: 1600, rx: 54, ry: 380, color: gold.mix(light, 0.45)), Patch(x: x + 82, y: 1600, rx: 40, ry: 340, color: side > 0 ? light.mix(gold, 0.4) : gold.mix(amber, 0.4)), Patch(x: x, y: 2000, rx: 100, ry: 60, color: light.mix(pale, 0.45), weight: 1.2)]
            ground(&c, leg, tones, step: 18)
            fur(&c, leg, count: 1300, seed: side < 0 ? 41 : 43, length: 44, width: 6.5, patches: tones, contrast: 0.12) { px, _ in (px - x) * -0.06 }
            let fringe = Path(CGRect(x: side < 0 ? x - 122 : x + 84, y: 1420, width: 38, height: 380))
            fur(&c, fringe, count: 200, seed: side < 0 ? 46 : 48, length: 74, width: 6.5, patches: [Patch(x: x, y: 1550, rx: 300, ry: 400, color: side < 0 ? light.mix(gold, 0.4) : pale.mix(light, 0.5))], contrast: 0.22, opacity: 0.30, wave: 20) { _, _ in side * -14 }
        }
        // The bib: long waved locks, parting at the breastbone and falling over the tops of the legs.
        let bib = smooth([(m - 236, 620), (m - 330, 860), (m - 366, 1080), (m - 316, 1270), (m - 196, 1390), (m - 60, 1440), (m + 60, 1440), (m + 196, 1390), (m + 316, 1270), (m + 366, 1080), (m + 330, 860), (m + 236, 620)])
        fur(&c, bib, count: 4600, seed: 6, length: 112, width: 11, patches: coat, contrast: 0.26, wave: 30) { x, y in (x - m) * (y < 960 ? -0.07 : 0.03) }
        // A little white where the breastbone shows, never a stripe.
        let streak = smooth([(m - 30, 1150), (m + 34, 1140), (m + 52, 1260), (m + 20, 1390), (m - 26, 1390), (m - 50, 1270)])
        shadow(&c, CGRect(x: m - 90, y: 1090, width: 180, height: 360), 0.42, frost)
        fur(&c, streak, count: 150, seed: 8, length: 110, width: 8, patches: [Patch(x: m, y: 1250, rx: 200, ry: 300, color: pale.mix(frost, 0.4))], contrast: 0.22, opacity: 0.18, wave: 30) { x, _ in (x - m) * -0.2 }
        tag(&c)
    }

    /// The leg's own coat running down over the knuckles, paling to cream at four soft toes.
    private func foot(_ c: inout GraphicsContext, x: Double, y: Double, width: Double, height: Double, seed: UInt64) {
        shadow(&c, CGRect(x: x - width * 0.62, y: y + height * 0.12, width: width * 1.24, height: height * 0.66), 0.45)
        let paw = smooth([(x - width * 0.36, y - height * 0.62), (x + width * 0.36, y - height * 0.62), (x + width * 0.47, y - height * 0.14), (x + width * 0.48, y + height * 0.24), (x + width * 0.36, y + height * 0.46), (x + width * 0.12, y + height * 0.52), (x - width * 0.12, y + height * 0.52), (x - width * 0.36, y + height * 0.46), (x - width * 0.48, y + height * 0.24), (x - width * 0.47, y - height * 0.14)])
        let tones = [Patch(x: x, y: y - height * 0.6, rx: width * 0.5, ry: height * 0.3, color: light.mix(gold, 0.35)), Patch(x: x, y: y - height * 0.05, rx: width * 0.5, ry: height * 0.3, color: light.mix(pale, 0.6)), Patch(x: x, y: y + height * 0.36, rx: width * 0.6, ry: height * 0.2, color: pale.mix(light, 0.2))]
        ground(&c, paw, tones, step: 12)
        fur(&c, paw, count: 420, seed: seed, length: 30, width: 6, patches: tones, contrast: 0.10) { px, _ in (px - x) * -0.22 }
        for toe in [-0.235, 0.0, 0.235] {
            let at = x + toe * width
            var cleft = c
            cleft.addFilter(.blur(radius: 3.5))
            cleft.stroke(Path { $0.move(to: pt(at * 0.96 + x * 0.04, y + height * 0.12)); $0.addQuadCurve(to: pt(at, y + height * 0.50), control: pt(at + toe * width * 0.10, y + height * 0.24)) }, with: .color(umber.color(0.42)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
        }
        for toe in [-0.35, -0.118, 0.118, 0.35] { shadow(&c, CGRect(x: x + toe * width - width * 0.09, y: y - height * 0.06, width: width * 0.18, height: height * 0.36), 0.40, frost) }
        shadow(&c, CGRect(x: x - width * 0.52, y: y + height * 0.34, width: width * 1.04, height: height * 0.26), 0.36, umber)
    }

    /// The round tag: sun, sea, palm and sand over a band for a name.
    private func tag(_ c: inout GraphicsContext) {
        let at = pt(690, 1010), r = 50.0
        func ring(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2)) }
        shadow(&c, CGRect(x: at.x - 72, y: at.y - 58, width: 150, height: 150), 0.5)
        c.stroke(Path { $0.move(to: pt(at.x + 8, at.y - 100)); $0.addLine(to: pt(at.x, at.y - r)) }, with: .color(PreviewRGB(0.10, 0.10, 0.12).color()), style: StrokeStyle(lineWidth: 15, lineCap: .round))
        c.fill(ring(r + 7), with: .color(PreviewRGB(0.08, 0.08, 0.10).color()))
        var face = c
        face.clip(to: ring(r))
        face.fill(ring(r), with: .linearGradient(Gradient(colors: [PreviewRGB(0.42, 0.68, 0.90).color(), PreviewRGB(0.66, 0.84, 0.95).color()]), startPoint: pt(0, at.y - r), endPoint: pt(0, at.y)))
        func band(_ y: Double, _ h: Double, _ color: PreviewRGB) { face.fill(Path(CGRect(x: at.x - r, y: at.y + y, width: r * 2, height: h)), with: .color(color.color())) }
        band(-8, 14, PreviewRGB(0.14, 0.32, 0.62)); band(6, 12, PreviewRGB(0.93, 0.82, 0.55)); band(18, 34, PreviewRGB(0.84, 0.84, 0.82))
        face.fill(Path(ellipseIn: CGRect(x: at.x - 14, y: at.y - 36, width: 17, height: 17)), with: .color(PreviewRGB(0.98, 0.85, 0.36).color()))
        face.fill(Path(CGRect(x: at.x + 21, y: at.y - 16, width: 4, height: 24)), with: .color(PreviewRGB(0.40, 0.28, 0.18).color()))
        for a in [-1.0, -0.4, 0.4, 1.0] { face.stroke(Path { $0.move(to: pt(at.x + 23, at.y - 16)); $0.addQuadCurve(to: pt(at.x + 23 + a * 17, at.y - 14 + abs(a) * 7), control: pt(at.x + 23 + a * 10, at.y - 26)) }, with: .color(PreviewRGB(0.24, 0.52, 0.26).color()), lineWidth: 5) }
        face.fill(Path(ellipseIn: CGRect(x: at.x - 38, y: at.y - 8, width: 24, height: 17)), with: .color(PreviewRGB(0.35, 0.60, 0.26).color()))
        face.fill(Path(roundedRect: CGRect(x: at.x - 25, y: at.y + 24, width: 50, height: 9), cornerRadius: 3), with: .color(PreviewRGB(0.14, 0.14, 0.16).color(0.7)))
    }

    /// The head's own frame, in thousandths, turned a little to one side.
    private func inHead(_ context: GraphicsContext) -> GraphicsContext {
        var c = context
        c.translateBy(x: headX, y: headY)
        c.scaleBy(x: 0.94, y: 0.94)
        return c
    }

    /// What lies behind the tongue and the lips: the shade on the chest, the far ear, the open jaw.
    private func drawHead(_ context: inout GraphicsContext) {
        var c = inHead(context)
        // Deep shade under the jaw: it is what lifts the face clear of the chest.
        shadow(&c, CGRect(x: 180, y: 560, width: 800, height: 560), 0.86)
        shadow(&c, CGRect(x: 330, y: 620, width: 480, height: 330), 0.60)
        let far = smooth([(792, 156), (850, 168), (898, 216), (930, 296), (938, 380), (920, 456), (900, 536), (878, 582), (846, 566), (824, 480), (812, 390), (816, 280)])
        let farTones = [Patch(x: 826, y: 400, rx: 24, ry: 180, color: umber, weight: 1.4), Patch(x: 850, y: 210, rx: 44, ry: 50, color: gold), Patch(x: 884, y: 380, rx: 28, ry: 130, color: gold.mix(amber, 0.45)), Patch(x: 930, y: 330, rx: 18, ry: 90, color: pale), Patch(x: 880, y: 540, rx: 34, ry: 50, color: amber)]
        ground(&c, far, farTones, step: 14)
        fur(&c, far, count: 1000, seed: 52, length: 60, width: 5.5, patches: farTones, contrast: 0.2, wave: 14) { x, _ in -6 - max(0, x - 850) * 0.16 }
        // Mouth open and easy: the jaw, and the dark inside it.
        let jaw = smooth([(540, 730), (566, 800), (622, 856), (694, 886), (762, 876), (812, 822), (832, 720)])
        let jawTones = [Patch(x: 600, y: 830, rx: 60, ry: 40, color: light.mix(pale, 0.4)), Patch(x: 710, y: 870, rx: 80, ry: 30, color: pale), Patch(x: 810, y: 800, rx: 30, ry: 60, color: pale.mix(frost, 0.5)), Patch(x: 552, y: 770, rx: 30, ry: 40, color: gold)]
        ground(&c, jaw, jawTones, step: 12)
        fur(&c, jaw, count: 700, seed: 23, length: 22, width: 4, patches: jawTones, contrast: 0.12, within: true) { x, _ in (x - 700) * -0.2 }
        c.fill(smooth([(556, 734), (596, 794), (662, 834), (738, 842), (790, 806), (816, 730)]), with: .linearGradient(Gradient(colors: [PreviewRGB(0.07, 0.035, 0.035).color(), PreviewRGB(0.24, 0.09, 0.09).color()]), startPoint: pt(0, 740), endPoint: pt(0, 840)))
    }

    private func drawTongue(_ context: inout GraphicsContext) {
        var c = inHead(context)
        let tongue = smooth([(654, 756), (660, 826), (676, 890), (708, 926), (744, 922), (768, 876), (778, 812), (780, 750)]), pink = PreviewRGB(0.91, 0.47, 0.51)
        c.fill(tongue, with: .linearGradient(Gradient(colors: [PreviewRGB(0.58, 0.22, 0.27).color(), pink.color(), pink.mix(.white, 0.14).color()]), startPoint: pt(0, 756), endPoint: pt(0, 926)))
        shadow(&c, CGRect(x: 708, y: 750, width: 18, height: 150), 0.5, PreviewRGB(0.62, 0.20, 0.28))
        shadow(&c, CGRect(x: 676, y: 840, width: 30, height: 64), 0.35, PreviewRGB(1, 0.86, 0.88))
    }

    private func drawFace(_ context: inout GraphicsContext) {
        var c = inHead(context)
        // Traced: a broad domed skull, a clear stop, a short square muzzle turned to one side.
        let face = smooth([(330, 200), (372, 150), (440, 118), (520, 94), (600, 88), (690, 98), (760, 134), (812, 180), (834, 250), (832, 320), (822, 392), (826, 450), (842, 520), (852, 590), (850, 660), (836, 716), (806, 742), (774, 734), (748, 712), (718, 730), (680, 760), (630, 780), (585, 780), (545, 756), (510, 716), (466, 690), (416, 668), (376, 616), (350, 540), (338, 440), (330, 320)])
        let tan = gold.mix(PreviewRGB(0.62, 0.50, 0.38), 0.3)
        let tones = [
            // The dome catches the light; one fine crease runs down the middle of it.
            Patch(x: 590, y: 130, rx: 120, ry: 50, color: light), Patch(x: 430, y: 180, rx: 80, ry: 60, color: light.mix(pale, 0.25)), Patch(x: 770, y: 200, rx: 50, ry: 70, color: light.mix(pale, 0.3)), Patch(x: 580, y: 230, rx: 90, ry: 50, color: gold.mix(light, 0.45)), Patch(x: 638, y: 262, rx: 14, ry: 50, color: amber.mix(gold, 0.4), weight: 0.6),
            // Pale brows over dark sockets.
            Patch(x: 452, y: 324, rx: 34, ry: 14, color: pale.mix(light, 0.3), weight: 1.1), Patch(x: 516, y: 300, rx: 42, ry: 16, color: pale, weight: 1.2), Patch(x: 756, y: 288, rx: 34, ry: 14, color: pale, weight: 1.2), Patch(x: 566, y: 384, rx: 28, ry: 26, color: amber.mix(umber, 0.3), weight: 0.9), Patch(x: 716, y: 356, rx: 22, ry: 34, color: amber.mix(gold, 0.3)),
            // Cheeks deepening into the ear.
            Patch(x: 380, y: 340, rx: 40, ry: 110, color: gold), Patch(x: 420, y: 470, rx: 60, ry: 70, color: gold.mix(amber, 0.40)), Patch(x: 356, y: 520, rx: 24, ry: 130, color: umber.mix(amber, 0.4), weight: 1.2), Patch(x: 430, y: 620, rx: 60, ry: 50, color: amber.mix(gold, 0.35)), Patch(x: 510, y: 560, rx: 30, ry: 90, color: amber.mix(gold, 0.4)),
            // The bridge, bright and broad, and the soft side of the muzzle.
            Patch(x: 650, y: 440, rx: 60, ry: 46, color: pale.mix(light, 0.35), weight: 1.3), Patch(x: 760, y: 440, rx: 44, ry: 50, color: light.mix(pale, 0.4)), Patch(x: 720, y: 500, rx: 80, ry: 18, color: light), Patch(x: 580, y: 480, rx: 30, ry: 40, color: tan.mix(light, 0.3)),
            Patch(x: 600, y: 600, rx: 50, ry: 60, color: light.mix(tan, 0.3), weight: 1.2), Patch(x: 590, y: 726, rx: 70, ry: 36, color: pale, weight: 1.3), Patch(x: 690, y: 700, rx: 50, ry: 26, color: pale.mix(frost, 0.5), weight: 1.2),
            Patch(x: 800, y: 700, rx: 40, ry: 34, color: frost, weight: 1.4), Patch(x: 842, y: 620, rx: 16, ry: 90, color: frost, weight: 1.4), Patch(x: 824, y: 420, rx: 14, ry: 70, color: amber.mix(gold, 0.4)),
        ]
        ground(&c, face, tones, step: 14)
        // The coat lies back from the nose in every direction, and droops across the cheek.
        fur(&c, face, count: 6400, seed: 21, length: 25, width: 3.8, patches: tones, contrast: 0.14, opacity: 0.6, within: true) { x, y in
            atan2(740 - x, y - 540 + (x < 600 ? max(0, y - 330) * 0.9 : 0)) * 180 / .pi
        }
        for (rect, amount, color) in [
            // Sockets, the hollow beside the bridge, the turn of the muzzle, the shade the nose throws.
            (CGRect(x: 420, y: 330, width: 158, height: 104), 0.55, umber), (CGRect(x: 536, y: 356, width: 66, height: 80), 0.30, umber), (CGRect(x: 726, y: 308, width: 84, height: 96), 0.55, umber), (CGRect(x: 624, y: 196, width: 26, height: 130), 0.18, umber),
            (CGRect(x: 494, y: 440, width: 74, height: 230), 0.34, umber), (CGRect(x: 640, y: 610, width: 170, height: 100), 0.42, umber), (CGRect(x: 330, y: 380, width: 60, height: 320), 0.50, deep), (CGRect(x: 400, y: 630, width: 150, height: 90), 0.36, umber),
            (CGRect(x: 462, y: 284, width: 104, height: 32), 0.30, pale), (CGRect(x: 722, y: 272, width: 66, height: 28), 0.28, pale), (CGRect(x: 600, y: 396, width: 130, height: 90), 0.34, pale), (CGRect(x: 470, y: 92, width: 240, height: 80), 0.26, pale),
        ] { shadow(&c, rect, amount, color) }
        // The white where the forehead begins.
        var crown = c
        crown.clip(to: face)
        let tuft = smooth([(586, 84), (628, 84), (638, 140), (622, 206), (606, 222), (592, 190), (582, 136)])
        shadow(&crown, CGRect(x: 556, y: 50, width: 104, height: 200), 0.52, frost)
        fur(&crown, tuft, count: 200, seed: 25, length: 42, width: 4.5, patches: [Patch(x: 606, y: 140, rx: 200, ry: 200, color: frost.mix(pale, 0.4))], contrast: 0.2, opacity: 0.16) { x, _ in 178 + (x - 606) * 0.4 }
        // The upper lips: dark at the edge, meeting under the nose, running back into the smile.
        var lip = c
        lip.addFilter(.blur(radius: 2))
        lip.stroke(Path { $0.move(to: pt(752, 652)); $0.addLine(to: pt(748, 712)) }, with: .color(umber.color(0.8)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        lip.stroke(Path { $0.move(to: pt(748, 712)); $0.addCurve(to: pt(520, 716), control1: pt(700, 760), control2: pt(590, 812)) }, with: .color(deep.color(0.75)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        lip.stroke(Path { $0.move(to: pt(748, 712)); $0.addQuadCurve(to: pt(838, 712), control: pt(796, 758)) }, with: .color(deep.color(0.75)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        var dice = Dice(seed: 91)
        for (x, y) in [(600.0, 640.0), (624, 634), (596, 664), (622, 660), (648, 656), (610, 688), (638, 684)] { c.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(umber.color(0.28))) }
        for index in 0..<13 {
            let near = index % 2 == 0, x = near ? 590 + 50 * dice.roll() : 832 + 12 * dice.roll(), y = 636 + dice.roll() * 60, out = (near ? -1.0 : 1.0) * (100 + 80 * dice.roll())
            c.stroke(Path { $0.move(to: pt(x, y)); $0.addQuadCurve(to: pt(x + out, y + 30 + 90 * dice.roll()), control: pt(x + out * 0.55, y - 6)) }, with: .color(frost.color(0.42)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        nearEar(&c)
    }

    /// What stays black in any light, so it goes on after the sun does.
    private func drawEyesAndNose(_ context: inout GraphicsContext) {
        var c = inHead(context)
        eye(&c, [(440, 374), (454, 348), (482, 334), (512, 337), (534, 358), (532, 386), (506, 404), (468, 402)], glint: pt(476, 354))
        eye(&c, [(740, 352), (749, 327), (768, 316), (786, 327), (793, 353), (784, 377), (766, 384), (748, 376)], glint: pt(761, 335))
        nose(&c)
    }

    /// Set level with the eye and folded forward over the cheek: dark in the fold, cream where the long hair lifts off its back edge.
    private func nearEar(_ c: inout GraphicsContext) {
        shadow(&c, CGRect(x: 300, y: 240, width: 110, height: 500), 0.52)
        let ear = smooth([(338, 148), (292, 154), (258, 194), (220, 258), (172, 316), (130, 372), (110, 440), (120, 520), (156, 588), (200, 660), (250, 716), (298, 734), (334, 690), (348, 600), (346, 500), (340, 400), (352, 300), (366, 214)])
        let tones = [Patch(x: 320, y: 190, rx: 50, ry: 46, color: light), Patch(x: 330, y: 420, rx: 26, ry: 190, color: umber, weight: 1.3), Patch(x: 262, y: 380, rx: 46, ry: 130, color: amber), Patch(x: 200, y: 400, rx: 40, ry: 110, color: gold.mix(amber, 0.35)), Patch(x: 124, y: 440, rx: 34, ry: 100, color: pale.mix(light, 0.3), weight: 1.1), Patch(x: 250, y: 640, rx: 60, ry: 80, color: amber.mix(gold, 0.35)), Patch(x: 180, y: 600, rx: 30, ry: 60, color: light.mix(pale, 0.3))]
        ground(&c, ear, tones, step: 16)
        fur(&c, ear, count: 2300, seed: 51, length: 74, width: 6.5, patches: tones, contrast: 0.22, wave: 20) { x, y in 6 + max(0, 330 - x) * 0.10 - max(0, y - 560) * 0.14 }
        for (rect, count) in [(CGRect(x: 104, y: 370, width: 50, height: 170), 150), (CGRect(x: 150, y: 560, width: 80, height: 120), 90), (CGRect(x: 270, y: 150, width: 60, height: 40), 40)] {
            fur(&c, Path(rect), count: count, seed: 61, length: 60, width: 5, patches: [Patch(x: 150, y: 450, rx: 300, ry: 300, color: pale.mix(light, 0.35))], contrast: 0.26, opacity: 0.30, wave: 34) { _, _ in 14 }
        }
        shadow(&c, CGRect(x: 312, y: 260, width: 60, height: 400), 0.50, deep)
    }

    /// Both eyes shut: coat over them, and the line where the lids meet, curving down.
    private func drawLids(_ context: inout GraphicsContext) {
        var c = inHead(context)
        for (outline, left, right) in [([(424.0, 384.0), (444, 340), (482, 322), (522, 328), (552, 362), (542, 402), (504, 418), (456, 416)], pt(436, 384), pt(540, 378)), ([(730, 352), (742, 316), (768, 304), (794, 316), (802, 354), (792, 386), (766, 396), (740, 386)], pt(740, 358), pt(794, 358))] {
            let lid = smooth(outline), box = lid.boundingRect
            let tones = [Patch(x: box.midX, y: box.minY, rx: 50, ry: 28, color: light.mix(gold, 0.4)), Patch(x: box.midX, y: box.maxY, rx: 50, ry: 30, color: amber.mix(gold, 0.35))]
            ground(&c, lid, tones, step: 8)
            fur(&c, lid, count: 160, seed: 97, length: 18, width: 3.4, patches: tones, contrast: 0.12, opacity: 0.6, within: true) { x, _ in (x - box.midX) * -0.6 }
            c.stroke(Path { $0.move(to: left); $0.addQuadCurve(to: right, control: pt(box.midX, box.maxY + 2)) }, with: .color(PreviewRGB(0.12, 0.07, 0.05).color(0.9)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
        }
    }

    /// Near black, round and soft at the rim, with one clear catchlight: what the eye finds first at any size.
    private func eye(_ c: inout GraphicsContext, _ outline: [(Double, Double)], glint: CGPoint) {
        let shape = smooth(outline), box = shape.boundingRect, ink = PreviewRGB(0.055, 0.035, 0.03)
        shadow(&c, box.insetBy(dx: -box.width * 0.30, dy: -box.height * 0.36), 0.75)
        var rim = c
        rim.addFilter(.blur(radius: 3))
        rim.stroke(shape, with: .color(ink.color(0.9)), lineWidth: 7)
        c.fill(shape, with: .color(ink.color()))
        var ball = c
        ball.clip(to: shape)
        shadow(&ball, CGRect(x: box.midX - box.width * 0.34, y: box.midY - box.height * 0.06, width: box.width * 0.7, height: box.height * 0.6), 0.42, PreviewRGB(0.34, 0.17, 0.07))
        ball.fill(Path(ellipseIn: CGRect(x: glint.x - 7, y: glint.y - 6, width: 14, height: 12)), with: .color(.white.opacity(0.85)))
    }

    /// The eye seen from the side: small, dark, and deep under a heavy lid.
    private func eye(_ c: inout GraphicsContext, _ at: CGPoint, rx: Double, ry: Double, tilt: Double) {
        var e = c
        e.translateBy(x: at.x, y: at.y)
        e.rotate(by: .degrees(tilt))
        shadow(&e, CGRect(x: -rx * 1.9, y: -ry * 1.9, width: rx * 3.8, height: ry * 3.6), 0.72)
        var almond = Path()
        almond.move(to: pt(-rx * 1.06, ry * 0.12))
        almond.addCurve(to: pt(rx * 1.06, ry * 0.06), control1: pt(-rx * 0.62, -ry * 1.12), control2: pt(rx * 0.62, -ry * 1.12))
        almond.addCurve(to: pt(-rx * 1.06, ry * 0.12), control1: pt(rx * 0.66, ry * 1.2), control2: pt(-rx * 0.66, ry * 1.2))
        var rim = e
        rim.addFilter(.blur(radius: 2.5))
        rim.stroke(almond, with: .color(PreviewRGB(0.09, 0.055, 0.04).color(0.9)), lineWidth: ry * 0.42)
        e.fill(almond, with: .color(PreviewRGB(0.06, 0.04, 0.032).color()))
        var ball = e
        ball.clip(to: almond)
        ball.fill(Path(ellipseIn: CGRect(x: -rx * 0.86, y: -ry * 0.80, width: rx * 1.72, height: ry * 1.8)), with: .radialGradient(
            Gradient(colors: [PreviewRGB(0.03, 0.02, 0.02).color(), PreviewRGB(0.05, 0.03, 0.02).color(), PreviewRGB(0.30, 0.17, 0.09).color()]), center: pt(0, -ry * 0.05), startRadius: 0, endRadius: rx * 0.92))
        // Sky lying low in the eye, and one small catchlight.
        ball.fill(Path(ellipseIn: CGRect(x: -rx * 0.55, y: ry * 0.16, width: rx * 1.1, height: ry * 0.5)), with: .color(PreviewRGB(0.50, 0.58, 0.72).color(0.10)))
        ball.fill(Path(ellipseIn: CGRect(x: -rx * 0.36, y: -ry * 0.40, width: rx * 0.26, height: ry * 0.28)), with: .color(.white.opacity(0.8)))
        // The lid's shade falls over the top of it: calm, a little sleepy.
        shadow(&ball, CGRect(x: -rx * 1.2, y: -ry * 1.5, width: rx * 2.4, height: ry * 1.4), 0.9, PreviewRGB(0.05, 0.03, 0.02))
    }

    /// Broad across the top and square at the sides, turned with the head, with the sky lying along it.
    private func nose(_ c: inout GraphicsContext) {
        let shape = smooth([(632, 566), (644, 542), (680, 524), (722, 514), (768, 512), (804, 522), (817, 550), (814, 586), (802, 616), (786, 642), (752, 656), (716, 652), (690, 634), (664, 608), (640, 592)])
        shadow(&c, CGRect(x: 606, y: 500, width: 236, height: 190), 0.40)
        c.fill(shape, with: .linearGradient(Gradient(colors: [PreviewRGB(0.24, 0.23, 0.24).color(), PreviewRGB(0.12, 0.11, 0.115).color(), PreviewRGB(0.07, 0.06, 0.065).color()]), startPoint: pt(0, 512), endPoint: pt(0, 654)))
        var skin = c
        skin.clip(to: shape)
        shadow(&skin, CGRect(x: 650, y: 504, width: 160, height: 46), 0.72, PreviewRGB(0.74, 0.78, 0.86))
        shadow(&skin, CGRect(x: 640, y: 540, width: 60, height: 34), 0.30, PreviewRGB(0.6, 0.62, 0.68))
        for nostril in [[(664.0, 590.0), (676, 574), (700, 570), (718, 582), (716, 602), (694, 610), (674, 604)], [(772, 590), (782, 574), (798, 574), (804, 590), (794, 610), (778, 612)]] { skin.fill(smooth(nostril), with: .color(PreviewRGB(0.01, 0.008, 0.008).color())) }
        skin.stroke(Path { $0.move(to: pt(748, 594)); $0.addQuadCurve(to: pt(752, 656), control: pt(754, 624)) }, with: .color(.black.opacity(0.8)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
    }

    // MARK: Profile

    /// The head from the side, facing right, mouth open in the wind. The ear and tongue are apart, so they can fly.
    func drawProfile(_ c: inout GraphicsContext) {
        let mane = smooth([(400, 330), (290, 470), (210, 640), (180, 800), (190, 930), (740, 930), (770, 800), (742, 690), (640, 600), (560, 470)])
        let coat = [Patch(x: 330, y: 560, rx: 120, ry: 150, color: amber), Patch(x: 480, y: 640, rx: 110, ry: 70, color: umber), Patch(x: 260, y: 780, rx: 110, ry: 170, color: gold),
                    Patch(x: 460, y: 820, rx: 130, ry: 140, color: gold.mix(light, 0.4)), Patch(x: 660, y: 800, rx: 90, ry: 150, color: light), Patch(x: 730, y: 860, rx: 50, ry: 120, color: pale)]
        ground(&c, mane, coat)
        fur(&c, mane, count: 2100, seed: 101, length: 120, width: 10, patches: coat, contrast: 0.28, wave: 20) { x, _ in 26 - (x - 200) * 0.05 }

        // Lower jaw, and the dark of the mouth.
        let jaw = smooth([(470, 470), (540, 516), (620, 572), (700, 622), (786, 654), (776, 676), (690, 672), (590, 640), (480, 580), (420, 500)])
        let jawTones = [Patch(x: 480, y: 540, rx: 80, ry: 80, color: amber), Patch(x: 640, y: 640, rx: 120, ry: 40, color: light.mix(pale, 0.4)), Patch(x: 770, y: 665, rx: 50, ry: 30, color: frost)]
        ground(&c, jaw, jawTones, step: 14)
        fur(&c, jaw, count: 420, seed: 102, length: 40, width: 5, patches: jawTones, contrast: 0.14) { _, _ in 60 }
        c.fill(smooth([(524, 486), (600, 494), (670, 524), (752, 530), (830, 520), (806, 610), (790, 656), (706, 622), (612, 562)]), with: .color(PreviewRGB(0.09, 0.05, 0.05).color()))

        let head = smooth([(372, 230), (396, 176), (446, 128), (520, 99), (600, 100), (662, 128), (708, 172), (730, 232), (782, 288), (850, 328), (898, 362), (910, 408), (900, 452), (874, 486), (806, 526), (742, 534),
                           (676, 526), (610, 502), (548, 486), (500, 500), (448, 520), (404, 470), (384, 390), (370, 310)])
        let tones = [Patch(x: 440, y: 180, rx: 80, ry: 70, color: gold), Patch(x: 560, y: 140, rx: 90, ry: 50, color: gold.mix(light, 0.5)), Patch(x: 660, y: 200, rx: 60, ry: 60, color: gold.mix(light, 0.3)),
                     Patch(x: 420, y: 360, rx: 50, ry: 130, color: amber), Patch(x: 500, y: 420, rx: 80, ry: 60, color: gold.mix(amber, 0.3)), Patch(x: 640, y: 400, rx: 80, ry: 50, color: gold),
                     Patch(x: 600, y: 268, rx: 46, ry: 18, color: pale.mix(light, 0.4)), Patch(x: 780, y: 330, rx: 60, ry: 30, color: gold.mix(light, 0.35)), Patch(x: 700, y: 460, rx: 90, ry: 40, color: light),
                     Patch(x: 600, y: 480, rx: 70, ry: 24, color: pale), Patch(x: 800, y: 500, rx: 80, ry: 30, color: frost, weight: 1.3), Patch(x: 880, y: 450, rx: 40, ry: 50, color: frost, weight: 1.2)]
        shadow(&c, CGRect(x: 380, y: 480, width: 340, height: 200), 0.5)
        ground(&c, head, tones, step: 14)
        // Back from the nose, over the brow, and round under the cheek.
        fur(&c, head, count: 3000, seed: 103, length: 36, width: 5, patches: tones, contrast: 0.14, opacity: 0.75, within: true) { x, y in 96 + (y < 250 ? (x - 540) * 0.10 : (y - 330) * -0.24) }
        for (rect, amount, color) in [(CGRect(x: 640, y: 290, width: 130, height: 90), 0.26, umber), (CGRect(x: 376, y: 260, width: 70, height: 260), 0.40, umber), (CGRect(x: 560, y: 476, width: 260, height: 60), 0.22, umber),
                                      (CGRect(x: 700, y: 268, width: 130, height: 60), 0.24, pale), (CGRect(x: 540, y: 240, width: 120, height: 44), 0.30, pale), (CGRect(x: 480, y: 92, width: 200, height: 70), 0.24, pale)] { shadow(&c, rect, amount, color) }
        // The tuft of white, seen edge on.
        var crown = c
        crown.clip(to: head)
        fur(&crown, smooth([(610, 100), (672, 128), (700, 168), (668, 168), (628, 140)]), count: 120, seed: 104, length: 48, width: 5, patches: [Patch(x: 650, y: 130, rx: 200, ry: 200, color: frost)], contrast: 0.1, opacity: 0.55) { _, _ in 118 }
        eye(&c, pt(568, 312), rx: 40, ry: 21, tilt: -9)

        let nose = smooth([(800, 408), (814, 372), (866, 350), (904, 364), (912, 392), (890, 416), (894, 458), (878, 478), (840, 458), (808, 432)])
        shadow(&c, CGRect(x: 776, y: 332, width: 150, height: 160), 0.45)
        c.fill(nose, with: .linearGradient(Gradient(colors: [PreviewRGB(0.32, 0.31, 0.34).color(), PreviewRGB(0.13, 0.12, 0.13).color(), PreviewRGB(0.05, 0.045, 0.05).color()]), startPoint: pt(860, 350), endPoint: pt(850, 470)))
        c.fill(smooth([(838, 418), (858, 404), (876, 412), (870, 432), (850, 440)]), with: .color(.black.opacity(0.9)))
        shadow(&c, CGRect(x: 834, y: 354, width: 60, height: 26), 0.6, PreviewRGB(0.85, 0.88, 0.95))
        var dice = Dice(seed: 92)
        for _ in 0..<8 {
            let x = 760 + dice.roll() * 90, y = 460 + dice.roll() * 40
            c.stroke(Path { $0.move(to: pt(x, y)); $0.addQuadCurve(to: pt(x - 60 - 70 * dice.roll(), y + 50 + 40 * dice.roll()), control: pt(x - 10, y + 40)) }, with: .color(frost.color(0.5)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        // The tag swings back on its strap.
        var hung = c
        hung.translateBy(x: -115, y: -202)
        tag(&hung)
    }

    /// The ear, lying back along -x from its root at the origin.
    func drawProfileEar(_ c: inout GraphicsContext) {
        let shape = smooth([(26, -56), (-70, -88), (-190, -92), (-290, -66), (-340, -14), (-320, 40), (-220, 78), (-90, 78), (20, 50)])
        let tones = [Patch(x: 10, y: 0, rx: 80, ry: 90, color: umber.mix(amber, 0.5)), Patch(x: -120, y: -40, rx: 90, ry: 60, color: gold), Patch(x: -160, y: 50, rx: 110, ry: 40, color: gold.mix(light, 0.5)), Patch(x: -310, y: 0, rx: 80, ry: 90, color: pale)]
        ground(&c, shape, tones, step: 16)
        fur(&c, shape, count: 1000, seed: 111, length: 96, width: 7.5, patches: tones, contrast: 0.26, wave: 18) { _, y in 90 + y * 0.14 }
        fur(&c, Path(CGRect(x: -350, y: -70, width: 130, height: 150)), count: 190, seed: 112, length: 104, width: 5, patches: tones + [Patch(x: -330, y: 0, rx: 100, ry: 100, color: frost, weight: 0.7)], contrast: 0.24, opacity: 0.6, wave: 30) { _, y in 90 + y * 0.2 }
    }

    /// The tongue, streaming the same way.
    func drawProfileTongue(_ c: inout GraphicsContext) {
        let shape = smooth([(40, -34), (-60, -48), (-140, -46), (-186, -10), (-172, 34), (-100, 46), (40, 34)]), pink = PreviewRGB(0.90, 0.47, 0.54)
        c.fill(shape, with: .linearGradient(Gradient(colors: [PreviewRGB(0.62, 0.36, 0.38).color(), pink.color(), pink.mix(.white, 0.16).color()]), startPoint: pt(40, 0), endPoint: pt(-180, 0)))
        shadow(&c, CGRect(x: -150, y: -9, width: 190, height: 18), 0.5, PreviewRGB(0.55, 0.20, 0.28))
        shadow(&c, CGRect(x: -150, y: -42, width: 110, height: 24), 0.4, PreviewRGB(1, 0.86, 0.88))
    }
}
