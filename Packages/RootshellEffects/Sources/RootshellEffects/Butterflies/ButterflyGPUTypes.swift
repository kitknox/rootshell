// ButterflyGPUTypes.swift
// rootshell
// Swift copies of the structs in ButterflyShared.h.

import simd

nonisolated struct ButterflyPlanUniforms {
    var origin: SIMD2<Float>
    var extent: SIMD2<Float>
    var marginLength: Float
    var outlineCount: Int32
    var veinCount: Int32
    var marginStart: Int32
    var marginEnd: Int32
    var pad = (Int32(0), Int32(0), Int32(0))
    var ends: (SIMD4<Float>, SIMD4<Float>)

    init(_ plan: ButterflyWingPlan) {
        origin = plan.origin
        extent = plan.extent
        marginLength = plan.marginLength
        outlineCount = Int32(plan.outline.count)
        veinCount = Int32(plan.veins.count)
        marginStart = Int32(plan.marginRange.lowerBound)
        marginEnd = Int32(plan.marginRange.upperBound)
        let e = plan.ends
        ends = (SIMD4(e[0], e[1], e[2], e[3]), SIMD4(e[4], e[5], e[6], e[7]))
    }
}

nonisolated struct ButterflyPigmentUniforms {
    var ground, second, dark, light, accent, sheen: SIMD4<Float>
    var species: Int32
    var hind: Int32
    var seed: Int32
    var pad: Int32 = 0
}

nonisolated struct ButterflyTileUniforms {
    var frame = SIMD4<Float>.zero
    var key = SIMD4<Float>.zero
    var back = SIMD4<Float>.zero
    var keyColor = SIMD4<Float>.zero
    var backColor = SIMD4<Float>.zero
    var ambientHigh = SIMD4<Float>.zero
    var ambientLow = SIMD4<Float>.zero
    var look = SIMD4<Float>.zero
    var ground = SIMD4<Float>.zero
}

nonisolated struct ButterflyUniforms {
    var right = SIMD4<Float>.zero
    var forward = SIMD4<Float>.zero
    var up = SIMD4<Float>.zero
    var place = SIMD4<Float>.zero
    var wings = (SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero, SIMD4<Float>.zero)
    var rects = (SIMD4<Float>.zero, SIMD4<Float>.zero)
    var body = SIMD4<Float>.zero
    var shadow = SIMD4<Float>.zero
    var halo = SIMD4<Float>.zero
    var fur = SIMD4<Float>.zero
    var band = SIMD4<Float>.zero
    var limb = SIMD4<Float>.zero
}

nonisolated struct ButterflyStrand {
    var a, b, c, d: SIMD4<Float>
}

nonisolated struct ButterflyMote {
    var place: SIMD4<Float>
    var color: SIMD4<Float>
}

nonisolated struct ButterflyBodyVertex {
    var position: SIMD4<Float>
    var normal: SIMD4<Float>
}

/// Matches BFHair, whose vectors are packed.
nonisolated struct ButterflyHair {
    var rootAndLength: SIMD4<Float>
    var directionAndTone: SIMD4<Float>
}

nonisolated struct ButterflyFlowerUniforms {
    var foot, bend, bloom: SIMD4<Float>
    var across, ahead, out: SIMD4<Float>
    var petals, carriage, disc: SIMD4<Float>
    var petal, petalTip, discLow, discHigh, stem, leaf: SIMD4<Float>
}
