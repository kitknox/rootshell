// ButterflyAssets.swift
// rootshell

import Metal
import simd

/// Pipelines and meshes every butterfly shares.
nonisolated final class ButterflyAssets: @unchecked Sendable {
    static let sampleCount = 4
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float

    let device: MTLDevice
    let queue: MTLCommandQueue
    let painter: ButterflyWingPainter
    let wing: MTLRenderPipelineState
    let glow: MTLRenderPipelineState
    let body: MTLRenderPipelineState
    let hair: MTLRenderPipelineState
    let strand: MTLRenderPipelineState
    let mote: MTLRenderPipelineState
    let petal: MTLRenderPipelineState
    let dome: MTLRenderPipelineState
    let floret: MTLRenderPipelineState
    let stem: MTLRenderPipelineState
    let leaf: MTLRenderPipelineState
    /// Nearer surfaces win and are remembered.
    let solidDepth: MTLDepthStencilState
    /// Drawn in order, without a trace in depth.
    let looseDepth: MTLDepthStencilState
    let bodyVertices: MTLBuffer
    let bodyIndices: MTLBuffer
    let bodyIndexCount: Int
    let hairs: MTLBuffer
    let hairCount: Int

    static let gridVertices = 14 * 14 * 6

    init(device: MTLDevice, library: MTLLibrary? = nil) throws {
        guard let queue = device.makeCommandQueue(), let library = library ?? device.makeDefaultLibrary() else {
            throw ButterflyFailure.missing("Metal queue or library")
        }
        queue.label = "Butterflies"
        self.device = device
        self.queue = queue
        painter = try ButterflyWingPainter(device: device, library: library)

        func pipeline(_ vertex: String, _ fragment: String, union: Bool = false, input: MTLVertexDescriptor? = nil) throws -> MTLRenderPipelineState {
            guard let v = library.makeFunction(name: vertex), let f = library.makeFunction(name: fragment) else {
                throw ButterflyFailure.missing(fragment)
            }
            let d = MTLRenderPipelineDescriptor()
            d.label = fragment
            d.vertexFunction = v
            d.fragmentFunction = f
            d.vertexDescriptor = input
            d.rasterSampleCount = Self.sampleCount
            d.depthAttachmentPixelFormat = Self.depthFormat
            let color = d.colorAttachments[0]!
            color.pixelFormat = Self.colorFormat
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = union ? .one : .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = union ? .one : .oneMinusSourceAlpha
            // Overlapping halos and shadows merge instead of doubling up.
            color.rgbBlendOperation = union ? .max : .add
            color.alphaBlendOperation = union ? .max : .add
            return try device.makeRenderPipelineState(descriptor: d)
        }
        let bodyInput = MTLVertexDescriptor()
        bodyInput.attributes[0].format = .float4
        bodyInput.attributes[1].format = .float4
        bodyInput.attributes[1].offset = 16
        bodyInput.layouts[0].stride = MemoryLayout<ButterflyBodyVertex>.stride
        wing = try pipeline("butterflyWingVertex", "butterflyWing")
        glow = try pipeline("butterflyGlowVertex", "butterflyGlow", union: true)
        body = try pipeline("butterflyBodyVertex", "butterflyBody", input: bodyInput)
        hair = try pipeline("butterflyHairVertex", "butterflyHair")
        strand = try pipeline("butterflyStrandVertex", "butterflyStrand")
        mote = try pipeline("butterflyMoteVertex", "butterflyMote")
        petal = try pipeline("butterflyPetalVertex", "butterflyPetal")
        dome = try pipeline("butterflyDomeVertex", "butterflyDome")
        floret = try pipeline("butterflyFloretVertex", "butterflyFloret")
        stem = try pipeline("butterflyStemVertex", "butterflyStem")
        leaf = try pipeline("butterflyLeafVertex", "butterflyLeaf")

        func depth(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw ButterflyFailure.missing("depth state") }
            return state
        }
        solidDepth = try depth(.lessEqual, write: true)
        looseDepth = try depth(.always, write: false)

        func buffer<T>(_ array: [T], _ label: String) throws -> MTLBuffer {
            guard let b = array.withUnsafeBytes({ bytes in
                bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
            }) else { throw ButterflyFailure.missing(label) }
            b.label = label
            return b
        }
        let mesh = ButterflyBody.mesh(), fur = ButterflyBody.fur()
        bodyVertices = try buffer(mesh.vertices, "Butterfly body")
        bodyIndices = try buffer(mesh.indices, "Butterfly body indices")
        bodyIndexCount = mesh.indices.count
        hairs = try buffer(fur, "Butterfly fur")
        hairCount = fur.count
    }
}
