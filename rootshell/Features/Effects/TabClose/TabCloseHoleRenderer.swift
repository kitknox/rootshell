import Metal

@MainActor
final class TabCloseHoleRenderer: TabCloseSceneRenderer {
    private let gpu: TabCloseGPU
    private let diskPipeline: MTLRenderPipelineState
    private let lensPipeline: MTLRenderPipelineState
    private let dustPipeline: MTLRenderPipelineState
    private let paths: MTLTexture
    private let flow: TabCloseAccretionFlow
    private let bloom: TabCloseBloom
    private let debris: TabCloseParticles
    private(set) var isFinished = false
    private var lightTexture: MTLTexture?

    init?(gpu: TabCloseGPU, width: Int, height: Int, seed: Float) {
        guard let diskPipeline = gpu.pipeline(.accretion), let lensPipeline = gpu.pipeline(.lens),
              let dustPipeline = gpu.pipeline(.orbitalParticles), let paths = gpu.photonPaths,
              let flowKernels = gpu.flowKernels, let bloomKernels = gpu.bloomKernels,
              let flow = TabCloseAccretionFlow(device: gpu.device, kernels: flowKernels, seed: seed)
        else { return nil }
        self.gpu = gpu
        self.diskPipeline = diskPipeline
        self.lensPipeline = lensPipeline
        self.dustPipeline = dustPipeline
        self.paths = paths
        self.flow = flow
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, glass: false)
        let extent = SIMD2(Float(width),Float(height)) / Float(min(width,height))
        self.debris = TabCloseParticles(device: gpu.device, extent: extent, mesh: nil, seed: seed)
        debris.uploadIfNeeded()
    }

    private func lightTarget(width: Int, height: Int) -> MTLTexture? {
        if lightTexture?.width == width, lightTexture?.height == height { return lightTexture }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        lightTexture = gpu.device.makeTexture(descriptor: desc)
        lightTexture?.label = "Accretion radiance and extinction"
        return lightTexture
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // Disk radiance is band-limited by the optical filter. Glyphs, the
        // shadow edge, and ballistic tracer streaks resolve at drawable scale.
        let scale = min(0.62, 960 / max(u.x,u.y))
        guard let light = lightTarget(width: max(2, Int(u.x*scale)), height: max(2, Int(u.y*scale))),
              let gas = flow.advance(command: command, to: u.z) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = light
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let disk = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        disk.label = "Trace the accretion photosphere"
        disk.setRenderPipelineState(diskPipeline)
        disk.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        disk.setFragmentTexture(paths,index: 0)
        disk.setFragmentTexture(gas,index: 1)
        disk.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        disk.endEncoding()

        guard let glare = bloom.encode(command: command, source: light),
              let encoder = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        encoder.label = "Composite the lens and orbital debris"
        encoder.setRenderPipelineState(lensPipeline)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        encoder.setFragmentTexture(source,index: 0)
        encoder.setFragmentTexture(light,index: 1)
        encoder.setFragmentTexture(glare,index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let particles = debris.buffer {
            encoder.setRenderPipelineState(dustPipeline)
            encoder.setVertexBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
            encoder.setVertexBuffer(particles,offset: 0,index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: debris.count)
        }
        encoder.endEncoding()
        isFinished = u.z >= 1.26
        return true
    }
}
