//
//  HolidayLightsRenderer.swift
//  rootshell
//
//  Drives HolidayLights.metal. The strand is raymarched once per size, logo
//  and sheet color into one picture for the room's light and one tile for
//  each lamp's; a frame only sums the tiles. Holds no view code, so it can
//  also draw offscreen.
//

import CoreGraphics
import Metal
import simd

/// The compiled programs, kept for the life of the app once Settings has shown the lights.
nonisolated final class HolidayLightsGPU: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    fileprivate let cord: MTLComputePipelineState
    fileprivate let room: MTLComputePipelineState
    fileprivate let lamp: MTLComputePipelineState
    fileprivate let sum: MTLRenderPipelineState
    fileprivate let tone: MTLRenderPipelineState

    static let drawableFormat = MTLPixelFormat.rgba16Float
    static let colorSpace = CGColorSpace(name: CGColorSpace.extendedDisplayP3)

    init(device: MTLDevice, library: MTLLibrary) throws {
        guard let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw CocoaError(.featureUnsupported) }
            return function
        }
        self.device = device
        self.queue = queue
        cord = try device.makeComputePipelineState(function: function("holidayCordKernel"))
        room = try device.makeComputePipelineState(function: function("holidayRoomKernel"))
        lamp = try device.makeComputePipelineState(function: function("holidayLampKernel"))

        let adding = MTLRenderPipelineDescriptor()
        adding.vertexFunction = try function("holidayTileVertex")
        adding.fragmentFunction = try function("holidayTileFragment")
        adding.colorAttachments[0].pixelFormat = .rgba16Float
        adding.colorAttachments[0].isBlendingEnabled = true
        adding.colorAttachments[0].sourceRGBBlendFactor = .one
        adding.colorAttachments[0].destinationRGBBlendFactor = .one
        sum = try device.makeRenderPipelineState(descriptor: adding)

        let toning = MTLRenderPipelineDescriptor()
        toning.vertexFunction = try function("holidayScreenVertex")
        toning.fragmentFunction = try function("holidayToneFragment")
        toning.colorAttachments[0].pixelFormat = Self.drawableFormat
        tone = try device.makeRenderPipelineState(descriptor: toning)
    }
}

/// What the picture depends on besides the lamps' levels.
nonisolated struct HolidayLightsLook: Equatable, Sendable {
    /// Pixels across the square stage.
    var pixels: Int
    /// The row behind the logo, linear Display P3.
    var row: SIMD3<Float>
    var onLight: Bool
}

