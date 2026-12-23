// JellyfishAssets.swift
// rootshell

import Foundation
import Metal

nonisolated enum JellyfishFailure: Error { case unavailable(String) }

/// Pipelines, index grids, and painted skins, shared by every surface.
/// Released when the last scene goes away. Used on one thread.
nonisolated final class JellyfishAssets: @unchecked Sendable {
    /// Both must match the constants in Jellyfish.metal.
    static let segments = 96
    static let armColumns = 10
    static let armSteps = 128
    /// The glow is drawn from every second column and third ring and segment, and a quarter of the steps.
    private static let skinSize = SIMD2(1024, 512)

    /// Indices joining rows of a vertex grid, row by row.
    struct Grid {
        let indices: MTLBuffer
        let count: Int
    }

    /// The same drawing, into the frame or into the small glow buffer.
    struct Pipelines {
        let shell: MTLRenderPipelineState
        let tentacle: MTLRenderPipelineState
        let fringe: MTLRenderPipelineState
        let arm: MTLRenderPipelineState
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// Whether a frame can finish inside its own pass, straight from tile memory.
    let readsTileMemory: Bool
    let frame: Pipelines
    let glow: Pipelines
    let snow: MTLRenderPipelineState
    let finish: MTLRenderPipelineState
    let glowGather: MTLComputePipelineState
    let glowHaze: MTLComputePipelineState
    let glowBlend: MTLComputePipelineState
    let shellGrid: Grid
    let shellGlowGrid: Grid
    let armGrid: Grid
    let armGlowGrid: Grid
    private let painter: MTLComputePipelineState
    private var skins: [JellyfishSpecies: MTLTexture] = [:]

    /// Touched only on EffectRenderThread.
    private nonisolated(unsafe) static weak var cached: JellyfishAssets?

    static func shared(device: MTLDevice) throws -> JellyfishAssets {
        if let cached { return cached }
        guard let library = device.makeDefaultLibrary() else { throw JellyfishFailure.unavailable("Default library") }
        let assets = try JellyfishAssets(device: device, library: library)
        cached = assets
        return assets
    }

    init(device: MTLDevice, library: MTLLibrary) throws {
        guard let queue = device.makeCommandQueue() else { throw JellyfishFailure.unavailable("Metal queue") }
        #if targetEnvironment(simulator)
        let readsTileMemory = false
        #else
        let readsTileMemory = device.supportsFamily(.apple4)
        #endif
        self.device = device
        self.queue = queue
        self.readsTileMemory = readsTileMemory
        queue.label = "Jellyfish"

        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw JellyfishFailure.unavailable(name) }
            return function
        }
        func pipeline(_ vertex: String, _ fragment: String, onScreen: Bool, finishing: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = fragment
            descriptor.vertexFunction = try function(vertex)
            descriptor.fragmentFunction = try function(fragment)
            let tissue = descriptor.colorAttachments[0]!
            tissue.pixelFormat = finishing && !readsTileMemory ? .bgra8Unorm : .rgba16Float
            if finishing, !readsTileMemory {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            if finishing {
                tissue.writeMask = []
            } else {
                // Light adds up; coverage hides what is behind it.
                tissue.isBlendingEnabled = true
                tissue.sourceRGBBlendFactor = .one
                tissue.destinationRGBBlendFactor = .oneMinusSourceAlpha
                tissue.sourceAlphaBlendFactor = .one
                tissue.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            if onScreen, readsTileMemory {
                descriptor.colorAttachments[1].pixelFormat = .bgra8Unorm
                if !finishing { descriptor.colorAttachments[1].writeMask = [] }
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        func pipelines(onScreen: Bool) throws -> Pipelines {
            Pipelines(shell: try pipeline("jellyfishShellVertex", "jellyfishShell", onScreen: onScreen),
                      tentacle: try pipeline("jellyfishTentacleVertex", "jellyfishTentacle", onScreen: onScreen),
                      fringe: try pipeline("jellyfishFringeVertex", "jellyfishTentacle", onScreen: onScreen),
                      arm: try pipeline("jellyfishArmVertex", "jellyfishArm", onScreen: onScreen))
        }
        frame = try pipelines(onScreen: true)
        glow = try pipelines(onScreen: false)
        snow = try pipeline("jellyfishSnowVertex", "jellyfishSnow", onScreen: true)
        finish = try pipeline("jellyfishFinishVertex", readsTileMemory ? "jellyfishFinish" : "jellyfishFinishStored", onScreen: true, finishing: true)
        glowGather = try device.makeComputePipelineState(function: function("jellyfishGlowGather"))
        glowHaze = try device.makeComputePipelineState(function: function("jellyfishGlowHaze"))
        glowBlend = try device.makeComputePipelineState(function: function("jellyfishGlowMap"))
        painter = try device.makeComputePipelineState(function: function("jellyfishSkin"))

        func grid(columns: Int, rows: Int, every step: (column: Int, row: Int) = (1, 1), _ label: String) throws -> Grid {
            var indices: [UInt16] = []
            indices.reserveCapacity(columns / step.column * rows / step.row * 6)
            for row in stride(from: 0, to: rows, by: step.row) {
                for column in stride(from: 0, to: columns, by: step.column) {
                    let a = UInt16(row * (columns + 1) + column), b = a + UInt16((columns + 1) * step.row), next = UInt16(step.column)
                    indices.append(contentsOf: [a, b, a + next, a + next, b, b + next])
                }
            }
            guard let buffer = device.makeBuffer(bytes: indices, length: indices.count * 2, options: .storageModeShared) else {
                throw JellyfishFailure.unavailable(label)
            }
            buffer.label = label
            return Grid(indices: buffer, count: indices.count)
        }
        let rings = JellyfishBody.ringCount - 1
        shellGrid = try grid(columns: Self.segments, rows: rings, "Jellyfish bell")
        shellGlowGrid = try grid(columns: Self.segments, rows: rings, every: (3, 3), "Jellyfish bell glow")
        armGrid = try grid(columns: Self.armColumns, rows: Self.armSteps, "Jellyfish arm")
        armGlowGrid = try grid(columns: Self.armColumns, rows: Self.armSteps / 4, every: (2, 1), "Jellyfish arm glow")
    }

    /// The species' painted tissue, made the first time it visits.
    func skin(_ species: JellyfishSpecies, command: MTLCommandBuffer) throws -> MTLTexture {
        if let skin = skins[species] { return skin }
        let size = Self.skinSize
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size.x, height: size.y, mipmapped: true)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = 2
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor), let encoder = command.makeComputeCommandEncoder() else {
            throw JellyfishFailure.unavailable("Skin")
        }
        texture.label = "Jellyfish skin \(species)"
        var kind = species.rawValue
        encoder.setComputePipelineState(painter)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&kind, length: 4, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: size.x / 8, height: size.y / 8, depth: 2),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        guard let blit = command.makeBlitCommandEncoder() else { throw JellyfishFailure.unavailable("Skin mipmaps") }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        skins[species] = texture
        return texture
    }

    /// Submitted frames keep their own references.
    func releaseSkins() { skins = [:] }
}
