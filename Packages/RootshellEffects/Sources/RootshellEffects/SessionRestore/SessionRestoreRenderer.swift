import Foundation
import Metal
import simd

/// Draws one frame of `SessionRestoreMotion`.
nonisolated final class SessionRestoreRenderer {
    // Matches Uniforms in SessionRestore.metal.
    private struct Uniforms {
        var center, rotation, scale, bend, camera, size: SIMD4<Float>
        var colors: SessionRestoreIcon.Colors
    }

    private let pipeline: MTLRenderPipelineState

    init(pipeline: MTLRenderPipelineState) { self.pipeline = pipeline }

    static func makePipeline(device: MTLDevice, library: MTLLibrary, design: SessionRestoreIcon.Design) throws -> MTLRenderPipelineState {
        let constants = MTLFunctionConstantValues()
        var value = design.rawValue
        constants.setConstantValue(&value, type: .int, index: 0)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Session restore"
        descriptor.vertexFunction = library.makeFunction(name: "sessionRestoreVertex")
        descriptor.fragmentFunction = try library.makeFunction(name: "sessionRestoreFragment", constantValues: constants)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func encode(_ command: MTLCommandBuffer, target: MTLTexture, pose: SessionRestoreMotion.Pose, icon: SessionRestoreIcon,
                field: Float, isLight: Bool) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let presence = pose.scale.x
        // Too small to see, and the shader divides by it.
        if presence > 0.01 {
            let tangent = field / SessionRestoreMotion.cameraDistance, height = Float(target.height)
            var uniforms = Uniforms(
                center: SIMD4(pose.center, isLight ? 1 : 0), rotation: pose.rotation.vector,
                scale: SIMD4(pose.scale, min(presence, 1)), bend: SIMD4(pose.bend.x, pose.bend.y, pose.pulse, pose.blink),
                camera: SIMD4(SessionRestoreMotion.cameraDistance, tangent, 2 * tangent / height, field),
                size: SIMD4(Float(target.width), height, icon.pattern.rawValue, icon.groundClearness), colors: icon.colors)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        return true
    }
}
