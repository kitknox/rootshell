import Metal

nonisolated final class TabCloseHoleRenderer: TabCloseSceneRenderer {
    /// Matches `holeDuration` in TabCloseShaderCommon.h.
    private static let duration: Float = 1.78

    private let device: MTLDevice
    private let diskPipeline: MTLRenderPipelineState
    private let lensPipeline: MTLRenderPipelineState
    private let bloom: TabCloseBloom
    private(set) var isFinished = false
    private var lightTexture: MTLTexture?

    @MainActor
    init?(gpu: TabCloseGPU) {
        guard let diskPipeline = gpu.pipeline(.accretion), let lensPipeline = gpu.pipeline(.lens),
              let bloomKernels = gpu.bloomKernels else { return nil }
        self.device = gpu.device
        self.diskPipeline = diskPipeline
        self.lensPipeline = lensPipeline
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, threshold: 0.30)
    }

    private func lightTarget(width: Int, height: Int) -> MTLTexture? {
        if lightTexture?.width == width, lightTexture?.height == height { return lightTexture }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        lightTexture = device.makeTexture(descriptor: desc)
        lightTexture?.label = "Accretion radiance and extinction"
        return lightTexture
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // The disk is band-limited by its own glow. Text and the shadow edge
        // resolve in the lens pass at drawable scale.
        let scale = min(0.75, 1280 / max(u.x,u.y))
        guard let light = lightTarget(width: max(2, Int(u.x*scale)), height: max(2, Int(u.y*scale)))
        else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = light
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let disk = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        disk.label = "Trace the accretion disk"
        disk.setRenderPipelineState(diskPipeline)
        disk.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        disk.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        disk.endEncoding()

        guard let glare = bloom.encode(command: command, source: light),
              let encoder = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        encoder.label = "Lens the outgoing and revealed tabs"
        encoder.setRenderPipelineState(lensPipeline)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        var hasSuccessor: Float = backdrop == nil ? 0 : 1
        encoder.setFragmentBytes(&hasSuccessor,length: MemoryLayout<Float>.size,index: 1)
        encoder.setFragmentTexture(source,index: 0)
        encoder.setFragmentTexture(light,index: 1)
        encoder.setFragmentTexture(glare,index: 2)
        encoder.setFragmentTexture(backdrop ?? source,index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        isFinished = u.z >= Self.duration
        return true
    }
}
