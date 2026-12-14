import Metal

nonisolated final class TabCloseCRTRenderer: TabCloseSceneRenderer {
    /// Matches `crtDuration` in TabCloseShaderCommon.h.
    private static let duration: Float = 0.86
    /// Past this the flash stops reading as a phosphor and starts to sting.
    private static let headroomCap: Float = 4

    private let device: MTLDevice
    private let tubePipeline: MTLRenderPipelineState
    private let composite: MTLRenderPipelineState
    private let bloom: TabCloseBloom
    private var radiance: MTLTexture?
    private var headroom: Float = 1
    private(set) var isFinished = false

    @MainActor
    init?(gpu: TabCloseGPU) {
        guard let tubePipeline = gpu.pipeline(.crt), let composite = gpu.pipeline(.resolveCRT),
              let bloomKernels = gpu.bloomKernels else { return nil }
        self.device = gpu.device
        self.tubePipeline = tubePipeline
        self.composite = composite
        // The soft knee starts near 1.06, so only the beam and the spot scatter, never the picture.
        self.bloom = TabCloseBloom(device: gpu.device, kernels: bloomKernels, threshold: 2.0)
    }

    func prepare(headroom: Float) {
        self.headroom = min(max(headroom, 1), Self.headroomCap)
    }

    private func radianceTarget(width: Int, height: Int) -> MTLTexture? {
        if radiance?.width == width, radiance?.height == height { return radiance }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: width, height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget,.shaderRead]
        radiance = device.makeTexture(descriptor: desc)
        radiance?.label = "Picture tube radiance"
        return radiance
    }

    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool {
        var u = uniforms
        // The opening frames must be the tab itself, so a 13-inch pane renders 1:1 too.
        let scale = min(1, 4096 / max(u.x,u.y))
        guard let radiance = radianceTarget(width: max(2,Int(u.x*scale)), height: max(2,Int(u.y*scale)))
        else { return false }
        u.x = Float(radiance.width)
        u.y = Float(radiance.height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = radiance
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Collapse the raster"
        encoder.setRenderPipelineState(tubePipeline)
        encoder.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        encoder.setFragmentTexture(source,index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        guard let glare = bloom.encode(command: command, source: radiance),
              let resolve = command.makeRenderCommandEncoder(descriptor: target) else { return false }
        resolve.label = "Resolve the phosphor into headroom"
        resolve.setRenderPipelineState(composite)
        resolve.setFragmentBytes(&u,length: MemoryLayout.size(ofValue: u),index: 0)
        resolve.setFragmentBytes(&headroom,length: MemoryLayout<Float>.size,index: 1)
        resolve.setFragmentTexture(radiance,index: 0)
        resolve.setFragmentTexture(glare,index: 1)
        resolve.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        resolve.endEncoding()
        isFinished = u.z >= Self.duration
        return true
    }
}
