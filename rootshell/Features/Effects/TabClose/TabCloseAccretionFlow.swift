import Metal

/// A polar texture follows the gas around the disk. All lensed images read the
/// same instantaneous density and temperature, including the part of the far
/// face visible above and below the shadow.
@MainActor
final class TabCloseAccretionFlow {
    struct Kernels {
        let seed: MTLComputePipelineState
        let advect: MTLComputePipelineState
        let correct: MTLComputePipelineState

        init?(device: MTLDevice, library: MTLLibrary) {
            func pipeline(_ name: String) -> MTLComputePipelineState? {
                guard let function = library.makeFunction(name: name) else { return nil }
                return try? device.makeComputePipelineState(function: function)
            }
            guard let seed = pipeline("closeSeedFlow"),
                  let advect = pipeline("closeAdvectFlow"),
                  let correct = pipeline("closeCorrectFlow") else { return nil }
            self.seed = seed
            self.advect = advect
            self.correct = correct
        }
    }

    private let kernels: Kernels
    private var field: MTLTexture
    private let predictor: MTLTexture
    private var replacement: MTLTexture
    private var lastTime: Float?
    private let seed: Float

    init?(device: MTLDevice, kernels: Kernels, seed: Float) {
        // Wrap around azimuth; the radial dimension is logarithmic so the
        // photon ring and the large outer eddies both have material detail.
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 512,
                                                            height: 160, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead,.shaderWrite]
        guard let field = device.makeTexture(descriptor: desc),
              let predictor = device.makeTexture(descriptor: desc),
              let replacement = device.makeTexture(descriptor: desc) else { return nil }
        self.kernels = kernels
        self.field = field
        self.predictor = predictor
        self.replacement = replacement
        self.seed = seed
    }

    func advance(command: MTLCommandBuffer, to time: Float) -> MTLTexture? {
        guard let lastTime else {
            guard dispatch(kernels.seed, command: command, textures: [field], time: time, delta: 0)
            else { return nil }
            self.lastTime = time
            return field
        }

        // Cap the distance traced in one material update following a dropped
        // display frame. The lens and terminal still use presentation time.
        let delta = min(0.044, max(0, time - lastTime))
        guard delta > 0.0001 else { return field }
        guard dispatch(kernels.advect, command: command, textures: [field,predictor], time: time, delta: delta),
              dispatch(kernels.correct, command: command, textures: [field,predictor,replacement],
                       time: time, delta: delta) else { return nil }
        swap(&field, &replacement)
        self.lastTime = time
        return field
    }

    private func dispatch(_ pipeline: MTLComputePipelineState, command: MTLCommandBuffer,
                          textures: [MTLTexture], time: Float, delta: Float) -> Bool {
        guard let encoder = command.makeComputeCommandEncoder() else { return false }
        var uniforms = SIMD4(time,delta,seed,Float(field.height))
        encoder.label = pipeline.label
        encoder.setComputePipelineState(pipeline)
        for (i,texture) in textures.enumerated() {
            encoder.setTexture(texture,index: i)
        }
        encoder.setBytes(&uniforms,length: MemoryLayout.size(ofValue: uniforms),index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: field.width / 16,height: field.height / 8,depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16,height: 8,depth: 1))
        encoder.endEncoding()
        return true
    }
}
