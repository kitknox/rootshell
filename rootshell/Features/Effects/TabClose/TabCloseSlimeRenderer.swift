import Metal

nonisolated final class TabCloseSlimeRenderer: TabCloseSceneRenderer {
    /// Matches `slimeDuration` in TabCloseShaderCommon.h.
    private static let duration: Float = 2.0

    private let device: MTLDevice
    private let gooPipeline: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let bloom: TabCloseBloom
    private var goo: MTLTexture?
    private(set) var isFinished = false

    @MainActor
    init?(gpu: TabCloseGPU) {
        guard let gooPipeline = gpu.pipeline(.slime), let composite = gpu.pipeline(.resolveSlime),
              let bloomKernels = gpu.bloomKernels else { return nil }
        self.device = gpu.device
        self.gooPipeline = gooPipeline
        self.composite = composite
        // Only glints brighter than the display scatter.
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, threshold: 1.4)
    }

    private func gooTarget(width: Int, height: Int) -> MTLTexture? {
        if goo?.width == width, goo?.height == height { return goo }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        goo = device.makeTexture(descriptor: desc)
        goo?.label = "Slime radiance"
        return goo
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // Text stays legible in the gel, so this pass runs at drawable scale up to a cap.
        let scale = min(1, 2560 / max(u.x,u.y))
        guard let goo = gooTarget(width: max(2,Int(u.x*scale)), height: max(2,Int(u.y*scale))) else { return false }
        u.x = Float(goo.width)
        u.y = Float(goo.height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = goo
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Melt, drip and light the slime"
        encoder.setRenderPipelineState(gooPipeline)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        var hasSuccessor: Float = backdrop == nil ? 0 : 1
        encoder.setFragmentBytes(&hasSuccessor,length: MemoryLayout<Float>.size,index: 1)
        encoder.setFragmentTexture(source,index: 0)
        encoder.setFragmentTexture(backdrop ?? source,index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        guard let glare = bloom.encode(command: command, source: goo),
              let resolve = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        resolve.label = "Resolve slime glints"
        resolve.setRenderPipelineState(composite)
        resolve.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        resolve.setFragmentTexture(goo,index: 0)
        resolve.setFragmentTexture(glare,index: 1)
        resolve.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        resolve.endEncoding()
        isFinished = u.z >= Self.duration
        return true
    }
}
