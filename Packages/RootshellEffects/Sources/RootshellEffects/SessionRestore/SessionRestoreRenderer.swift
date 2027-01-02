import Foundation
import Metal
import simd

/// Encoded sRGB, as themes write them.
public nonisolated struct SessionRestorePalette: Equatable, Sendable {
    public var background: SIMD3<Float>
    /// One per slab, repeated when there are more.
    public var lights: [SIMD3<Float>]

    public init(background: SIMD3<Float>, lights: [SIMD3<Float>]) {
        self.background = background
        self.lights = lights.isEmpty ? [SIMD3(0.48, 0.64, 0.97)] : lights
    }

    var isLight: Bool { simd_dot(Self.linear(background), SIMD3(0.2126, 0.7152, 0.0722)) > 0.36 }

    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return SIMD3(one(c.x), one(c.y), one(c.z))
    }
}

/// Draws one frame of `SessionRestoreMotion`.
nonisolated final class SessionRestoreRenderer {
    /// A pane's live picture. Linear ones come from half-float surfaces.
    struct Picture {
        var texture: MTLTexture
        var isLinear: Bool
        /// Where the picture sits in its pane: origin and size as fractions of
        /// it. A resize gives the pane its new size before the picture.
        var place = SIMD4<Float>(0, 0, 1, 1)
    }
    // Match Slab and Uniforms in SessionRestore.metal.
    private struct Slab { var centerLive, rotation, halfRadius, color, eye, misc, picture: SIMD4<Float> }
    private struct Uniforms { var camera, right, up, forward, page, screen, key, size: SIMD4<Float> }

    private let pipeline: MTLRenderPipelineState
    private let blank: MTLTexture

    init?(pipeline: MTLRenderPipelineState) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let blank = pipeline.device.makeTexture(descriptor: descriptor) else { return nil }
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4), bytesPerRow: 4)
        self.pipeline = pipeline
        self.blank = blank
    }

    static func makePipeline(device: MTLDevice, library: MTLLibrary) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Session restore"
        descriptor.vertexFunction = library.makeFunction(name: "sessionRestoreVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "sessionRestoreFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func encode(_ command: MTLCommandBuffer, target: MTLTexture, motion: SessionRestoreMotion,
                slabs: [SessionRestoreMotion.Slab], palette: SessionRestorePalette, pictures: [Int: Picture]) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard !slabs.isEmpty, let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let camera = motion.camera, isLight = palette.isLight
        let page = SessionRestorePalette.linear(palette.background)
        let screen = isLight ? page * 0.985 : page * 0.72 + 0.0016
        let width = Float(target.width), height = Float(target.height)
        var uniforms = Uniforms(
            camera: SIMD4(camera.position, 2 * camera.halfField.y / height),
            right: SIMD4(camera.right, camera.tangent.x), up: SIMD4(camera.up, camera.tangent.y),
            forward: SIMD4(camera.forward, motion.airShadow * (isLight ? 0.42 : 0.55)),
            page: SIMD4(page, isLight ? 1 : 0), screen: SIMD4(screen, motion.ground),
            key: SIMD4(SessionRestorePalette.linear(palette.lights[0]), 0),
            size: SIMD4(width, height, Float(slabs.count), 0))
        let data = slabs.map { slab in
            let picture = pictures[slab.slot]
            return Slab(
                centerLive: SIMD4(slab.center, slab.live), rotation: slab.rotation.vector,
                halfRadius: SIMD4(slab.half, slab.radius),
                color: SIMD4(SessionRestorePalette.linear(palette.lights[slab.color % palette.lights.count]), slab.lamp),
                eye: slab.eye,
                misc: SIMD4(slab.margin, slab.glow, slab.eyeFade, picture.map { $0.isLinear ? 2 : 1 } ?? 0),
                picture: picture?.place ?? SIMD4(0, 0, 1, 1))
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(data, length: MemoryLayout<Slab>.stride * data.count, index: 1)
        for i in 0..<SessionRestoreMotion.maximumSlabs {
            encoder.setFragmentTexture(i < slabs.count ? pictures[slabs[i].slot]?.texture ?? blank : blank, index: i)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}
