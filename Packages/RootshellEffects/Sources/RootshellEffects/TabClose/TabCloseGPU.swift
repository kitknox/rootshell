import MetalKit
import os

/// The pipelines survive individual closes. Drawables, the snapshot texture and
/// the display link belong to the short-lived view.
@MainActor
final class TabCloseGPU {
    static let shared: TabCloseGPU? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        return TabCloseGPU(device: device, library: library)
    }()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let depth: MTLDepthStencilState?
    private let library: MTLLibrary
    let glassSampleCount: Int
    let particleDepth: MTLDepthStencilState?
    private(set) lazy var bloomKernels = TabCloseBloom.Kernels(device: device, library: library)
    private var states: [Program: MTLRenderPipelineState] = [:]

    init?(device: MTLDevice, library: MTLLibrary) {
        guard let queue = device.makeCommandQueue() else { return nil }
        glassSampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        let depthTest = MTLDepthStencilDescriptor()
        depthTest.depthCompareFunction = .lessEqual
        depthTest.isDepthWriteEnabled = true
        depth = device.makeDepthStencilState(descriptor: depthTest)
        depthTest.isDepthWriteEnabled = false
        particleDepth = device.makeDepthStencilState(descriptor: depthTest)
        self.device = device
        self.queue = queue
        self.library = library
    }

    /// Both UIKit and ImageRenderer can return wide-gamut or grayscale images.
    /// Normalize into a known pixel layout before uploading the mip chain.
    func texture(from image: CGImage) -> MTLTexture? {
        let width = image.width, height = image.height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: true)
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let stride = (width * 4 + 255) & ~255
        guard let buffer = device.makeBuffer(length: stride * height, options: .storageModeShared),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGContext(data: buffer.contents(), width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: space, bitmapInfo: layout),
              let texture = device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return nil }
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        command.commit()
        return texture
    }

    func warm(_ effect: TabCloseEffect) {
        let programs: [Program] = switch effect {
        case .glass: [.plates,.dust,.resolveGlass]
        case .blackHole: [.accretion,.lens]
        case .slime: [.slime,.resolveSlime]
        case .crt: [.crt,.resolveCRT]
        case .off: []
        }
        for program in programs { _ = pipeline(program) }
        _ = bloomKernels
    }

    enum Program {
        case accretion, lens, plates, resolveGlass, dust, slime, resolveSlime, crt, resolveCRT

        var fragment: String {
            switch self {
            case .accretion: "closeAccretionFragment"
            case .lens: "closeBlackHoleFragment"
            case .plates: "closeGlassFragment"
            case .resolveGlass: "closeGlassComposite"
            case .dust: "closeDustFragment"
            case .slime: "closeSlimeFragment"
            case .resolveSlime: "closeSlimeComposite"
            case .crt: "closeCRTFragment"
            case .resolveCRT: "closeCRTComposite"
            }
        }

        var vertex: String {
            switch self {
            case .plates: "closeGlassVertex"
            case .dust: "closeDustVertex"
            default: "closeScreenVertex"
            }
        }
    }

    func pipeline(_ program: Program) -> MTLRenderPipelineState? {
        if let cached = states[program] { return cached }
        guard let vertex = library.makeFunction(name: program.vertex),
              let fragment = library.makeFunction(name: program.fragment) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = program.fragment
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let glassGeometry = program == .plates || program == .dust
        if glassGeometry {
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.rasterSampleCount = glassSampleCount
        }
        let color = descriptor.colorAttachments[0]!
        // The CRT resolve writes extended range straight to an EDR layer.
        let halfFloat = glassGeometry || program == .accretion || program == .slime || program == .crt || program == .resolveCRT
        color.pixelFormat = halfFloat ? .rgba16Float : .bgra8Unorm
        color.isBlendingEnabled = glassGeometry
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do {
            let state = try device.makeRenderPipelineState(descriptor: descriptor)
            states[program] = state
            return state
        } catch {
            Logger.tabClose.error("Tab close pipeline compilation failed: \(error.localizedDescription)")
            return nil
        }
    }
}

extension Logger {
    static let tabClose = Logger(subsystem: Bundle.main.bundleIdentifier ?? "rootshell", category: "TabCloseEffect")
}

/// Built on the main actor, then driven only by the view's render thread.
nonisolated protocol TabCloseSceneRenderer: AnyObject {
    var isFinished: Bool { get }
    /// Peak EDR white over SDR white, set once before the first frame.
    func prepare(headroom: Float)
    func draw(command: MTLCommandBuffer, target: MTLRenderPassDescriptor,
              uniforms: SIMD4<Float>, source: MTLTexture, backdrop: MTLTexture?) -> Bool
}

extension TabCloseSceneRenderer {
    nonisolated func prepare(headroom: Float) {}
}
