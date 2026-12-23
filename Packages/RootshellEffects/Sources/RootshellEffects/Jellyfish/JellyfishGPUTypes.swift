// JellyfishGPUTypes.swift
// rootshell

import simd

/// Mirrors JellyfishCommon.h; float4 fields keep both layouts identical.
nonisolated struct JellyfishFrameRecord {
    var region: SIMD4<Float>
    var target: SIMD4<Float>
    var look: SIMD4<Float>
    var glow: SIMD4<Float>
}

nonisolated struct JellyfishBodyRecord {
    var center: SIMD4<Float>
    var side: SIMD4<Float>
    var front: SIMD4<Float>
    var down: SIMD4<Float>
    var gel: SIMD4<Float>
    var pigment: SIMD4<Float>
    var organ: SIMD4<Float>
    var spark: SIMD4<Float>
    var form: SIMD4<Float>
    var sway: SIMD4<Float>
    var optics: SIMD4<Float>
    var flash: SIMD4<Float>
}

nonisolated struct JellyfishRing {
    var outer: SIMD4<Float>
    var inner: SIMD4<Float>
}

nonisolated struct JellyfishStrandRecord {
    var path: SIMD4<Float>
    var look: SIMD4<Float>
}
