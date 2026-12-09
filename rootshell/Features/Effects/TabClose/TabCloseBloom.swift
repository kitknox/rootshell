import Metal

/// A scatter pyramid in linear HDR. The narrow levels catch a moving bevel;
/// the wide levels carry atmospheric light across the silhouette of the disk.
nonisolated final class TabCloseBloom {
    struct Kernels {
        let reduce: MTLComputePipelineState
        let scatter: MTLComputePipelineState

        init?(device: MTLDevice, library: MTLLibrary) {
            guard let reduction = library.makeFunction(name: "closeBloomReduce"),
                  let scattering = library.makeFunction(name: "closeBloomScatter"),
                  let reduce = try? device.makeComputePipelineState(function: reduction),
                  let scatter = try? device.makeComputePipelineState(function: scattering)
            else { return nil }
            self.reduce = reduce
            self.scatter = scatter
        }
    }

    private struct Level {
        let down: MTLTexture
        let up: MTLTexture
    }

    private var levels: [Level] = []
    private let device: MTLDevice
    private let kernels: Kernels
    private let threshold: Float

    init(device: MTLDevice, kernels: Kernels, threshold: Float) {
        self.device = device
        self.kernels = kernels
        self.threshold = threshold
    }

    private func prepare(for source: MTLTexture) -> Bool {
        var width = max(1, (source.width + 1) / 2)
        var height = max(1, (source.height + 1) / 2)
        if levels.first?.down.width == width, levels.first?.down.height == height { return true }

        var newLevels: [Level] = []
        repeat {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                               width: width, height: height, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead,.shaderWrite]
            guard let down = device.makeTexture(descriptor: desc),
                  let up = device.makeTexture(descriptor: desc) else { return false }
            down.label = "Tab close highlight reduction"
            up.label = "Tab close optical scatter"
            newLevels.append(Level(down: down, up: up))
            width = max(1, (width + 1) / 2)
            height = max(1, (height + 1) / 2)
        } while min(width,height) >= 5 && newLevels.count < 7
        levels = newLevels
        return true
    }

    func encode(command: MTLCommandBuffer, source: MTLTexture) -> MTLTexture? {
        guard prepare(for: source) else { return nil }
        var previous = source
        for (i, level) in levels.enumerated() {
            var params = SIMD4(threshold, i == 0 ? Float(1) : 0, 0, 0)
            guard dispatch(command: command, pipeline: kernels.reduce, first: previous, second: nil,
                           output: level.down, params: &params) else { return nil }
            previous = level.down
        }
        // Start at the broadest footprint. Reconstruct gently into the sharp
        // levels, preserving the shape of a highlight at each spatial scale.
        for (i,level) in levels.dropLast().enumerated().reversed() {
            let ratio = Float(i) / Float(max(1,levels.count-1))
            var params = SIMD4(0.62 + 0.17*ratio, 1.05 + 0.30*ratio, 0, 0)
            guard dispatch(command: command, pipeline: kernels.scatter, first: level.down, second: previous,
                           output: level.up, params: &params) else { return nil }
            previous = level.up
        }
        return previous
    }

    private func dispatch(command: MTLCommandBuffer, pipeline: MTLComputePipelineState, first: MTLTexture,
                          second: MTLTexture?, output: MTLTexture, params: inout SIMD4<Float>) -> Bool {
        guard let encoder = command.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(first,index: 0)
        if let second { encoder.setTexture(second,index: 1) }
        encoder.setTexture(output,index: 2)
        encoder.setBytes(&params,length: MemoryLayout.size(ofValue: params),index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: (output.width+7)/8, height: (output.height+7)/8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        return true
    }
}
