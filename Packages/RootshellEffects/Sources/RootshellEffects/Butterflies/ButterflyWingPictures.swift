// ButterflyWingPictures.swift
// rootshell

import Metal
import simd

/// One butterfly's painted wings: a slice each for the forewing's upper and
/// under side, then the hindwing's.
nonisolated struct ButterflyWingPictures {
    /// Colour, with distance to the wing's edge in alpha.
    let pigment: MTLTexture
    /// Surface slope, structural colour and opacity.
    let relief: MTLTexture
    /// Each wing's lower corner and size, in forewing lengths.
    let fore: SIMD4<Float>
    let hind: SIMD4<Float>
}

/// Paints wings on the GPU. The whole set takes well under a millisecond, once per visitor.
nonisolated final class ButterflyWingPainter {
    private let device: MTLDevice
    private let fields: MTLComputePipelineState
    private let paint: MTLComputePipelineState

    init(device: MTLDevice, library: MTLLibrary) throws {
        self.device = device
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw ButterflyFailure.missing(name) }
            return try device.makeComputePipelineState(function: function)
        }
        fields = try kernel("butterflyWingFields")
        paint = try kernel("butterflyWingPaint")
    }

    /// Side of a wing picture that stays sharp at `pixels` of forewing length.
    static func resolution(pixels: Double) -> Int {
        min(max(Int((pixels * 1.15 / 64).rounded(.up)) * 64, 192), 768)
    }

    func encode(_ command: MTLCommandBuffer, species: ButterflySpecies, pigments: ButterflyPigments,
                seed: Int32, resolution: Int) throws -> ButterflyWingPictures {
        func picture(_ label: String, format: MTLPixelFormat, slices: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = slices > 1 ? .type2DArray : .type2D
            d.pixelFormat = format
            d.width = resolution; d.height = resolution
            d.arrayLength = slices
            d.mipmapLevelCount = slices > 1 ? Int(log2(Double(resolution))) + 1 : 1
            d.usage = slices > 1 ? [.shaderRead, .shaderWrite, .pixelFormatView] : [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw ButterflyFailure.missing(label) }
            t.label = label
            return t
        }
        let pigment = try picture("Butterfly pigment", format: .rgba8Unorm, slices: 4)
        let relief = try picture("Butterfly relief", format: .rgba8Unorm, slices: 4)
        let fieldA = try picture("Butterfly distances", format: .rgba32Float, slices: 1)
        let fieldB = try picture("Butterfly cells", format: .rgba32Float, slices: 1)
        let plans = [ButterflyWingPlan(species.forewing, hind: false), ButterflyWingPlan(species.hindwing, hind: true)]
        for (hind, plan) in plans.enumerated() {
            guard let encoder = command.makeComputeCommandEncoder() else { throw ButterflyFailure.missing("compute encoder") }
            encoder.label = "Butterfly wing paint"
            var uniforms = ButterflyPlanUniforms(plan)
            func color(_ c: SIMD3<Float>) -> SIMD4<Float> { SIMD4(c, 1) }
            var colors = ButterflyPigmentUniforms(
                ground: color(pigments.ground), second: color(pigments.second), dark: color(pigments.dark),
                light: color(pigments.light), accent: color(pigments.accent), sheen: color(pigments.sheen),
                species: species.rawValue, hind: Int32(hind), seed: seed)
            let grid = MTLSize(width: resolution, height: resolution, depth: 1), group = MTLSize(width: 8, height: 8, depth: 1)
            encoder.setTextures([fieldA, fieldB, pigment, relief], range: 0..<4)
            encoder.setComputePipelineState(fields)
            encoder.setBytes(&uniforms, length: MemoryLayout<ButterflyPlanUniforms>.stride, index: 0)
            encoder.setBytes(plan.outline, length: plan.outline.count * MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.setBytes(plan.veins, length: plan.veins.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            encoder.setBytes(plan.veinWidths, length: plan.veinWidths.count * MemoryLayout<SIMD2<Float>>.stride, index: 3)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
            encoder.setComputePipelineState(paint)
            encoder.setBytes(&colors, length: MemoryLayout<ButterflyPigmentUniforms>.stride, index: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: group)
            encoder.endEncoding()
        }
        // Smaller copies average light, not its encoding, so blurred wings keep their colour.
        guard let bright = pigment.makeTextureView(pixelFormat: .rgba8Unorm_srgb), let blit = command.makeBlitCommandEncoder() else {
            throw ButterflyFailure.missing("wing picture view")
        }
        blit.generateMipmaps(for: bright)
        blit.generateMipmaps(for: relief)
        blit.endEncoding()
        return ButterflyWingPictures(pigment: bright, relief: relief,
                                     fore: SIMD4(lowHalf: plans[0].origin, highHalf: plans[0].extent), hind: SIMD4(lowHalf: plans[1].origin, highHalf: plans[1].extent))
    }
}

nonisolated enum ButterflyFailure: Error { case missing(String) }