/// The baked strand: everything a frame needs.
nonisolated final class HolidayLightsPicture: @unchecked Sendable {
    /// How far a lamp's light is kept, in points.
    private static let reach: Float = 57

    let look: HolidayLightsLook
    var device: MTLDevice { gpu.device }
    var queue: MTLCommandQueue { gpu.queue }
    private let gpu: HolidayLightsGPU
    private let room: MTLTexture
    private let solid: MTLTexture
    private let tiles: MTLTexture
    private let light: MTLTexture
    private let origins: [SIMD2<Int32>]

    private struct Uniforms {
        var stage: SIMD4<Float>
        var cord: SIMD4<Float>
        var row: SIMD4<Float>
    }

    /// Mirrors `HolidayPlacement`.
    private struct Placement {
        var origin: SIMD2<Float>
        var side: SIMD2<Float>
        var level: SIMD4<Float>
    }

    /// Bakes on the GPU; the picture is ready once `finished` has been called.
    init?(gpu: HolidayLightsGPU, string: HolidayLightString, logo: CGImage, look: HolidayLightsLook,
          finished: @escaping @Sendable (Bool) -> Void) {
        let stage = look.pixels
        let unit = Float(stage) / Float(HolidayLightString.side)
        let tileSide = Int((Self.reach * 2 * unit).rounded(.up))
        func texture(_ format: MTLPixelFormat, _ side: Int, layers: Int = 1, _ usage: MTLTextureUsage) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = layers > 1 ? .type2DArray : .type2D
            descriptor.pixelFormat = format
            descriptor.width = side
            descriptor.height = side
            descriptor.arrayLength = layers
            descriptor.storageMode = .private
            descriptor.usage = usage
            return gpu.device.makeTexture(descriptor: descriptor)
        }
        guard stage > 0,
              let room = texture(.rgba16Float, stage, [.shaderRead, .shaderWrite]),
              let solid = texture(.r8Unorm, stage, [.shaderRead, .shaderWrite]),
              let tiles = texture(.rgba16Float, tileSide, layers: string.lamps.count, [.shaderRead, .shaderWrite]),
              let light = texture(.rgba16Float, stage, [.shaderRead, .renderTarget]),
              let index = texture(.r16Uint, max(1, stage / 2), [.shaderRead, .shaderWrite]),
              let artwork = Self.texture(from: logo, side: Int((HolidayLightString.logoSide * Double(unit)).rounded()), gpu: gpu) else { return nil }
        self.gpu = gpu
        self.look = look
        self.room = room
        self.solid = solid
        self.tiles = tiles
        self.light = light

        origins = string.lamps.map { lamp in
            let middle = lamp.anchor + lamp.axis * 16 * lamp.scale
            let at = SIMD2(middle.x, middle.y) * HolidayLightString.eye / (HolidayLightString.eye - middle.z) * unit
            let corner = at + Float(stage - tileSide) / 2
            return SIMD2<Int32>(Int32(corner.x.rounded()), Int32(corner.y.rounded()))
        }

        // A whole number of turns, so the twist closes on itself.
        let turns = (string.cordLength / 8.6).rounded()
        var uniforms = Uniforms(
            stage: SIMD4(Float(stage), unit, HolidayLightString.eye, HolidayLightString.wall),
            cord: SIMD4(Float(string.cord.count), string.cordLength, turns, look.onLight ? 1 : 0),
            row: SIMD4(look.row, Float(string.lamps.count)))
        let lamps = string.lamps.flatMap { lamp in
            [SIMD4(lamp.anchor, lamp.scale), SIMD4(lamp.side, Float(lamp.seed)), SIMD4(lamp.axis, lamp.color.power),
             SIMD4(lamp.front, 0), SIMD4(lamp.color.glass, 0)]
        }
        guard let lampBuffer = gpu.device.makeBuffer(bytes: lamps, length: MemoryLayout<SIMD4<Float>>.stride * lamps.count),
              let cordBuffer = gpu.device.makeBuffer(bytes: string.cord, length: MemoryLayout<SIMD4<Float>>.stride * string.cord.count)
        else { return nil }

        func encode(_ state: MTLComputePipelineState, into target: MTLTexture, side: Int, tile: SIMD4<Int32>? = nil,
                    last: Bool = false) -> Bool {
            guard let command = gpu.queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { return false }
            encoder.setComputePipelineState(state)
            encoder.setTexture(target, index: 0)
            encoder.setTexture(target === index ? nil : index, index: 1)
            encoder.setTexture(artwork, index: 2)
            if target === room { encoder.setTexture(solid, index: 3) }
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(lampBuffer, offset: 0, index: 1)
            encoder.setBuffer(cordBuffer, offset: 0, index: 2)
            if var tile { encoder.setBytes(&tile, length: MemoryLayout<SIMD4<Int32>>.stride, index: 3) }
            encoder.dispatchThreads(MTLSize(width: side, height: side, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding()
            if last { command.addCompletedHandler { finished($0.status == .completed) } }
            command.commit()
            return true
        }
        // One command buffer each, so the bake never holds up the screen's own frames.
        guard encode(gpu.cord, into: index, side: index.width), encode(gpu.room, into: room, side: stage) else { return nil }
        for (lamp, origin) in origins.enumerated() {
            guard encode(gpu.lamp, into: tiles, side: tileSide, tile: SIMD4(origin.x, origin.y, Int32(lamp), 0),
                         last: lamp == origins.count - 1) else { return nil }
        }
    }

    /// Encodes one frame. `levels` is each lamp's light by channel; `presence` fades the whole string.
    func draw(_ command: MTLCommandBuffer, into target: MTLTexture, levels: [SIMD3<Float>], headroom: Float, presence: Float) {
        let summing = MTLRenderPassDescriptor()
        summing.colorAttachments[0].texture = light
        summing.colorAttachments[0].loadAction = .clear
        summing.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        summing.colorAttachments[0].storeAction = .store
        if let encoder = command.makeRenderCommandEncoder(descriptor: summing) {
            let side = Float(tiles.width)
            let placements = zip(origins, levels).map { origin, level in
                Placement(origin: SIMD2(Float(origin.x), Float(origin.y)), side: SIMD2(side, side), level: SIMD4(level, 0))
            }
            var stage = Float(look.pixels)
            encoder.setRenderPipelineState(gpu.sum)
            encoder.setVertexBytes(placements, length: MemoryLayout<Placement>.stride * placements.count, index: 0)
            encoder.setVertexBytes(&stage, length: MemoryLayout<Float>.stride, index: 1)
            encoder.setFragmentTexture(tiles, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: placements.count)
            encoder.endEncoding()
        }
        let toning = MTLRenderPassDescriptor()
        toning.colorAttachments[0].texture = target
        toning.colorAttachments[0].loadAction = .dontCare
        toning.colorAttachments[0].storeAction = .store
        if let encoder = command.makeRenderCommandEncoder(descriptor: toning) {
            // On a light sheet the logo's own whites sit higher.
            var tone = SIMD4<Float>(headroom, presence, look.onLight ? 0.76 : 0.60, 0)
            encoder.setRenderPipelineState(gpu.tone)
            encoder.setFragmentTexture(room, index: 0)
            encoder.setFragmentTexture(light, index: 1)
            encoder.setFragmentTexture(solid, index: 2)
            encoder.setFragmentBytes(&tone, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }
    }

    /// The logo at its size on screen, in Display P3, decoded to linear by the sampler.
    private static func texture(from image: CGImage, side: Int, gpu: HolidayLightsGPU) -> MTLTexture? {
        let stride = (side * 4 + 255) & ~255
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: side, height: side, mipmapped: true)
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let buffer = gpu.device.makeBuffer(length: stride * side, options: .storageModeShared),
              let space = CGColorSpace(name: CGColorSpace.displayP3),
              let pixels = CGContext(data: buffer.contents(), width: side, height: side, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: space, bitmapInfo: layout),
              let texture = gpu.device.makeTexture(descriptor: descriptor),
              let command = gpu.queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return nil }
        pixels.interpolationQuality = .high
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * side,
                  sourceSize: MTLSize(width: side, height: side, depth: 1), to: texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        command.commit()
        return texture
    }
}
