//
//  ColorCubeScene.swift
//  rootshell
//
//  The header of Settings → Colors: where everything in the scene stands, how
//  the cube opens into a chart, what the shader is handed each frame, and
//  which color a touch lands on.
//

import simd
import SwiftUI

nonisolated struct ColorCubePose: Equatable, Sendable {
    /// The cube's own axes in the world.
    var turn: simd_quatd
    /// 0 is the closed cube, 1 the six layers laid out as a chart.
    var open: Double

    init(yaw: Double = 0.72, open: Double = 0) { self.init(turn: simd_quatd(angle: yaw, axis: [0, 1, 0]), open: open) }
    init(turn: simd_quatd, open: Double) { self.turn = turn; self.open = open }
}

/// Everything about one moment that the clock can change.
nonisolated struct ColorCubeFrame: Equatable, Sendable {
    var pose = ColorCubePose()
    var palette: TerminalPalette
    /// One for each of the 240 blocks. Past 1 a block also glows.
    var sizes = [Double](repeating: 1, count: 240)
    /// How far the lights are down on everything but the chosen color.
    var dim = 0.0
    var terminal = ColorCubeTerminal.State()
}

nonisolated struct ColorCubeScene: Sendable {
    static let designSize = CGSize(width: 360, height: 296)
    /// The size a chosen block swells to.
    static let chosen = 1.1

    /// One layer of 36 blocks: where its middle is, and its own axes.
    struct Layer: Sendable {
        var origin: SIMD3<Double>
        var turn: simd_quatd
    }

    let size: CGSize
    let wood: PreviewRGB
    let frame: ColorCubeFrame
    var samples = 4

    private static let pitch = 19.0 * .pi / 180
    private static let eye = SIMD3(0.0, 15.6, -33.0)
    private static let forward = SIMD3(0, -sin(pitch), cos(pitch))
    private static let up = SIMD3(0, cos(pitch), sin(pitch))
    private static let cubeCenter = SIMD3(5.35, 3.0, -0.4)
    private static let gap = 0.045
    private static let panel = (foot: SIMD3(-2.1, 1.35, 5.2), tilt: 0.15, size: CGSize(width: 18.4, height: 10))
    static let glassSize = CGSize(width: panel.size.width - 0.5, height: panel.size.height - 0.5)
    private static let ramp = (left: -9.7, front: -5.5, width: 0.5, depth: 0.95)

    private var k: Double { min(size.width / Self.designSize.width, size.height / Self.designSize.height) }
    private var focal: Double { 560 * k }
    private var centre: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2 - 13 * k) }

    // MARK: Opening

    /// The cube tips to face the viewer in one piece, then its layers slide out from behind each
    /// other and settle level. They keep their places in the stack until clear, so none pass through.
    static func layers(_ pose: ColorCubePose) -> [Layer] {
        let facing = simd_quatd(angle: -.pi / 2 + pitch, axis: [1, 0, 0])
        let t = ease(pose.open / 0.55), turn = simd_slerp(pose.turn, facing, t)
        let end = eye + forward * 33 + up * 1.3
        var middle = cubeCenter + (end - cubeCenter) * t + [0, sin(t * .pi) * 2, 0]
        // Tipped up on an edge or a corner, the cube stands that much higher.
        let m = simd_double3x3(turn)
        middle.y = max(middle.y, 3 * (abs(m.columns.0.y) + abs(m.columns.1.y) + abs(m.columns.2.y)) * (1 - ease((pose.open - 0.36) / 0.3)))
        let level = ease((pose.open - 0.94) / 0.06)
        return (0..<6).map { index in
            let slide = ease((pose.open - 0.36 - Double(5 - index) * 0.03) / 0.43)
            let column = Double(index % 3) - 1, row = Double(index / 3) - 0.5
            let place = SIMD3(column * 6.2 * slide, (Double(index) - 2.5) * (1 - level), -row * 6.15 * slide)
            return Layer(origin: middle + turn.act(place), turn: turn)
        }
    }

    private static func ease(_ t: Double) -> Double { let t = min(1, max(0, t)); return t * t * (3 - 2 * t) }

    /// The gray steps sink as the chart takes over the room above them.
    private static func stepHeight(_ index: Int, open: Double) -> Double { (0.40 + 0.036 * Double(index)) * (1 - 0.45 * open) }

    // MARK: Shader

    func shader(_ library: ShaderLibrary = .default, displayScale: Double, art: ColorCubeArtLayout) -> Shader {
        let layers = Self.layers(frame.pose)
        let middle = layers.reduce(SIMD3<Double>()) { $0 + $1.origin } / 6
        let radius = layers.map { simd_length($0.origin - middle) + 4.35 }.max() ?? 6
        let layerData = layers.flatMap { layer -> [Float] in
            let m = simd_double3x3(layer.turn)
            return [layer.origin, m.columns.0, m.columns.1, m.columns.2].flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
        }
        let colorData = zip(frame.palette.colors[16...], frame.sizes).flatMap { color, size -> [Float] in
            color.components.map { Float(pow($0, 2.2)) } + [Float(size)]
        }
        let light = frame.palette.lightness
        let key = PreviewRGB(1, 0.95, 0.88).mix(PreviewRGB(1, 0.985, 0.95), light).color()
        let panel = Self.panel, ramp = Self.ramp
        return library.colorCube(
            .float2(size), .float4(Self.eye.x, Self.eye.y, Self.eye.z, focal),
            .float4(Self.pitch, displayScale, light, Double(samples)), .float2(centre),
            .float4(panel.foot.x, panel.foot.y, panel.foot.z, panel.tilt),
            .float4(panel.size.width, panel.size.height, frame.dim, Self.ease(frame.pose.open / 0.7)),
            .float4(ramp.left, ramp.front, ramp.width, ramp.depth),
            .float4(middle.x, middle.y, middle.z, radius),
            .float4(art.terminal.minX, art.terminal.minY, art.terminal.width, art.terminal.height),
            .float4(art.room.minX, art.room.minY, art.room.width, art.room.height),
            .color(wood.color()), .color(key),
            .floatArray(layerData), .floatArray(colorData)
        )
    }

    // MARK: Touch

    /// Whether a point is on the cube, or close enough that a drag there means to turn it.
    func isNearCube(_ point: CGPoint) -> Bool {
        let p = Self.cubeCenter + [0, 0.6, 0] - Self.eye, scale = focal / simd_dot(p, Self.forward)
        return hypot(point.x - centre.x - p.x * scale, point.y - centre.y + simd_dot(p, Self.up) * scale) < 5.6 * scale
    }

    /// The color under a point: a block, a gray step, or whatever a word on the screen is printed in.
    func index(at point: CGPoint) -> Int? {
        let x = (point.x - centre.x) / focal, y = (point.y - centre.y) / focal
        let ray = simd_normalize(Self.forward + [x, 0, 0] - Self.up * y)
        var best = Double.infinity, found: Int?

        func box(_ origin: SIMD3<Double>, _ direction: SIMD3<Double>, _ half: SIMD3<Double>) -> Double? {
            let inverse = 1 / direction
            let a = (-half - origin) * inverse, b = (half - origin) * inverse
            let near = simd_reduce_max(simd_min(a, b)), far = simd_reduce_min(simd_max(a, b))
            return far > max(near, 0) ? near : nil
        }

        for (number, layer) in Self.layers(frame.pose).enumerated() {
            let origin = layer.turn.inverse.act(Self.eye - layer.origin), direction = layer.turn.inverse.act(ray)
            for cell in 0..<36 {
                let middle = SIMD3(Double(cell % 6) - 2.5, 0, 2.5 - Double(cell / 6))
                // Out to the middle of the gap, so a finger sliding over the chart never falls between two.
                if let t = box(origin - middle, direction, SIMD3(repeating: 0.5)), t < best { best = t; found = 16 + number * 36 + cell }
            }
        }
        for step in 0..<24 {
            let tall = Self.stepHeight(step, open: Self.ease(frame.pose.open / 0.7)), ramp = Self.ramp
            let middle = SIMD3(ramp.left + (Double(step) + 0.5) * ramp.width, tall / 2, ramp.front + ramp.depth / 2)
            // Taller than drawn: the steps are small, and nothing else stands near them.
            let half = SIMD3(ramp.width / 2, tall / 2 + 0.25, ramp.depth / 2 + 0.2)
            if let t = box(Self.eye - middle, ray, half), t < best { best = t; found = 232 + step }
        }
        if found == nil, frame.pose.open == 0, let uv = glass(Self.eye, ray) {
            return ColorCubeTerminal(palette: frame.palette, state: frame.terminal).index(at: uv)
        }
        return found
    }

    /// Where a ray meets the screen, as a fraction of it.
    private func glass(_ origin: SIMD3<Double>, _ ray: SIMD3<Double>) -> CGPoint? {
        let turn = simd_quatd(angle: -Self.panel.tilt, axis: [1, 0, 0])
        let o = turn.act(origin - Self.panel.foot), d = turn.act(ray)
        guard d.z > 0 else { return nil }
        let p = o + d * ((-0.16 - o.z) / d.z)
        let inner = Self.glassSize
        let uv = CGPoint(x: p.x / inner.width + 0.5, y: 0.5 - (p.y - Self.panel.size.height / 2) / inner.height)
        return CGRect(x: 0, y: 0, width: 1, height: 1).contains(uv) ? uv : nil
    }

    /// The part of the card the open chart covers; the rest still scrolls the page.
    var chartRect: CGRect {
        CGRect(x: centre.x - 172 * k, y: centre.y - 132 * k, width: 336 * k, height: 244 * k)
    }
}
