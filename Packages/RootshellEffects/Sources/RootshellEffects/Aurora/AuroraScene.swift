// AuroraScene.swift
// rootshell

import Foundation
import Metal
import simd

nonisolated enum AuroraFailure: Error { case unavailable(String) }

/// Everything the settings decide about the picture.
nonisolated struct AuroraLook: Equatable, Sendable {
    /// Colors of the four emission lines: purple hem, green body, teal, red crown.
    var fringe = SIMD3<Float>(0.55, 0.30, 0.90)
    var base = SIMD3<Float>(0.10, 0.95, 0.45)
    var mid = SIMD3<Float>(0.15, 0.80, 0.75)
    var high = SIMD3<Float>(0.85, 0.25, 0.55)
    var intensity = 0.3
    var speed = 1.0
    var shimmer = true
    var isLight = false
}

/// Mirrors AuroraFrame in Aurora.metal.
nonisolated struct AuroraFrameRecord {
    var camera: SIMD4<Float>
    var target: SIMD4<Float>
    var look: SIMD4<Float>
    var fringe: SIMD4<Float>
    var base: SIMD4<Float>
    var mid: SIMD4<Float>
    var high: SIMD4<Float>
}

/// Mirrors AuroraCurtain in Aurora.metal.
nonisolated struct AuroraCurtainRecord {
    var place: SIMD4<Float>
    var form: SIMD4<Float>
    var folds: SIMD4<Float>
    var drift: SIMD4<Float>
    var surge: SIMD4<Float>
}

/// A sheet of light. Each has its own pace, so the sky never repeats.
nonisolated struct AuroraCurtain {
    let distance: Double
    let height: Double
    let strength: Double
    let curl: Double
    let seed: Int
    let pace: Double
    /// Rays per unit of its length; a far curtain needs fewer.
    let density: Double

    static let all = [
        AuroraCurtain(distance: 2.75, height: 1.7, strength: 0.60, curl: 1.0, seed: 11, pace: 0.8, density: 70),
        AuroraCurtain(distance: 2.0, height: 1.9, strength: 0.85, curl: 1.0, seed: 29, pace: 1.0, density: 95),
        AuroraCurtain(distance: 1.4, height: 2.1, strength: 0.60, curl: 0.8, seed: 47, pace: 1.15, density: 120),
    ]

    /// State at `time`. Clocks run in Double and wrap here, so a terminal left
    /// open for a week moves as smoothly as a new one.
    func record(at time: Double, rayTime: Double, reach: Double) -> (record: AuroraCurtainRecord, rays: Int) {
        let t = time * pace, own = Double(seed) * 3.7
        func turn(_ rate: Double, _ offset: Double) -> Float { Float((t * rate + offset).remainder(dividingBy: 2 * .pi)) }
        func wrap(_ value: Double) -> Float { Float(value - (value / 256).rounded(.down) * 256) }
        // Slow swell and ebb, never quite out.
        let swell = 0.72 + 0.28 * sin(t * 0.043 + own) * sin(t * 0.0171 + own * 1.7)
        let (centre, surge) = surge(at: t, reach: reach)
        let first = -(reach * density).rounded(.up)
        return (AuroraCurtainRecord(
            place: [Float(distance), Float(first / density), Float(1 / density), Float(strength * swell)],
            form: [Float(height), 0.045, Float(seed), Float(curl)],
            folds: [turn(0.031, own), turn(-0.083, own * 1.3), turn(0.157, own * 2.1), turn(-0.291, own * 2.9)],
            drift: [wrap(t * 0.11 + own), wrap(rayTime * pace + own), wrap(t * 0.037 + own), wrap(t * 0.029 + own)],
            surge: [Float(centre), 0.55, Float(surge), 0]), Int(-2 * first))
    }

    /// Now and then a brightening runs the length of the curtain. Every one is
    /// worked out from the clock alone, and starts and ends at nothing.
    private func surge(at t: Double, reach: Double) -> (centre: Double, strength: Double) {
        let period = 71.0 + Double(seed), length = 26.0
        let clock = t / period + Double(seed) * 0.37, index = clock.rounded(.down)
        let progress = (clock - index) * period / length
        guard progress < 1 else { return (0, 0) }
        let chance = (index * 0.618034 + Double(seed) * 0.17).truncatingRemainder(dividingBy: 1)
        let way = chance > 0.5 ? 1.0 : -1.0
        let bell = sin(.pi * progress)
        return (way * (progress - 0.5) * 1.6 * reach, bell * bell * (0.5 + 0.5 * chance))
    }
}

