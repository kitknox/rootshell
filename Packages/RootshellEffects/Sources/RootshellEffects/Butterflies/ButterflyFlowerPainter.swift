// ButterflyFlowerPainter.swift
// rootshell

import Metal
import simd

extension ButterflyFlower {
    func uniforms(width: Double, floor: Double, time: Double) -> ButterflyFlowerUniforms {
        let stem = stem(width: width, floor: floor), face = face
        func point(_ p: SIMD2<Double>, _ z: Double, _ w: Double) -> SIMD4<Float> { SIMD4(Float(p.x), Float(p.y), Float(z), Float(w)) }
        func color(_ r: Float, _ g: Float, _ b: Float) -> SIMD4<Float> { SIMD4(ButterflyPigments.linear(SIMD3(r, g, b)), 1) }
        // Petal count, length, half width and layers; then how they are carried.
        let petals: SIMD4<Float>, carriage: SIMD4<Float>, disc: SIMD4<Float>
        let low: SIMD4<Float>, high: SIMD4<Float>
        switch kind {
        case .coneflower:
            petals = [15, 0.84, 0.135, 1]; carriage = [-0.10, -0.95, 0.10, 0.07]; disc = [0.31, Float(dome), 0.105, 0]
            low = color(0.36, 0.12, 0.05); high = color(0.98, 0.55, 0.12)
        case .cosmos:
            petals = [8, 0.86, 0.330, 1]; carriage = [0.20, -0.38, 0.12, 0.10]; disc = [0.17, Float(dome), 0.055, 0]
            low = color(0.62, 0.38, 0.04); high = color(1.0, 0.86, 0.25)
        case .rudbeckia:
            petals = [13, 0.80, 0.150, 1]; carriage = [0.10, -0.55, 0.12, 0.05]; disc = [0.24, Float(dome), 0.055, 0]
            low = color(0.13, 0.06, 0.04); high = color(0.36, 0.17, 0.08)
        case .aster:
            petals = [21, 0.82, 0.072, 2]; carriage = [0.24, -0.34, 0.10, 0.02]; disc = [0.22, Float(dome), 0.060, 0]
            low = color(0.66, 0.40, 0.05); high = color(1.0, 0.82, 0.20)
        }
        return ButterflyFlowerUniforms(
            foot: point(stem.foot, radius, 1), bend: point(stem.bend, max(radius * 0.036, 0.8), rise), bloom: point(stem.bloom, open, time),
            across: SIMD4(face.act(SIMD3(1, 0, 0)), 0), ahead: SIMD4(face.act(SIMD3(0, 1, 0)), 0), out: SIMD4(face.act(SIMD3(0, 0, 1)), 0),
            petals: petals, carriage: carriage, disc: disc + SIMD4(0, 0, 0, Float(seed)),
            petal: SIMD4(petal, 1), petalTip: SIMD4(petalTip, 1), discLow: low, discHigh: high,
            stem: color(0.40, 0.50, 0.23), leaf: color(0.25, 0.42, 0.18))
    }

    /// Everything it covers, in points, however it sways.
    func bounds(width: Double, floor: Double) -> CGRect {
        let sway = height * 0.05, petals = radius * 1.16 + sway, leaves = radius * 1.55
        let left = min(-leaves, lean - petals), right = max(leaves, lean + petals)
        return CGRect(x: x * width + left, y: floor - height - radius * 1.2 - sway, width: right - left, height: height + radius * 1.2 + sway)
    }

    func draw(_ e: MTLRenderCommandEncoder, assets: ButterflyAssets, tile: ButterflyTileUniforms, width: Double, floor: Double, time: Double) {
        var tile = tile, u = uniforms(width: width, floor: floor, time: time)
        e.setVertexBytes(&tile, length: MemoryLayout<ButterflyTileUniforms>.stride, index: 0)
        e.setFragmentBytes(&tile, length: MemoryLayout<ButterflyTileUniforms>.stride, index: 0)
        e.setVertexBytes(&u, length: MemoryLayout<ButterflyFlowerUniforms>.stride, index: 1)
        e.setFragmentBytes(&u, length: MemoryLayout<ButterflyFlowerUniforms>.stride, index: 1)
        e.setDepthStencilState(assets.solidDepth)
        e.setRenderPipelineState(assets.leaf)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 14 * 4 * 6, instanceCount: 4)
        e.setRenderPipelineState(assets.stem)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 50)
        guard growth > 0.12 else { return }
        e.setRenderPipelineState(assets.petal)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 10 * 6 * 6, instanceCount: Int(u.petals.x * u.petals.w))
        e.setRenderPipelineState(assets.dome)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 18 * 5 * 6)
        e.setRenderPipelineState(assets.floret)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 170)
    }
}
