import Metal

nonisolated final class TabCloseGlassRenderer: TabCloseSceneRenderer {
    private let device: MTLDevice
    private let depthState: MTLDepthStencilState
    private let particleDepthState: MTLDepthStencilState
    private let sampleCount: Int
    private let platePipeline: MTLRenderPipelineState
    private let dustPipeline: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let bloom: TabCloseBloom
    private let vertices: MTLBuffer
    private let vertexCount: Int
    private let shards: MTLBuffer
    private let dust: MTLBuffer?
    private let dustCount: Int
    /// Impact point in texture coordinates, then the time the last shard leaves.
    private var scene: SIMD4<Float>
    private var color: MTLTexture?
    private var multisampleColor: MTLTexture?
    private var depth: MTLTexture?
    private(set) var isFinished = false

    @MainActor
    init?(gpu: TabCloseGPU, width: Int, height: Int, seed: Float) {
        guard let platePipeline = gpu.pipeline(.plates), let dustPipeline = gpu.pipeline(.dust),
              let composite = gpu.pipeline(.resolveGlass), let bloomKernels = gpu.bloomKernels,
              let depthState = gpu.depth, let particleDepthState = gpu.particleDepth else { return nil }
        let mesh = TabCloseGlassMesh(width: width, height: height, seed: seed)
        let flight = TabCloseGlassFlight(mesh: mesh, seed: seed)
        let particles = TabCloseGlassDust(mesh: mesh, flight: flight, seed: seed)
        func buffer<T>(_ values: [T]) -> MTLBuffer? {
            values.withUnsafeBytes { data in
                guard let base = data.baseAddress else { return nil }
                return gpu.device.makeBuffer(bytes: base, length: data.count, options: .storageModeShared)
            }
        }
        guard let vertices = buffer(mesh.vertices), let shards = buffer(flight.shards) else { return nil }
        self.device = gpu.device
        self.depthState = depthState
        self.particleDepthState = particleDepthState
        self.sampleCount = gpu.glassSampleCount
        self.vertices = vertices
        self.vertexCount = mesh.vertices.count
        self.shards = shards
        self.dust = particles.makeBuffer(device: gpu.device)
        self.dustCount = particles.particles.count
        self.scene = SIMD4(mesh.impact.x, mesh.impact.y, flight.duration, 0)
        self.platePipeline = platePipeline
        self.dustPipeline = dustPipeline
        self.composite = composite
        // Only light brighter than the display itself scatters.
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, threshold: 1.05)
    }

    private func prepare(width: Int, height: Int) -> Bool {
        if color?.width == width, color?.height == height, depth != nil { return true }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        color = device.makeTexture(descriptor: desc)
        if sampleCount > 1 {
            desc.textureType = .type2DMultisample
            desc.sampleCount = sampleCount
            desc.usage = .renderTarget
            #if !targetEnvironment(macCatalyst) && !os(macOS)
            desc.storageMode = .memoryless
            #endif
            multisampleColor = device.makeTexture(descriptor: desc)
            guard multisampleColor != nil else { color = nil; return false }
        }
        desc.pixelFormat = .depth32Float
        desc.usage = .renderTarget
        depth = device.makeTexture(descriptor: desc)
        return color != nil && depth != nil
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // Cap the HDR intermediate on large desktop displays.
        let scale = min(1, 2560 / max(u.x,u.y))
        let width = max(2,Int(u.x*scale)), height = max(2,Int(u.y*scale))
        guard prepare(width: width,height: height), let color, let depth else { return false }
        u.x = Float(width)
        u.y = Float(height)
        guard encodeShards(command: command, uniforms: u, color: color, depth: depth, source: source),
              let glare = bloom.encode(command: command, source: color),
              let resolve = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        resolve.label = "Resolve glass highlights"
        resolve.setRenderPipelineState(composite)
        resolve.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        resolve.setFragmentBytes(&scene,length: MemoryLayout.size(ofValue: scene),index: 1)
        resolve.setFragmentTexture(color,index: 0)
        resolve.setFragmentTexture(glare,index: 1)
        resolve.setFragmentTexture(source,index: 2)
        resolve.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        resolve.endEncoding()
        isFinished = u.z >= scene.z
        return true
    }

    private func encodeShards(command: MTLCommandBuffer, uniforms: SIMD4<Float>,
                              color: MTLTexture, depth: MTLTexture, source: MTLTexture) -> Bool {
        var u = uniforms
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = multisampleColor ?? color
        pass.colorAttachments[0].resolveTexture = multisampleColor == nil ? nil : color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].storeAction = multisampleColor == nil ? .store : .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Pane, shard shadows, glass and dust"
        encoder.setRenderPipelineState(platePipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        encoder.setFragmentBytes(&scene,length: MemoryLayout.size(ofValue: scene),index: 1)
        encoder.setFragmentTexture(source,index: 0)
        encoder.setVertexBuffer(vertices,offset: 0,index: 1)
        encoder.setVertexBuffer(shards,offset: 0,index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount, instanceCount: 3)
        if let dust, dustCount > 0 {
            encoder.setRenderPipelineState(dustPipeline)
            encoder.setDepthStencilState(particleDepthState)
            encoder.setVertexBuffer(dust,offset: 0,index: 1)
            encoder.setVertexBytes(&scene,length: MemoryLayout.size(ofValue: scene),index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: dustCount)
        }
        encoder.endEncoding()
        return true
    }
}
