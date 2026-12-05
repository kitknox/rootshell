import Metal

@MainActor
final class TabCloseGlassRenderer: TabCloseSceneRenderer {
    private let gpu: TabCloseGPU
    private let platePipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let bloom: TabCloseBloom
    private let vertices: MTLBuffer
    private let vertexCount: Int
    private let dynamics: TabCloseGlassDynamics
    private let debris: TabCloseParticles
    private var color: MTLTexture?
    private var multisampleColor: MTLTexture?
    private var depth: MTLTexture?
    private(set) var isFinished = false

    init?(gpu: TabCloseGPU, width: Int, height: Int, seed: Float) {
        guard let platePipeline = gpu.pipeline(.plates), let particlePipeline = gpu.pipeline(.glassParticles),
              let composite = gpu.pipeline(.resolveGlass), let bloomKernels = gpu.bloomKernels,
              gpu.depth != nil, gpu.particleDepth != nil else { return nil }
        let mesh = TabCloseGlassMesh(width: width, height: height, seed: seed)
        guard let vertices = mesh.vertices.withUnsafeBytes({ data -> MTLBuffer? in
            guard let base = data.baseAddress else { return nil }
            return gpu.device.makeBuffer(bytes: base,length: data.count,options: .storageModeShared)
        }) else { return nil }
        self.gpu = gpu
        self.vertices = vertices
        self.vertexCount = mesh.vertices.count
        self.platePipeline = platePipeline
        self.particlePipeline = particlePipeline
        self.composite = composite
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, glass: true)
        self.dynamics = TabCloseGlassDynamics(mesh: mesh)
        self.debris = TabCloseParticles(device: gpu.device, extent: mesh.extent, mesh: mesh, seed: seed)
    }

    private func prepare(width: Int, height: Int) -> Bool {
        if color?.width == width, color?.height == height, depth != nil { return true }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        color = gpu.device.makeTexture(descriptor: desc)
        if gpu.glassSampleCount > 1 {
            desc.textureType = .type2DMultisample
            desc.sampleCount = gpu.glassSampleCount
            desc.usage = .renderTarget
            #if !targetEnvironment(macCatalyst) && !os(macOS)
            desc.storageMode = .memoryless
            #endif
            multisampleColor = gpu.device.makeTexture(descriptor: desc)
            guard multisampleColor != nil else { color = nil; return false }
        }
        desc.pixelFormat = .depth32Float
        desc.usage = .renderTarget
        depth = gpu.device.makeTexture(descriptor: desc)
        return color != nil && depth != nil
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // Cap the HDR intermediate on large desktop displays. The original
        // capture and physical simulation are independent of this allocation.
        let scale = min(1, 1920 / max(u.x,u.y))
        let width = max(2,Int(u.x*scale)), height = max(2,Int(u.y*scale))
        guard prepare(width: width,height: height), let color, let depth else { return false }
        u.x = Float(width)
        u.y = Float(height)
        dynamics.advance(to: u.z)
        debris.emitContacts(dynamics.contacts)
        debris.uploadIfNeeded()
        // Glass particles use the fourth slot as time since the pile formed.
        // Their own ballistic landing time still gates each chip's final descent.
        u.w = dynamics.pileFormedAt.map { u.z - $0 } ?? -1
        guard encodeShards(command: command, uniforms: u, color: color, depth: depth,
                           source: source, backdrop: backdrop),
              let glare = bloom.encode(command: command, source: color),
              let resolve = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        resolve.label = "Resolve glass highlights"
        resolve.setRenderPipelineState(composite)
        resolve.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        resolve.setFragmentTexture(color,index: 0)
        resolve.setFragmentTexture(glare,index: 1)
        resolve.setFragmentTexture(source,index: 2)
        resolve.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        resolve.endEncoding()
        if let clear = dynamics.floorClearAt, let pile = dynamics.pileFormedAt {
            isFinished = u.z >= max(clear, debris.clearTime(pileFormedAt: pile))
        }
        return true
    }

    private func encodeShards(command: MTLCommandBuffer, uniforms: SIMD4<Float>,
                              color: MTLTexture, depth: MTLTexture,
                              source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        guard let bodies = dynamics.poses.withUnsafeBytes({ data -> MTLBuffer? in
            guard let base = data.baseAddress else { return nil }
            return gpu.device.makeBuffer(bytes: base,length: data.count,options: .storageModeShared)
        }) else { return false }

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
        encoder.label = "Glass, contact shadows and impact debris"
        encoder.setRenderPipelineState(platePipeline)
        encoder.setDepthStencilState(gpu.depth)
        encoder.setVertexBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        var hasBackdrop: Float = backdrop == nil ? 0 : 1
        encoder.setFragmentBytes(&hasBackdrop,length: MemoryLayout<Float>.size,index: 1)
        encoder.setFragmentTexture(source,index: 0)
        encoder.setFragmentTexture(backdrop ?? source,index: 1)
        encoder.setVertexBuffer(vertices,offset: 0,index: 1)
        encoder.setVertexBuffer(bodies,offset: 0,index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount, instanceCount: 3)
        if let particles = debris.buffer {
            encoder.setRenderPipelineState(particlePipeline)
            encoder.setDepthStencilState(gpu.particleDepth)
            encoder.setVertexBuffer(particles,offset: 0,index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: debris.count)
        }
        encoder.endEncoding()

        return true
    }
}