/// How each emission line's light is spread over altitude, from just below the
/// lower edge to the top of the curtain.
nonisolated enum AuroraProfile {
    static let count = 256
    /// Mirrors auroraBelow in Aurora.metal.
    static let below = 0.08

    static func light(at altitude: Double) -> SIMD4<Float> {
        func rise(_ from: Double, _ to: Double) -> Double {
            let x = min(max((altitude - from) / (to - from), 0), 1)
            return x * x * (3 - 2 * x)
        }
        let a = max(altitude, 0), top = 1 - rise(0.55, 1)
        let hem = (altitude - 0.005) / 0.035
        return SIMD4(Float(0.55 * exp(-hem * hem) * rise(-below, -below / 2)),
                     Float(rise(-0.045, 0.045) * exp(-a * 5.2) * top),
                     Float(0.55 * rise(0.02, 0.22) * exp(-a * 3.0) * top),
                     Float(0.42 * rise(0.12, 0.50) * exp(-max(a - 0.4, 0) * 2.2) * top))
    }

    /// Every value is within 0...1. Float16 does not exist on Intel Macs.
    static func table() -> [SIMD4<UInt16>] {
        (0..<count).map { index in
            let light = light(at: (Double(index) + 0.5) / Double(count) * (1 + below) - below)
            return SIMD4<UInt16>(light * 65535, rounding: .toNearestOrAwayFromZero)
        }
    }
}

