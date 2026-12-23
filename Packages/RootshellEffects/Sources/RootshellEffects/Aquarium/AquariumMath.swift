// AquariumMath.swift
// rootshell

import Foundation
import simd

// GPU records. The matching structs live at the top of AquariumShaderCommon.h.

/// One vertex of a fish. Reef, kelp and anemone vertices are generated on the GPU.
nonisolated struct AquariumVertex: Sendable {
    var position: SIMD4<Float>  // xyz position; w part (skin, fin, eye)
    var normal: SIMD4<Float>    // xyz normal; w gill-cover flare
    var uv: SIMD4<Float>        // xy texture coordinates; z fin anatomy; w side
    var pivot: SIMD4<Float>     // xyz root of a fin ray or center of an eye; w its length or radius
}

nonisolated struct AquariumInstance: Sendable {
    var model: simd_float4x4
    var parameters: SIMD4<Float> // kind, seed, swim phase, effort
    var detail: SIMD4<Float>     // fish: turn, paired-fin phase, breath, brake; particles: w opacity
}

/// One rock, sponge, plate or coral colony in the still part of the scene.
nonisolated struct AquariumReefItem: Sendable {
    var model: simd_float4x4
    var shape: SIMD4<Float>      // kind, seed, two shape parameters
    var base: SIMD4<Float>       // linear rgb; w roughness
    var accent: SIMD4<Float>     // linear rgb; w accent coverage
}

/// One tapered piece of a branching coral.
nonisolated struct AquariumBranch: Sendable {
    var start: SIMD4<Float>      // xyz; w radius
    var end: SIMD4<Float>        // xyz; w radius
    var growth: SIMD4<Float>     // tip fraction at start and end, seed, rounded end
}

/// A kelp frond on its stipe, or an anemone tentacle on its disc.
nonisolated struct AquariumFrond: Sendable {
    var root: SIMD4<Float>       // xyz; w length
    var direction: SIMD4<Float>  // xyz; w width
    var style: SIMD4<Float>      // seed, twist, stipe wander, curl
}

nonisolated struct AquariumUniforms: Sendable {
    var viewProjection = matrix_identity_float4x4
    var keyProjection = matrix_identity_float4x4
    var skyProjection = matrix_identity_float4x4
    var camera = SIMD4<Float>.zero       // eye; w time
    var light = SIMD4<Float>.zero        // direction toward the light; w strength
    var sky = SIMD4<Float>.zero          // reef sample: sky direction; w weight
    var lightColor = SIMD4<Float>.zero   // rgb; w caustics
    var water = SIMD4<Float>.zero        // rgb scatter; w haze density
    var fill = SIMD4<Float>.zero         // rgb ambient; w shafts
    var grade = SIMD4<Float>.zero        // exposure, saturation, bloom, warm-up fade
    var composition = SIMD4<Float>.zero  // intensity, reading protection, light theme, current
    var frame = SIMD4<Float>.zero        // half width, half height, upward shift, shadow texel
    var plate = SIMD4<Float>.zero        // shown plate scale xy; next plate scale xy
    var blend = SIMD4<Float>.zero        // next plate share, visible height fraction
}

nonisolated extension SIMD4 where Scalar == Float {
    init(_ v: SIMD3<Float>, _ w: Float) { self.init(v.x, v.y, v.z, w) }
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

nonisolated enum AquariumMatrix {
    static func transform(position: SIMD3<Float>, forward: SIMD3<Float> = SIMD3(1, 0, 0), roll: Float = 0,
                          scale: SIMD3<Float> = SIMD3(repeating: 1)) -> simd_float4x4 {
        let x = aqNormalize(forward)
        var z = aqNormalize(simd_cross(x, SIMD3(0, 1, 0)), fallback: SIMD3(0, 0, 1))
        var y = simd_cross(z, x)
        if roll != 0 {
            let turn = simd_quatf(angle: roll, axis: x)
            y = turn.act(y); z = turn.act(z)
        }
        return simd_float4x4(SIMD4(x * scale.x, 0), SIMD4(y * scale.y, 0), SIMD4(z * scale.z, 0), SIMD4(position, 1))
    }

    /// Reef pieces: turn about the vertical, then lean toward `lean`.
    static func placed(at position: SIMD3<Float>, turn: Float = 0, lean: SIMD2<Float> = .zero,
                       scale: SIMD3<Float>) -> simd_float4x4 {
        let up = simd_normalize(SIMD3(lean.x, 1, lean.y))
        let rotation = simd_float3x3(simd_quatf(from: SIMD3(0, 1, 0), to: up) * simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)))
        return simd_float4x4(SIMD4(rotation.columns.0 * scale.x, 0), SIMD4(rotation.columns.1 * scale.y, 0),
                             SIMD4(rotation.columns.2 * scale.z, 0), SIMD4(position, 1))
    }

    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>) -> simd_float4x4 {
        let z = aqNormalize(eye - target)
        let x = aqNormalize(simd_cross(abs(z.y) > 0.99 ? SIMD3(0, 0, -1) : SIMD3(0, 1, 0), z))
        let y = simd_cross(z, x)
        return simd_float4x4(SIMD4(x.x, y.x, z.x, 0), SIMD4(x.y, y.y, z.y, 0), SIMD4(x.z, y.z, z.z, 0),
                             SIMD4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1))
    }

    /// Right-handed view space, Metal depth 0...1. `tangent` is the half extent at unit distance.
    static func perspective(tangent: SIMD2<Float>, near: Float, far: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(1 / tangent.x, 0, 0, 0), SIMD4(0, 1 / tangent.y, 0, 0),
                      SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, near * far / (near - far), 0))
    }

    static func orthographic(halfWidth: Float, halfHeight: Float, near: Float, far: Float) -> simd_float4x4 {
        simd_float4x4(SIMD4(1 / halfWidth, 0, 0, 0), SIMD4(0, 1 / halfHeight, 0, 0),
                      SIMD4(0, 0, 1 / (near - far), 0), SIMD4(0, 0, near / (near - far), 1))
    }

    /// Slides clip space by a fraction of the viewport, for any w.
    static func slide(_ offset: SIMD2<Float>) -> simd_float4x4 {
        simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(offset.x, offset.y, 0, 1))
    }
}

