// SolarGPUContext.swift
// rootshell

import Foundation
import Metal

/// Pipelines, noise, stars, and meshes, built once and shared by every Solar
/// surface. Released when the last scene goes away. Used on one thread.
nonisolated final class SolarGPUContext: @unchecked Sendable {
    nonisolated enum Failure: Error { case unavailable(String) }

    static let sampleCount = 4

    let device: MTLDevice
    let queue: MTLCommandQueue
    let transmittance: MTLComputePipelineState
    let multiScatter: MTLComputePipelineState
    let skyView: MTLComputePipelineState
    let cloudTile: MTLComputePipelineState
    let waveSpectrum: MTLComputePipelineState
    let waveRows: MTLComputePipelineState
    let waveColumns: MTLComputePipelineState
    let waveMips: MTLComputePipelineState
    let backdrop: MTLRenderPipelineState
    let mirror: MTLRenderPipelineState
    let sky: MTLRenderPipelineState
    let sea: MTLRenderPipelineState
    let stillWater: MTLRenderPipelineState
    let moon: MTLRenderPipelineState
    let star: MTLRenderPipelineState
    let meteor: MTLRenderPipelineState
    let arc: MTLRenderPipelineState
    let joint: MTLRenderPipelineState
    let bird: MTLRenderPipelineState
    let birdReflection: MTLRenderPipelineState
    let whale: MTLRenderPipelineState
    let spray: MTLRenderPipelineState
    let bolt: MTLRenderPipelineState
    let fall: MTLRenderPipelineState
    let depthIgnored: MTLDepthStencilState
    let depthNearest: MTLDepthStencilState
    /// Tests against the scene without joining it, for spray.
    let depthTested: MTLDepthStencilState
    /// 128³ tileable volume: billows, fine Worley, smooth, ridged.
    let shapeNoise: MTLTexture
    /// 32³ tileable volume for eroding cloud edges.
    let detailNoise: MTLTexture
    let stars: MTLBuffer
    let starCount: Int
    let birdVertices: MTLBuffer
    let birdIndices: MTLBuffer
    let birdRanges: [SolarMeshRange]
    let whaleVertices: MTLBuffer
    let whaleIndices: MTLBuffer
    let whaleIndexCount: Int

    private let library: MTLLibrary
    /// Touched only on EffectRenderThread.
    private nonisolated(unsafe) static weak var cached: SolarGPUContext?
    private var galaxyMap: MTLTexture?
    private var moonMap: MTLTexture?
    private let emptyMap: MTLTexture

    /// The context every surface shares. Call on EffectRenderThread.
    static func shared(device: MTLDevice, stars: [SolarStar]) throws -> SolarGPUContext {
        if let cached { return cached }
        guard let library = device.makeDefaultLibrary() else { throw Failure.unavailable("Default library") }
        let context = try SolarGPUContext(device: device, library: library, stars: stars)
        cached = context
        return context
    }

    init(device: MTLDevice, library: MTLLibrary, stars records: [SolarStar]) throws {
        self.device = device
        self.library = library
        guard let queue = device.makeCommandQueue() else { throw Failure.unavailable("Metal queue") }
        queue.label = "Solar"
        self.queue = queue

        func kernel(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw Failure.unavailable(name) }
            return try device.makeComputePipelineState(function: function)
        }
        enum Blend { case none, over, add, scale, layer }
        func pipeline(_ vertex: String, _ fragment: String, formats: [MTLPixelFormat] = [.bgra8Unorm],
                      blend: Blend = .none, onScreen: Bool = true) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = fragment
            guard let v = library.makeFunction(name: vertex), let f = library.makeFunction(name: fragment) else {
                throw Failure.unavailable(fragment)
            }
            descriptor.vertexFunction = v
            descriptor.fragmentFunction = f
            for (i, format) in formats.enumerated() { descriptor.colorAttachments[i].pixelFormat = format }
            if onScreen {
                descriptor.rasterSampleCount = Self.sampleCount
                descriptor.depthAttachmentPixelFormat = .depth32Float
            }
            let color = descriptor.colorAttachments[0]!
            if blend != .none {
                color.isBlendingEnabled = true
                // The scene already covers every pixel, so blending adds light
                // or colour but never coverage.
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = blend == .over ? .oneMinusSourceAlpha : .one
                color.sourceAlphaBlendFactor = .zero
                color.destinationAlphaBlendFactor = .one
                if blend == .layer {
                    // On an empty layer of its own, coverage builds up too.
                    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    color.sourceAlphaBlendFactor = .one
                    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                if blend == .scale {
                    color.sourceRGBBlendFactor = .zero
                    color.destinationRGBBlendFactor = .sourceAlpha
                    color.destinationAlphaBlendFactor = .sourceAlpha
                }
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }

        transmittance = try kernel("solarTransmittance")
        multiScatter = try kernel("solarMultiScatter")
        skyView = try kernel("solarSkyView")
        cloudTile = try kernel("solarCloudTile")
        waveSpectrum = try kernel("solarWaveSpectrum")
        waveRows = try kernel("solarWaveRows")
        waveColumns = try kernel("solarWaveColumns")
        waveMips = try kernel("solarWaveMips")
        backdrop = try pipeline("solarStageVertex", "solarBackdrop", formats: [.rgba16Float, .rgba16Float], onScreen: false)
        mirror = try pipeline("solarStageVertex", "solarMirror", formats: [.rgba16Float], onScreen: false)
        sky = try pipeline("solarScreenVertex", "solarSky")
        sea = try pipeline("solarSeaVertex", "solarSea")
        stillWater = try pipeline("solarScreenVertex", "solarStillWater")
        moon = try pipeline("solarMoonVertex", "solarMoon", blend: .add)
        star = try pipeline("solarStarVertex", "solarStar", blend: .add)
        meteor = try pipeline("solarMeteorVertex", "solarMeteor", blend: .add)
        arc = try pipeline("solarArcVertex", "solarArc", blend: .over)
        joint = try pipeline("solarScreenVertex", "solarJoint", blend: .scale)
        bird = try pipeline("solarBirdVertex", "solarBird")
        birdReflection = try pipeline("solarBirdReflectionVertex", "solarBirdReflection", blend: .over)
        whale = try pipeline("solarWhaleVertex", "solarWhale")
        spray = try pipeline("solarSprayVertex", "solarSpray", blend: .over)
        bolt = try pipeline("solarBoltVertex", "solarBolt", blend: .add)
        fall = try pipeline("solarFallVertex", "solarFall", blend: .layer, onScreen: false)

        func depthState(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else { throw Failure.unavailable("Depth state") }
            return state
        }
        depthIgnored = try depthState(.always, write: false)
        depthNearest = try depthState(.greaterEqual, write: true)
        depthTested = try depthState(.greaterEqual, write: false)

        func volume(_ size: Int, _ format: MTLPixelFormat, _ label: String) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type3D
            descriptor.pixelFormat = format
            descriptor.width = size; descriptor.height = size; descriptor.depth = size
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.unavailable(label) }
            texture.label = label
            return texture
        }
        shapeNoise = try volume(128, .rgba8Unorm, "Solar shape noise")
        detailNoise = try volume(32, .rg8Unorm, "Solar detail noise")
        let empty = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let emptyMap = device.makeTexture(descriptor: empty) else { throw Failure.unavailable("Empty map") }
        var zero: UInt32 = 0
        emptyMap.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        self.emptyMap = emptyMap

        func buffer<T>(_ array: [T], _ label: String) throws -> MTLBuffer {
            guard let buffer = array.withUnsafeBytes({ raw in
                raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
            }) else { throw Failure.unavailable(label) }
            buffer.label = label
            return buffer
        }
        stars = try buffer(records, "Solar stars")
        starCount = records.count
        let birds = SolarBirdMeshes()
        birdVertices = try buffer(birds.vertices, "Solar birds")
        birdIndices = try buffer(birds.indices, "Solar bird indices")
        birdRanges = birds.ranges
        let humpback = SolarWhaleMesh()
        whaleVertices = try buffer(humpback.vertices, "Solar whale")
        whaleIndices = try buffer(humpback.indices, "Solar whale indices")
        whaleIndexCount = humpback.indices.count

        // Painted once on the GPU; later work on this queue runs after it.
        let shapeKernel = try kernel("solarShapeNoise"), detailKernel = try kernel("solarDetailNoise")
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw Failure.unavailable("Noise command buffer")
        }
        for (state, texture) in [(shapeKernel, shapeNoise), (detailKernel, detailNoise)] {
            encoder.setComputePipelineState(state)
            encoder.setTexture(texture, index: 0)
            encoder.dispatchThreadgroups(MTLSize(width: texture.width / 4, height: texture.height / 4, depth: texture.depth / 4),
                                         threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        }
        encoder.endEncoding()
        command.commit()
    }

    // MARK: Night maps

    /// The Milky Way, painted the first time a dark sky needs it.
    func galaxy(_ needed: Bool, command: MTLCommandBuffer) -> MTLTexture {
        if galaxyMap == nil, needed {
            galaxyMap = paint("solarGalaxy", width: 2048, height: 1024, mipmapped: false, command: command)
        }
        return galaxyMap ?? emptyMap
    }

    func moonSurface(command: MTLCommandBuffer) -> MTLTexture {
        if moonMap == nil { moonMap = paint("solarMoonMap", width: 512, height: 512, mipmapped: true, command: command) }
        return moonMap ?? emptyMap
    }

    private func paint(_ name: String, width: Int, height: Int, mipmapped: Bool, command: MTLCommandBuffer) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: mipmapped)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor), let function = library.makeFunction(name: name),
              let state = try? device.makeComputePipelineState(function: function),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        texture.label = name
        encoder.setComputePipelineState(state)
        encoder.setTexture(texture, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: width / 8, height: height / 8, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        if mipmapped, let blit = command.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        return texture
    }
}