/// Draws the aurora into any texture. No view code, so it can run in a harness.
/// Used on one thread.
nonisolated final class AuroraScene {
    /// The share of the sky, from the top, with any light in it. The rest is
    /// left to the terminal and has no layer over it.
    static let coverage = 0.72
    static let fadeStart = 0.54
    static let framesInFlight = 2
    /// Aurora is soft: this many pixels a point is enough on any screen.
    static let pixelsPerPoint = 0.75
    static let maximumPixels = 700_000.0
    private static let focal = 0.75
    private static let tilt = 30.0 * .pi / 180
    /// One soft glow for this many rays.
    private static let bundle = 10

    let assets: AuroraAssets
    var look = AuroraLook()
    /// Phase in seconds, already scaled by speed.
    private(set) var time = 0.0
    private(set) var rayTime = 0.0
    private var light: MTLTexture?

    init(assets: AuroraAssets, time: Double = 0) {
        self.assets = assets
        self.time = time
        rayTime = time * 0.42
    }

    func advance(dt: Double) {
        let step = min(max(dt, 0), 0.5) * look.speed
        time += step
        rayTime += step * (look.shimmer ? 0.42 : 0.05)
    }

    static func pixels(for size: CGSize) -> CGSize {
        let wanted = Double(size.width * size.height) * pixelsPerPoint * pixelsPerPoint
        let scale = pixelsPerPoint * min(1, (maximumPixels / max(wanted, 1)).squareRoot())
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    /// Curtain length to either side that can reach the edges of the view.
    static func reach(halfWidth: Double, distance: Double, height: Double) -> Double {
        let depth = (1 + height) * sin(tilt) + (distance + 0.6) * cos(tilt)
        return halfWidth / focal * depth + 0.6
    }

    /// `size` is the area the texture covers and `sky` the height the scene fills, in points.
    func encode(into target: MTLTexture, size: CGSize, sky: CGFloat, command: MTLCommandBuffer) throws {
        let light = try lightTexture(width: target.width, height: target.height)
        let height = Double(max(sky, 1)), halfWidth = Double(size.width) / height / 2
        var frame = AuroraFrameRecord(
            camera: [Float(Self.focal), Float(cos(Self.tilt)), Float(sin(Self.tilt)), Float(2 * Double(size.height) / height / Double(target.height))],
            target: [Float(halfWidth), Float(Double(size.height) / height), Float(Self.fadeStart), Float(Self.coverage)],
            look: [Float(look.intensity * 2.6), look.isLight ? 1 : 0, Float(min(1, 0.25 + look.intensity)), 0],
            fringe: SIMD4(look.fringe, 0), base: SIMD4(look.base, 0), mid: SIMD4(look.mid, 0), high: SIMD4(look.high, 0))

        let glowing = MTLRenderPassDescriptor()
        glowing.colorAttachments[0].texture = light
        glowing.colorAttachments[0].loadAction = .clear
        // Alpha holds the fourth emission line, so it starts dark too.
        glowing.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        glowing.colorAttachments[0].storeAction = .store
        guard let rays = command.makeRenderCommandEncoder(descriptor: glowing) else { throw AuroraFailure.unavailable("Ray pass") }
        rays.label = "Aurora rays"
        rays.setRenderPipelineState(assets.rays)
        rays.setVertexBytes(&frame, length: MemoryLayout<AuroraFrameRecord>.stride, index: 0)
        rays.setFragmentTexture(assets.profile, index: 0)
        for curtain in AuroraCurtain.all {
            let reach = Self.reach(halfWidth: halfWidth, distance: curtain.distance, height: curtain.height)
            var (record, count) = curtain.record(at: time, rayTime: rayTime, reach: reach)
            rays.setVertexBytes(&record, length: MemoryLayout<AuroraCurtainRecord>.stride, index: 1)
            for (bundle, glow) in [(1, 0), (Self.bundle, 1)] {
                var bundling = SIMD2(Float(bundle), Float(glow))
                rays.setVertexBytes(&bundling, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
                rays.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count / bundle)
            }
        }
        rays.endEncoding()

        let finishing = MTLRenderPassDescriptor()
        finishing.colorAttachments[0].texture = target
        finishing.colorAttachments[0].loadAction = .dontCare
        finishing.colorAttachments[0].storeAction = .store
        guard let finish = command.makeRenderCommandEncoder(descriptor: finishing) else { throw AuroraFailure.unavailable("Color pass") }
        finish.label = "Aurora color"
        finish.setRenderPipelineState(assets.finish)
        finish.setFragmentBytes(&frame, length: MemoryLayout<AuroraFrameRecord>.stride, index: 0)
        finish.setFragmentTexture(light, index: 0)
        finish.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        finish.endEncoding()
    }

    private func lightTexture(width: Int, height: Int) throws -> MTLTexture {
        if let light, light.width == width, light.height == height { return light }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = assets.device.makeTexture(descriptor: descriptor) else { throw AuroraFailure.unavailable("Light buffer") }
        texture.label = "Aurora light"
        light = texture
        return texture
    }
}

/// Pipelines and the altitude table, shared by every surface and released when
/// the last scene goes away. Used on one thread.
nonisolated final class AuroraAssets: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let rays: MTLRenderPipelineState
    let finish: MTLRenderPipelineState
    let profile: MTLTexture

    /// Touched only on EffectRenderThread.
    private nonisolated(unsafe) static weak var cached: AuroraAssets?

    static func shared(device: MTLDevice) throws -> AuroraAssets {
        if let cached { return cached }
        guard let library = device.makeDefaultLibrary() else { throw AuroraFailure.unavailable("Default library") }
        let assets = try AuroraAssets(device: device, library: library)
        cached = assets
        return assets
    }

    init(device: MTLDevice, library: MTLLibrary) throws {
        guard let queue = device.makeCommandQueue() else { throw AuroraFailure.unavailable("Metal queue") }
        self.device = device
        self.queue = queue
        queue.label = "Aurora"

        func pipeline(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, adding: Bool) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: vertex), let fragmentFunction = library.makeFunction(name: fragment) else {
                throw AuroraFailure.unavailable(fragment)
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = fragment
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = format
            color.isBlendingEnabled = adding
            color.destinationRGBBlendFactor = adding ? .one : .zero
            color.destinationAlphaBlendFactor = adding ? .one : .zero
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        rays = try pipeline("auroraRayVertex", "auroraRay", .rgba16Float, adding: true)
        finish = try pipeline("auroraScreenVertex", "auroraScreen", .bgra8Unorm, adding: false)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: AuroraProfile.count, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw AuroraFailure.unavailable("Altitude table") }
        texture.label = "Aurora altitude"
        AuroraProfile.table().withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, AuroraProfile.count, 1), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: bytes.count)
        }
        profile = texture
    }
}
