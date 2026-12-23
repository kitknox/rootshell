// SolarGPUTypes.swift
// rootshell

import Foundation

// SIMD4-only records keep Swift and Metal layouts identical. The matching
// structs are in SolarShared.h, SolarWater.metal, and SolarWildlife.metal.
nonisolated struct SolarUniforms: Sendable {
    var view = SIMD4<Float>.zero          // target width, height (px), its top in scene px, px per point
    var stage = SIMD4<Float>.zero         // scene width, visible height, horizon y, focal length (px)
    var clock = SIMD4<Float>.zero         // water time, sky time (s), frame index, share of direct light through the weather
    var sun = SIMD4<Float>.zero           // direction as drawn, true altitude (rad)
    var moon = SIMD4<Float>.zero          // direction as drawn, lit strength
    var sunDisc = SIMD4<Float>.zero       // centre (px), radius (px), visibility
    var moonDisc = SIMD4<Float>.zero      // centre (px), radius (px), visibility
    var sunLight = SIMD4<Float>.zero      // sunlight reaching the sea, exposure
    var cloudLight = SIMD4<Float>.zero    // key light on low cloud, 1 when the moon is the key
    var cirrusLight = SIMD4<Float>.zero   // key light on high cloud, how far clouds have faded in
    var skyLight = SIMD4<Float>.zero      // ambient for cloud and sea, night 0...1
    var moonLight = SIMD4<Float>.zero     // moonlight, star visibility
    var composition = SIMD4<Float>.zero   // sky coverage, sea coverage, light theme, glare
    var cloudCamera = SIMD4<Float>.zero   // scene width, horizon y, focal length of the keyframes, A to B blend
    var cloudShift = SIMD4<Float>.zero    // drift since keyframe A xz, since B xz, over the layer's height
    var cloudField = SIMD4<Float>.zero    // drift origin of the keyframe being painted xz (km), evolution, seed
    var cloudShape = SIMD4<Float>.zero    // cumulus cover, height (km), altocumulus cover, cirrus cover
    var water = SIMD4<Float>.zero         // camera height (m), wave amplitude, reflection, foam
    var cascades = SIMD4<Float>.zero      // patch sizes (m)
    var wind = SIMD4<Float>.zero          // direction xz, speed (m/s), swell
    var whale = SIMD4<Float>.zero         // foam round the whale: centre xz, half length (m), strength
    var whaleSplash = SIMD4<Float>.zero   // where a breach landed: centre xz (m), age (s), strength
    var whaleHeading = SIMD4<Float>(1, 0, 0, 0)   // heading xz, flipper and fluke angles
    var equatorialX = SIMD4<Float>.zero   // rows taking equatorial vectors to scene space
    var equatorialY = SIMD4<Float>.zero
    var equatorialZ = SIMD4<Float>.zero
    var moonAxes = SIMD4<Float>.zero      // lunar north on screen (cos, sin), bright limb (cos, sin)
    var moonPhase = SIMD4<Float>.zero     // cos and sin of the phase angle, earthshine, maria
    var air = SIMD4<Float>.zero           // aerosol amount, ocean on, arc track, twinkle
    var arc = SIMD4<Float>.zero           // centre x, horizon y, radii (px)
    var meteor = SIMD4<Float>.zero        // head (px), direction
    var meteorTail = SIMD4<Float>.zero    // length (px), brightness, reserved, reserved
    var weather = SIMD4<Float>.zero       // overcast, fog, rain, snow
    var hazeTint = SIMD4<Float>(1, 1, 1, 0)   // rgb, how far heaps have melted into a sheet
    var joint = SIMD4<Float>.zero         // where the two layers cross-fade: top, height (px), 1 upper or 2 lower layer
    var cloudForm = SIMD4<Float>(1.25, 0, 0, 0)   // low base (km), 1 for a real sky, density, middle cloud melted into a sheet
    var flash = SIMD4<Float>.zero         // lightning: where it leaves the cloud (px), radiance, brightness 0...1
}

/// One draw of falling rain, snow, or sleet.
nonisolated struct SolarFall: Sendable {
    var batch: SIMD4<Float>               // kind, count, wind across the screen, wind speed
    var color: SIMD4<Float>               // display rgb, gustiness
}

nonisolated struct SolarWaveParams: Sendable {
    var cascades: SIMD4<Float>
    var wind: SIMD4<Float>
    var step: SIMD4<Float>                // time (s), dt (s), foam kept, seed
}

nonisolated struct SolarStar: Sendable {
    var equatorial: SIMD4<Float>          // unit vector, visual magnitude
    var color: SIMD4<Float>               // rgb, twinkle seed
}

nonisolated struct SolarSprayRecord: Sendable {
    var origin: SIMD4<Float>              // xyz, kind
    var direction: SIMD4<Float>           // xyz, age (s)
    var style: SIMD4<Float>               // strength, seed, life (s), count
}

nonisolated func solarV4(_ v: SIMD3<Float>, _ w: Float = 0) -> SIMD4<Float> { SIMD4(v.x, v.y, v.z, w) }

nonisolated extension SIMD3 where Scalar == Float {
    var length: Float { (self * self).sum().squareRoot() }
    var normalized: SIMD3 { let l = length; return l > 1e-9 ? self / l : SIMD3(0, 0, 1) }
    func dot(_ o: SIMD3) -> Float { (self * o).sum() }
    func cross(_ o: SIMD3) -> SIMD3 {
        SIMD3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }
}