nonisolated func aqNormalize(_ v: SIMD3<Float>, fallback: SIMD3<Float> = SIMD3(1, 0, 0)) -> SIMD3<Float> {
    let length = simd_length(v)
    return length > 0.00001 && length.isFinite ? v / length : fallback
}
nonisolated func aqLimit(_ v: SIMD3<Float>, _ maximum: Float) -> SIMD3<Float> {
    let length = simd_length(v)
    return length > maximum ? v * (maximum / max(length, 0.00001)) : v
}
nonisolated func aqSmooth(_ low: Float, _ high: Float, _ x: Float) -> Float {
    let t = min(max((x - low) / (high - low), 0), 1)
    return t * t * (3 - 2 * t)
}

nonisolated struct AquariumRandom: Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Float { Float(next() >> 40) / 16_777_216 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
}

/// The height of the open sand, matching `aqDune` in AquariumShaderCommon.h.
nonisolated enum AquariumSeabed {
    static func height(_ x: Float, _ z: Float) -> Float {
        AquariumTank.floor + 0.17 * noise(SIMD3(x * 0.23, z * 0.30, 3.1)) + 0.07 * noise(SIMD3(x * 0.55, z * 0.7, 9.4))
    }

    private static func hash(_ p: SIMD3<Int32>) -> SIMD3<Float> {
        var v = SIMD3<UInt32>(truncatingIfNeeded: p) &* 1_664_525 &+ 1_013_904_223
        func mix() { v.x &+= v.y &* v.z; v.y &+= v.z &* v.x; v.z &+= v.x &* v.y }
        mix()
        v ^= v &>> 16
        mix()
        return SIMD3<Float>(v) / 4_294_967_296
    }
    static func noise(_ p: SIMD3<Float>) -> Float {
        let low = p.rounded(.down), f = p - low, cell = SIMD3<Int32>(low)
        let u = f * f * f * (f * (f * 6 - 15) + 10)
        func corner(_ x: Int32, _ y: Int32, _ z: Int32) -> Float {
            let o = SIMD3(x, y, z)
            return simd_dot(hash(cell &+ o) * 2 - 1, f - SIMD3<Float>(o))
        }
        func along(_ y: Int32, _ z: Int32) -> Float { simd_mix(corner(0, y, z), corner(1, y, z), u.x) }
        return simd_mix(simd_mix(along(0, 0), along(1, 0), u.y), simd_mix(along(0, 1), along(1, 1), u.y), u.z) * 1.15
    }
}

/// One piece of live rock, for finding its surface without the GPU.
nonisolated struct AquariumRock: Sendable {
    let model: simd_float4x4, inverse: simd_float4x4, seed: Float
    init(model: simd_float4x4, seed: Float) { self.model = model; inverse = model.inverse; self.seed = seed }

    /// The surface along `n`, matching the broad shape of `aqRockPoint` in
    /// AquariumReef.metal. Its pits and knobs are left out.
    private func surface(_ n: SIMD3<Float>) -> SIMD3<Float> {
        let q = n * 1.15 + SIMD3(7.13, 3.71, 5.29) * seed
        let warp = SIMD3(AquariumSeabed.noise(q * 1.25), AquariumSeabed.noise(q * 1.25 + 31.7), AquariumSeabed.noise(q * 1.25 + 67.1))
        let w = q + warp * 0.35, crease = max(1 - abs(AquariumSeabed.noise(w * 1.7)) * 1.9, 0)
        let radius = 0.92 + 0.20 * AquariumSeabed.noise(q * 0.9 + 5) + 0.11 * AquariumSeabed.noise(w * 2.2) - 0.17 * crease * crease * crease
        return n * radius + warp * 0.15
    }
    /// How far out `p` is, where 1 is the surface, and the surface point beneath it.
    func probe(_ p: SIMD3<Float>) -> (depth: Float, surface: SIMD3<Float>) {
        let q = (inverse * SIMD4(p, 1)).xyz, on = surface(aqNormalize(q, fallback: SIMD3(0, 1, 0)))
        return (simd_length(q) / max(simd_length(on), 0.1), (model * SIMD4(on, 1)).xyz)
    }
}

/// Accumulates a continuous phase; never derives position from time * current speed.
/// Long gaps are discarded, not replayed, so resume never teleports the animals.
nonisolated struct AquariumClock {
    private(set) var time: Double = 0
    private var last: Double?
    mutating func suspend() { last = nil }
    mutating func advance(now: Double, speed: Double, paused: Bool) -> Double {
        guard now.isFinite else { last = nil; return 0 }
        guard !paused else { last = nil; return 0 }
        defer { last = now }
        guard let previous = last else { return 0 }
        let elapsed = now - previous
        guard elapsed >= 0, elapsed <= 0.25 else { return 0 }
        let delta = elapsed * AquariumConfiguration.finite(speed, 0...2, fallback: 1)
        time += delta
        return delta
    }
}
