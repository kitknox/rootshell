#if !os(visionOS) && !targetEnvironment(macCatalyst)
import Metal
import UIKit

/// Key and case surfaces lit once by a compute kernel and kept as images, so
/// typing costs no GPU work of its own.
@MainActor
enum TerminalTouchBakedSurface {
    /// One surface to render, and the key its image is cached under.
    struct Job {
        let key: String
        let kernel: String
        /// The kernel's uniform struct, bytes as laid out in the shader.
        let uniforms: Data
        /// Extra rects the kernel reads, such as the openings in a case.
        var rects: [SIMD4<Float>] = []
        let size: CGSize
        let scale: CGFloat

        init<Uniforms>(key: String, kernel: String, uniforms: Uniforms, rects: [SIMD4<Float>] = [], size: CGSize, scale: CGFloat) {
            self.key = key; self.kernel = kernel; self.rects = rects; self.size = size; self.scale = scale
            self.uniforms = withUnsafeBytes(of: uniforms) { Data($0) }
        }
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let value = NSCache<NSString, UIImage>()
        value.countLimit = 200
        value.totalCostLimit = 16 * 1024 * 1024
        return value
    }()
    /// Jobs put off by `batch`; nil outside one.
    private static var waiting: [String: Job]?

    /// Nil when the GPU refuses the work, or while a batch puts it off. Whoever asked asks again.
    static func image(_ job: Job) -> UIImage? {
        if let existing = cache.object(forKey: job.key as NSString) { return existing }
        if waiting != nil { waiting?[job.key] = job; return nil }
        return bake([job])[job.key]
    }

    /// Renders every image `body` finds missing in one trip to the GPU, so a new
    /// keyboard waits once and not for every cap. True if there were any.
    static func batch(_ body: () -> Void) -> Bool {
        guard waiting == nil else { body(); return false }
        waiting = [:]
        body()
        let jobs = waiting ?? [:]
        waiting = nil
        return !bake(Array(jobs.values)).isEmpty
    }

    private static func bake(_ jobs: [Job]) -> [String: UIImage] {
        guard !jobs.isEmpty, let images = Baker.shared?.images(jobs) else { return [:] }
        for (key, image) in images {
            cache.setObject(image, forKey: key as NSString, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
        }
        return images
    }

    @MainActor
    private final class Baker {
        static let shared = Baker()
        private let device: MTLDevice
        private let queue: MTLCommandQueue
        private let library: MTLLibrary
        private var pipelines: [String: MTLComputePipelineState] = [:]

        private init?() {
            guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
                  let library = device.makeDefaultLibrary() else { return nil }
            self.device = device; self.queue = queue; self.library = library
        }

        private func pipeline(_ name: String) -> MTLComputePipelineState? {
            if let existing = pipelines[name] { return existing }
            let made = library.makeFunction(name: name).flatMap { try? device.makeComputePipelineState(function: $0) }
            pipelines[name] = made
            return made
        }

        /// Nil when the GPU refuses the work, as it does in the background.
        func images(_ jobs: [Job]) -> [String: UIImage]? {
            guard let commands = queue.makeCommandBuffer(),
                  let encoder = commands.makeComputeCommandEncoder(dispatchType: .concurrent) else { return nil }
            var outputs: [(job: Job, width: Int, height: Int, pixels: MTLBuffer)] = []
            for job in jobs {
                let width = Int((job.size.width * job.scale).rounded()), height = Int((job.size.height * job.scale).rounded())
                guard width > 0, height > 0, width <= 8192, height <= 8192, let pipeline = pipeline(job.kernel),
                      let pixels = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else { continue }
                var size = SIMD2(UInt32(width), UInt32(height))
                encoder.setComputePipelineState(pipeline)
                encoder.setBuffer(pixels, offset: 0, index: 0)
                job.uniforms.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress { encoder.setBytes(base, length: bytes.count, index: 1) }
                }
                encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
                let rects = job.rects.isEmpty ? [.zero] : job.rects
                encoder.setBytes(rects, length: MemoryLayout<SIMD4<Float>>.stride * rects.count, index: 3)
                let columns = pipeline.threadExecutionWidth
                encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup:
                    MTLSize(width: columns, height: pipeline.maxTotalThreadsPerThreadgroup / columns, depth: 1))
                outputs.append((job, width, height, pixels))
            }
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            guard commands.status == .completed, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            return outputs.reduce(into: [:]) { images, output in
                guard let provider = CGDataProvider(data: Data(bytes: output.pixels.contents(), count: output.pixels.length) as CFData),
                      let image = CGImage(width: output.width, height: output.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: output.width * 4, space: space,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
                images[output.job.key] = UIImage(cgImage: image, scale: output.job.scale, orientation: .up)
            }
        }
    }
}
#endif
