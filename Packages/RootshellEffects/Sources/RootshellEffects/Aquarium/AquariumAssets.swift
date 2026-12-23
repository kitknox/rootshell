// AquariumAssets.swift
// rootshell

import Foundation
import Metal
import simd

nonisolated enum AquariumFailure: Error { case unavailable(String) }

/// Everything on the GPU that does not depend on a view: pipelines, meshes and
/// baked fish skins. Built once off the main thread and shared by every aquarium
/// on screen. Immutable after `init`, so it is safe to hand between threads.
nonisolated final class AquariumAssets: @unchecked Sendable {
    struct Mesh {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let solidCount: Int
        let finCount: Int
    }
    /// A square lattice whose vertices the shaders shape.
    struct Grid {
        let columns: UInt32
        var vertexCount: Int { Int(columns) * Int(columns) }
        let indices: MTLBuffer
        let indexCount: Int
        init(device: MTLDevice, columns: Int, rows: Int) throws {
            self.columns = UInt32(columns)
            var list: [UInt32] = []
            list.reserveCapacity((columns - 1) * (rows - 1) * 6)
            for r in 0..<rows - 1 {
                for c in 0..<columns - 1 {
                    let a = UInt32(r * columns + c), b = a + UInt32(columns)
                    list.append(contentsOf: [a, b, a + 1, a + 1, b, b + 1])
                }
            }
            indexCount = list.count
            indices = try AquariumAssets.buffer(device, list, "Aquarium grid \(columns)x\(rows)")
        }
    }
    /// Branches, fronds or tentacles drawn as instances of one lattice.
    struct Growth { let pieces: MTLBuffer; let count: Int }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary

    let shapePipeline: MTLComputePipelineState
    let reefPipeline, branchPipeline: MTLRenderPipelineState
    let reefShadowPipeline, branchShadowPipeline: MTLRenderPipelineState
    let glassReefPipeline, glassBranchPipeline: MTLRenderPipelineState
    let averagePipeline, averageGlassPipeline: MTLRenderPipelineState
    let causticPipeline, shaftPipeline, softenPipeline: MTLRenderPipelineState
    let backdropPipeline, glassPipeline, particlePipeline: MTLRenderPipelineState
    let kelpPipeline, kelpShadowPipeline, tentaclePipeline, tentacleShadowPipeline, grassPipeline, grassShadowPipeline: MTLRenderPipelineState
    let fishPipeline, finPipeline, fishShadowPipeline: MTLRenderPipelineState
    let thresholdPipeline, blurPipeline, compositePipeline: MTLRenderPipelineState
    let writeDepth, readDepth, setDepth, noDepth: MTLDepthStencilState

    let largeGrid, smallGrid, tube, causticGrid, blade, tentacle, strap: Grid
    let kelp: [Growth]
    /// Anemones and torch coral, by pattern.
    let polyps: [Growth]
    let grass: Growth
    let corals: [Growth]
    /// Meshes by species, and texture arrays of their painted skins and fins.
    let fish: [Mesh]
    let skins, reliefs, fins: MTLTexture
    /// Stands in for a plate that is not there.
    let blank: MTLTexture

    static let sampleCount = 4
    static let sceneFormat = MTLPixelFormat.rgba16Float
    static let shadowFormat = MTLPixelFormat.depth16Unorm

    init(device: MTLDevice, library: MTLLibrary? = nil, skinWidth: Int = 1024) throws {
        self.device = device
        guard let queue = device.makeCommandQueue(), let library = library ?? device.makeDefaultLibrary() else {
            throw AquariumFailure.unavailable("Metal queue or default library")
        }
        self.queue = queue
        self.library = library
        queue.label = "Aquarium"

        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw AquariumFailure.unavailable(name) }
            return f
        }
        enum Blend { case none, over, fin, add, average }
        func pipeline(_ vertex: String, _ fragment: String?, _ formats: [MTLPixelFormat], depth: MTLPixelFormat = .invalid,
                      blend: Blend = .none, samples: Int = 1) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = fragment ?? vertex
            d.vertexFunction = try function(vertex)
            if let fragment { d.fragmentFunction = try function(fragment) }
            d.rasterSampleCount = samples
            d.depthAttachmentPixelFormat = depth
            for (i, format) in formats.enumerated() {
                guard let color = d.colorAttachments[i] else { continue }
                color.pixelFormat = format
                guard blend != .none else { continue }
                color.isBlendingEnabled = true
                let (source, destination): (MTLBlendFactor, MTLBlendFactor) = switch blend {
                case .over, .fin: (.one, .oneMinusSourceAlpha)
                case .average: (.blendAlpha, .oneMinusBlendAlpha)
                case .add, .none: (.one, .one)
                }
                color.sourceRGBBlendFactor = source; color.sourceAlphaBlendFactor = source
                color.destinationRGBBlendFactor = destination; color.destinationAlphaBlendFactor = destination
                // Scene alpha is the light-shaft share; a fin only ever lowers it.
                if blend == .fin { color.alphaBlendOperation = .min }
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        shapePipeline = try device.makeComputePipelineState(function: function("aquariumReefShape"))
        let hdr = Self.sceneFormat, live = Self.sampleCount
        let reefTargets: [MTLPixelFormat] = [hdr, hdr, .r32Float]
        reefPipeline = try pipeline("aquariumReefVertex", "aquariumReefFragment", reefTargets, depth: .depth32Float)
        branchPipeline = try pipeline("aquariumBranchVertex", "aquariumReefFragment", reefTargets, depth: .depth32Float)
        reefShadowPipeline = try pipeline("aquariumReefVertex", nil, [], depth: Self.shadowFormat)
        branchShadowPipeline = try pipeline("aquariumBranchVertex", nil, [], depth: Self.shadowFormat)
        glassReefPipeline = try pipeline("aquariumReefVertex", "aquariumForegroundFragment", [hdr], depth: .depth32Float)
        glassBranchPipeline = try pipeline("aquariumBranchVertex", "aquariumForegroundFragment", [hdr], depth: .depth32Float)
        averagePipeline = try pipeline("aquariumScreenVertex", "aquariumAverageFragment", [hdr, hdr], blend: .average)
        averageGlassPipeline = try pipeline("aquariumScreenVertex", "aquariumAverageForeground", [hdr], blend: .average)
        causticPipeline = try pipeline("aquariumCausticVertex", "aquariumCausticFragment", [.r16Float], blend: .add)
        shaftPipeline = try pipeline("aquariumScreenVertex", "aquariumShaftFragment", [hdr])
        softenPipeline = try pipeline("aquariumScreenVertex", "aquariumShaftSoften", [hdr])
        backdropPipeline = try pipeline("aquariumScreenVertex", "aquariumBackdropFragment", [hdr], depth: .depth32Float, samples: live)
        glassPipeline = try pipeline("aquariumScreenVertex", "aquariumGlassFragment", [hdr], depth: .depth32Float, blend: .over, samples: live)
        particlePipeline = try pipeline("aquariumParticleVertex", "aquariumParticleFragment", [hdr], depth: .depth32Float, blend: .over, samples: live)
        kelpPipeline = try pipeline("aquariumKelpVertex", "aquariumPlantFragment", [hdr], depth: .depth32Float, samples: live)
        kelpShadowPipeline = try pipeline("aquariumKelpShadowVertex", nil, [], depth: Self.shadowFormat)
        tentaclePipeline = try pipeline("aquariumTentacleVertex", "aquariumPlantFragment", [hdr], depth: .depth32Float, samples: live)
        tentacleShadowPipeline = try pipeline("aquariumTentacleShadowVertex", nil, [], depth: Self.shadowFormat)
        grassPipeline = try pipeline("aquariumGrassVertex", "aquariumPlantFragment", [hdr], depth: .depth32Float, samples: live)
        grassShadowPipeline = try pipeline("aquariumGrassShadowVertex", nil, [], depth: Self.shadowFormat)
        fishPipeline = try pipeline("aquariumFishVertex", "aquariumFishFragment", [hdr], depth: .depth32Float, samples: live)
        finPipeline = try pipeline("aquariumFishVertex", "aquariumFinSurfaceFragment", [hdr], depth: .depth32Float, blend: .fin, samples: live)
        fishShadowPipeline = try pipeline("aquariumFishShadowVertex", nil, [], depth: Self.shadowFormat)
        thresholdPipeline = try pipeline("aquariumScreenVertex", "aquariumBloomThreshold", [hdr])
        blurPipeline = try pipeline("aquariumScreenVertex", "aquariumBloomBlur", [hdr])
        compositePipeline = try pipeline("aquariumScreenVertex", "aquariumComposite", [.bgra8Unorm])

        func depthState(write: Bool, compare: MTLCompareFunction) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.isDepthWriteEnabled = write; d.depthCompareFunction = compare
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw AquariumFailure.unavailable("Depth state") }
            return state
        }
        writeDepth = try depthState(write: true, compare: .lessEqual)
        readDepth = try depthState(write: false, compare: .lessEqual)
        setDepth = try depthState(write: true, compare: .always)
        noDepth = try depthState(write: false, compare: .always)

        largeGrid = try Grid(device: device, columns: 144, rows: 144)
        smallGrid = try Grid(device: device, columns: 56, rows: 56)
        tube = try Grid(device: device, columns: 11, rows: 7)
        causticGrid = try Grid(device: device, columns: 192, rows: 192)
        blade = try Grid(device: device, columns: AquariumPlants.bladeColumns, rows: AquariumPlants.bladeRows)
        tentacle = try Grid(device: device, columns: AquariumPlants.tentacleColumns, rows: AquariumPlants.tentacleRows)
        strap = try Grid(device: device, columns: AquariumPlants.grassColumns, rows: AquariumPlants.grassRows)
        kelp = try [UInt64(11), 29, 43].map {
            let fronds = AquariumPlants.kelp(seed: $0)
            return Growth(pieces: try Self.buffer(device, fronds, "Aquarium kelp \($0)"), count: fronds.count)
        }
        polyps = try (0..<AquariumPlants.polypPatterns).map {
            let tentacles = AquariumPlants.polyp(pattern: $0)
            return Growth(pieces: try Self.buffer(device, tentacles, "Aquarium polyp \($0)"), count: tentacles.count)
        }
        let straps = AquariumPlants.grass()
        grass = Growth(pieces: try Self.buffer(device, straps, "Aquarium seagrass"), count: straps.count)
        corals = try AquariumCoral.allCases.map {
            let branches = $0.branches
            return Growth(pieces: try Self.buffer(device, branches, "Aquarium coral \($0)"), count: branches.count)
        }
        fish = try AquariumSpecies.allCases.map { species in
            let mesh = AquariumFishGeometry.build(species)
            return Mesh(vertices: try Self.buffer(device, mesh.vertices, "Aquarium \(species) vertices"),
                        indices: try Self.buffer(device, mesh.indices, "Aquarium \(species) indices"),
                        solidCount: mesh.solidCount, finCount: mesh.indices.count - mesh.solidCount)
        }
        let species = fish.count
        skins = try Self.texture(device, skinWidth, skinWidth / 2, .rgba8Unorm_srgb, "Aquarium skins", mipmapped: true, slices: species)
        reliefs = try Self.texture(device, skinWidth, skinWidth / 2, .rgba8Unorm, "Aquarium skin relief", mipmapped: true, slices: species)
        fins = try Self.texture(device, skinWidth / 2, skinWidth / 4, .rgba8Unorm_srgb, "Aquarium fins", mipmapped: true, slices: species * 5)
        try Self.paint(queue: queue, fish: fish, skins: skins, reliefs: reliefs, fins: fins,
                       skin: try pipeline("aquariumSkinVertex", "aquariumSkinFragment", [skins.pixelFormat, reliefs.pixelFormat]),
                       fin: try pipeline("aquariumFinVertex", "aquariumFinFragment", [fins.pixelFormat]))

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        guard let blank = device.makeTexture(descriptor: d) else { throw AquariumFailure.unavailable("Blank texture") }
        var zero: UInt32 = 0
        blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        self.blank = blank

        assert(MemoryLayout<AquariumVertex>.stride == 64)
        assert(MemoryLayout<AquariumInstance>.stride == 96)
        assert(MemoryLayout<AquariumReefItem>.stride == 112)
        assert(MemoryLayout<AquariumBranch>.stride == 48)
        assert(MemoryLayout<AquariumUniforms>.stride == 368)
    }

    /// Draws every species' skin and fins once. Later frames on the same queue wait for it.
    private static func paint(queue: MTLCommandQueue, fish: [Mesh], skins: MTLTexture, reliefs: MTLTexture, fins: MTLTexture,
                              skin: MTLRenderPipelineState, fin: MTLRenderPipelineState) throws {
        guard let command = queue.makeCommandBuffer() else { throw AquariumFailure.unavailable("Skin command buffer") }
        command.label = "Aquarium skins"
        for (i, mesh) in fish.enumerated() {
            let pass = MTLRenderPassDescriptor()
            for (slot, texture) in [skins, reliefs].enumerated() {
                pass.colorAttachments[slot].texture = texture
                pass.colorAttachments[slot].slice = i
                pass.colorAttachments[slot].loadAction = .clear
                pass.colorAttachments[slot].storeAction = .store
                pass.colorAttachments[slot].clearColor = MTLClearColorMake(0.5, 0.5, 0.4, 1)
            }
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw AquariumFailure.unavailable("Skin pass") }
            var species = Int32(i)
            encoder.setRenderPipelineState(skin)
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
            encoder.setFragmentBytes(&species, length: 4, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.solidCount, indexType: .uint32,
                                          indexBuffer: mesh.indices, indexBufferOffset: 0)
            encoder.endEncoding()
        }
        for i in 0..<fins.arrayLength {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = fins
            pass.colorAttachments[0].slice = i
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw AquariumFailure.unavailable("Fin pass") }
            var slice = Int32(i)
            encoder.setRenderPipelineState(fin)
            encoder.setFragmentBytes(&slice, length: 4, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
        guard let blit = command.makeBlitCommandEncoder() else { throw AquariumFailure.unavailable("Skin mipmaps") }
        for texture in [skins, reliefs, fins] { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        command.commit()
    }

    static func buffer<T>(_ device: MTLDevice, _ values: [T], _ label: String) throws -> MTLBuffer {
        let made = values.withUnsafeBytes { raw in
            raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
        }
        guard let made else { throw AquariumFailure.unavailable(label) }
        made.label = label
        return made
    }

    static func texture(_ device: MTLDevice, _ width: Int, _ height: Int, _ format: MTLPixelFormat, _ label: String,
                        samples: Int = 1, mipmapped: Bool = false, slices: Int = 1, transient: Bool = false) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: mipmapped)
        d.usage = transient ? .renderTarget : [.renderTarget, .shaderRead]
        d.storageMode = .private
        if slices > 1 { d.textureType = .type2DArray; d.arrayLength = slices }
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        #if !targetEnvironment(simulator)
        // Tile memory only: these attachments never reach RAM.
        if transient, device.supportsFamily(.apple2) { d.storageMode = .memoryless }
        #endif
        guard let texture = device.makeTexture(descriptor: d) else { throw AquariumFailure.unavailable(label) }
        texture.label = label
        return texture
    }
}
