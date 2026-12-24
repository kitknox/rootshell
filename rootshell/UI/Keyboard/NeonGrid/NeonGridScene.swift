//
//  NeonGridScene.swift
//  rootshell
//
//  Lays out and draws the world behind the Neon Grid keyboard. No view code, so
//  it renders the same offscreen. The structs mirror NeonGrid.metal.
//

#if !os(visionOS) && !targetEnvironment(macCatalyst)
import Metal
import QuartzCore
import simd

nonisolated struct NeonFrame {
    var size: SIMD2<Float> = .zero
    var sun: SIMD2<Float> = .zero
    var sunRadius: Float = 0
    var top: Float = 0
    var horizon: Float = 0
    var scale: Float = 1
    var cell: Float = 1
    var near: Float = 1
    var travel: Float = 0
    var slits: Float = 0
    var energy: Float = 0
    var flare: Float = 0
    var opacity: Float = 1
    var gain: Float = 1
    var base: SIMD4<Float> = .zero
    var floorTint: SIMD4<Float> = .zero
    var bands: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    var bandCount: UInt32 = 0
    var strikeCount: UInt32 = 0
    var pad: SIMD2<UInt32> = .zero
}

nonisolated struct NeonStrike {
    var color: SIMD4<Float> = .zero
    var rect: SIMD4<Float> = .zero
    var column: Float = 0
    var halfWidth: Float = 0
    var level: Float = 0
    var ripple: Float = 0
    var rippleGain: Float = 0
    var start: Float = 0
    var heads: SIMD2<Float> = .zero
    var gains: SIMD2<Float> = .zero
    var sweep: Float = 0
    var pad: Float = 0
}

nonisolated struct NeonKey {
    var rect: SIMD4<Float>
    var top: SIMD4<Float>
    var bottom: SIMD4<Float>
    var shape: SIMD4<Float>
}

nonisolated struct NeonPeak {
    var position: SIMD2<Float>
    var crest: Float
    var range: Float
}

extension TerminalTouchRetroArtwork {
    /// A typing key as a light source on the floor.
    struct KeyLight: Equatable {
        let rect: CGRect
        let tone: Neon.Tone
    }
}

/// Where everything stands, in points.
struct NeonGridPlan: Equatable {
    typealias Art = TerminalTouchRetroArtwork
    static let maxBands = 8

    let size: CGSize
    let scale: CGFloat
    let bands: [CGRect]
    let keys: [Art.KeyLight]
    let theme: Art.Theme
    let solid: Bool
    var brightness: Double

    /// The horizon rides a gap between rows, about two fifths of the way down, so its light is never behind a key.
    var horizon: CGFloat {
        guard let first = bands.first else { return size.height * 0.4 }
        let span = size.height - first.minY
        guard bands.count > 1 || span > 100 else { return first.minY + span * 0.7 }
        let target = first.minY + span * 0.38
        let gap = bands.dropLast().map(\.maxY).min { abs($0 - target) < abs($1 - target) }
        return gap.flatMap { abs($0 - target) < span * 0.16 ? $0 : nil } ?? target
    }
    var top: CGFloat { max(0, bands.first?.minY ?? 0) }
    var sunRadius: CGFloat { max(8, min(size.width * 0.205, (horizon - top) * 0.80)) }
    var sun: CGPoint {
        let shown = min((horizon - top) * 0.88, sunRadius * 1.5)
        return CGPoint(x: size.width / 2, y: horizon - shown + sunRadius)
    }
    var cell: CGFloat { max(96, min(190, size.width / 3.4)) }
    static let near = 1.25

    /// Light leaving a key, traced along the floor beneath it.
    func press(id: Int, light: Art.KeyLight, kind: NeonGridMotion.Kind) -> NeonGridMotion.Press {
        let rect = light.rect, tube = Art.Neon.tube(light.tone, dark: theme.dark)
        let depth = max(1, size.height - horizon)
        let start = min(1, max(0, (rect.midY - horizon) / depth))
        // A key in the sky lights the floor under it, near the horizon.
        let width = cell * max(start, 0.14)
        let reach = max(0.5, rect.width * 0.5 / (cell * max(start, 0.4)))
        return .init(id: id, rect: rect, kind: kind, column: Double((rect.midX - size.width / 2) / width), halfWidth: Double(reach),
                     start: Double(start), color: NeonGridLight.linear(tube.top) * 0.75 + NeonGridLight.linear(tube.bottom) * 0.35)
    }

    var frame: NeonFrame {
        var f = NeonFrame()
        f.size = SIMD2(Float(size.width), Float(size.height))
        f.sun = SIMD2(Float(sun.x), Float(sun.y))
        f.sunRadius = Float(sunRadius)
        f.top = Float(top)
        f.horizon = Float(horizon)
        f.scale = Float(scale)
        f.cell = Float(cell)
        f.near = Float(Self.near)
        f.opacity = solid ? 1 : 0.94
        f.gain = Art.Neon.gain(brightness, dark: theme.dark)
        f.base = SIMD4(NeonGridLight.wide(theme.base), 1)
        let floor = theme.dark ? NeonGridLight.wide(theme.base) * 0.10 + SIMD3(0.0020, 0.0008, 0.0065)
            : simd_mix(NeonGridLight.wide(theme.base), SIMD3(0.90, 0.86, 0.98), SIMD3(repeating: 0.72))
        f.floorTint = SIMD4(floor, 1)
        let spans = bands.prefix(Self.maxBands).map { SIMD4(Float($0.minY), Float($0.maxY), 0, 0) }
        withUnsafeMutableBytes(of: &f.bands) { raw in
            for (index, span) in spans.enumerated() { raw.storeBytes(of: span, toByteOffset: index * 16, as: SIMD4<Float>.self) }
        }
        f.bandCount = UInt32(spans.count)
        return f
    }
}

nonisolated enum NeonGridLight {
    typealias RGB = TerminalTouchSteampunkMechanics.RGB

    static func linear(_ c: RGB) -> SIMD3<Float> {
        func f(_ v: Double) -> Float { Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) }
        return SIMD3(f(c.r), f(c.g), f(c.b))
    }
    /// An sRGB color as linear Display P3, the space the scene is lit in.
    static func wide(_ c: RGB) -> SIMD3<Float> {
        let v = linear(c)
        return SIMD3(simd_dot(v, SIMD3(0.8225, 0.1774, 0.0001)), simd_dot(v, SIMD3(0.0332, 0.9669, -0.0001)),
                     simd_dot(v, SIMD3(0.0171, 0.0724, 0.9105)))
    }
}

nonisolated final class NeonGridGPU: @unchecked Sendable {
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let lightFormat = MTLPixelFormat.rgba16Float
    static let depthFormat = MTLPixelFormat.depth32Float

    struct Look {
        let cover, world, glass, glow, sky, peaks: MTLRenderPipelineState
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// Keys mark what they hide, so the world behind them is only drawn once, as seen through glass.
    let marks: MTLDepthStencilState
    let avoids: MTLDepthStencilState
    let ignores: MTLDepthStencilState
    private let library: MTLLibrary
    private var looks: [Bool: Look] = [:]

    init?(device: MTLDevice, library: MTLLibrary) {
        func depth(_ compare: MTLCompareFunction, write: Bool) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)
        }
        guard let queue = device.makeCommandQueue(maxCommandBufferCount: 8), let marks = depth(.always, write: true),
              let avoids = depth(.less, write: false), let ignores = depth(.always, write: false) else { return nil }
        self.marks = marks; self.avoids = avoids; self.ignores = ignores
        queue.label = "Neon Grid"
        self.device = device
        self.queue = queue
        self.library = library
    }

    @MainActor static let shared: NeonGridGPU? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        return NeonGridGPU(device: device, library: library)
    }()

    @MainActor func look(dark: Bool) throws -> Look {
        if let look = looks[dark] { return look }
        let constants = MTLFunctionConstantValues()
        var dark = dark
        constants.setConstantValue(&dark, type: .bool, index: 0)
        func pipeline(_ vertex: String, _ fragment: String?, format: MTLPixelFormat, samples: Int = 1, blend: MTLBlendFactor? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = fragment ?? vertex
            d.vertexFunction = try library.makeFunction(name: vertex, constantValues: constants)
            if let fragment { d.fragmentFunction = try library.makeFunction(name: fragment, constantValues: constants) }
            d.rasterSampleCount = samples
            if format == Self.colorFormat { d.depthAttachmentPixelFormat = Self.depthFormat }
            let color = d.colorAttachments[0]!
            color.pixelFormat = format
            if let blend {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one; color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = blend; color.destinationAlphaBlendFactor = blend
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        let look = Look(cover: try pipeline("neonCoverVertex", nil, format: Self.colorFormat),
                        world: try pipeline("neonFrameVertex", "neonFrameFragment", format: Self.colorFormat),
                        glass: try pipeline("neonGlassVertex", "neonGlassFragment", format: Self.colorFormat, blend: .oneMinusSourceAlpha),
                        glow: try pipeline("neonGlowVertex", "neonGlowFragment", format: Self.lightFormat, blend: .one),
                        sky: try pipeline("neonFrameVertex", "neonSkyFragment", format: Self.lightFormat, samples: 4),
                        peaks: try pipeline("neonPeakVertex", "neonPeakFragment", format: Self.lightFormat, samples: 4))
        looks[dark] = look
        return look
    }
}

/// One keyboard's world: what stands still is baked when the plan changes, the rest is drawn per frame.
@MainActor
final class NeonGridScene {
    let gpu: NeonGridGPU
    private(set) var plan: NeonGridPlan?
    private var sky: MTLTexture?
    private var glow: MTLTexture?
    private var keys: MTLBuffer?
    private var keyCount = 0
    private var depth: MTLTexture?

    init(gpu: NeonGridGPU) { self.gpu = gpu }

    func prepare(_ plan: NeonGridPlan, in command: MTLCommandBuffer) throws {
        guard plan != self.plan else { return }
        // Brightness is applied per frame, so the bake still holds.
        if var baked = self.plan {
            baked.brightness = plan.brightness
            if baked == plan { self.plan = plan; return }
        }
        let look = try gpu.look(dark: plan.theme.dark)
        var frame = plan.frame
        let lit = plan.keys.filter { $0.rect.width > 6 && $0.rect.height > 6 }.map { key in
            let tube = TerminalTouchRetroArtwork.Neon.tube(key.tone, dark: plan.theme.dark)
            return NeonKey(rect: SIMD4(Float(key.rect.minX), Float(key.rect.minY), Float(key.rect.width), Float(key.rect.height)),
                           top: SIMD4(NeonGridLight.linear(tube.top), 1), bottom: SIMD4(NeonGridLight.linear(tube.bottom), 1),
                           shape: SIMD4(Float(TerminalTouchRetroArtwork.radius(size: key.rect.size, role: .letter, design: .neonGrid)), 0, 0, 0))
        }
        let keys = lit.isEmpty ? nil : gpu.device.makeBuffer(bytes: lit, length: MemoryLayout<NeonKey>.stride * lit.count)

        // Soft light needs few pixels.
        let shrink = min(1, 512 / plan.size.width)
        guard let glow = texture(width: plan.size.width * shrink, height: plan.size.height * shrink, format: NeonGridGPU.lightFormat) else { return }
        let glowPass = MTLRenderPassDescriptor()
        glowPass.colorAttachments[0].texture = glow
        glowPass.colorAttachments[0].loadAction = .clear
        glowPass.colorAttachments[0].storeAction = .store
        if let encoder = command.makeRenderCommandEncoder(descriptor: glowPass) {
            if let keys {
                encoder.setRenderPipelineState(look.glow)
                encoder.setVertexBytes(&frame, length: MemoryLayout<NeonFrame>.stride, index: 0)
                encoder.setVertexBuffer(keys, offset: 0, index: 2)
                encoder.setFragmentBuffer(keys, offset: 0, index: 2)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lit.count)
            }
            encoder.endEncoding()
        }

        let width = plan.size.width * plan.scale, height = max(2, (plan.horizon - plan.top) * plan.scale)
        guard let sky = texture(width: width, height: height, format: NeonGridGPU.lightFormat, mipmapped: true),
              let fine = texture(width: width, height: height, format: NeonGridGPU.lightFormat, samples: 4) else { return }
        let skyPass = MTLRenderPassDescriptor()
        skyPass.colorAttachments[0].texture = fine
        skyPass.colorAttachments[0].resolveTexture = sky
        skyPass.colorAttachments[0].loadAction = .dontCare
        skyPass.colorAttachments[0].storeAction = .multisampleResolve
        if let encoder = command.makeRenderCommandEncoder(descriptor: skyPass) {
            encoder.setRenderPipelineState(look.sky)
            encoder.setVertexBytes(&frame, length: MemoryLayout<NeonFrame>.stride, index: 0)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<NeonFrame>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            let peaks = NeonGridRange.mesh(for: plan)
            if !peaks.isEmpty, let buffer = gpu.device.makeBuffer(bytes: peaks, length: MemoryLayout<NeonPeak>.stride * peaks.count) {
                encoder.setRenderPipelineState(look.peaks)
                encoder.setVertexBuffer(buffer, offset: 0, index: 2)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: peaks.count)
            }
            encoder.endEncoding()
        }
        if let blit = command.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: sky)
            blit.endEncoding()
        }
        self.plan = plan
        self.sky = sky; self.glow = glow; self.keys = keys
        keyCount = lit.count
    }

    /// Forget the bake, after the GPU refused it.
    func invalidate() { plan = nil }

    func draw(_ motion: NeonGridMotion, into target: MTLTexture, with command: MTLCommandBuffer) throws {
        guard let plan, let sky, let glow else { return }
        let look = try gpu.look(dark: plan.theme.dark)
        var frame = plan.frame
        frame.travel = Float(motion.travel)
        frame.slits = Float(motion.slits)
        frame.energy = Float(motion.energy)
        frame.flare = Float(motion.flare)
        var strikes = motion.presses.map { press in
            NeonStrike(color: SIMD4(press.color, 1),
                       rect: SIMD4(Float(press.rect.minX), Float(press.rect.minY), Float(press.rect.width), Float(press.rect.height)),
                       column: Float(press.column), halfWidth: Float(press.halfWidth), level: Float(press.level),
                       ripple: Float(press.ripple), rippleGain: Float(press.rippleGain), start: Float(press.start),
                       heads: SIMD2<Float>(press.heads), gains: SIMD2<Float>(press.gains), sweep: Float(press.sweep))
        }
        frame.strikeCount = UInt32(strikes.count)
        if strikes.isEmpty { strikes = [NeonStrike()] }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if depth?.width != target.width || depth?.height != target.height {
            depth = texture(width: CGFloat(target.width), height: CGFloat(target.height), format: NeonGridGPU.depthFormat, passing: true)
        }
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Neon Grid"
        encoder.setVertexBytes(&frame, length: MemoryLayout<NeonFrame>.stride, index: 0)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<NeonFrame>.stride, index: 0)
        encoder.setFragmentBytes(strikes, length: MemoryLayout<NeonStrike>.stride * strikes.count, index: 1)
        encoder.setFragmentTexture(sky, index: 0)
        encoder.setFragmentTexture(glow, index: 1)
        if let keys {
            encoder.setVertexBuffer(keys, offset: 0, index: 2)
            encoder.setFragmentBuffer(keys, offset: 0, index: 2)
            encoder.setRenderPipelineState(look.cover)
            encoder.setDepthStencilState(gpu.marks)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: keyCount)
        }
        encoder.setRenderPipelineState(look.world)
        encoder.setDepthStencilState(gpu.avoids)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if keys != nil {
            encoder.setRenderPipelineState(look.glass)
            encoder.setDepthStencilState(gpu.ignores)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: keyCount)
        }
        encoder.endEncoding()
    }

    private func texture(width: CGFloat, height: CGFloat, format: MTLPixelFormat, mipmapped: Bool = false, samples: Int = 1,
                         passing: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, Int(width.rounded())),
                                                         height: max(1, Int(height.rounded())), mipmapped: mipmapped)
        // What only lives during a pass never needs to leave the GPU's tiles.
        let passing = passing || samples > 1
        d.storageMode = passing && gpu.device.supportsFamily(.apple1) ? .memoryless : .private
        d.usage = passing ? .renderTarget : [.renderTarget, .shaderRead]
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        return gpu.device.makeTexture(descriptor: d)
    }
}

/// Two low mountain ranges with a valley for the sun, as plain silhouettes.
nonisolated private enum NeonGridRange {
    @MainActor static func mesh(for plan: NeonGridPlan) -> [NeonPeak] {
        range(plan, near: 0, height: 0.52, reach: 0.34, waves: [(97, 0.31), (41, 0.72), (17, 0.18)])
            + range(plan, near: 1, height: 0.44, reach: 0.50, waves: [(83, 0.64), (37, 0.12), (13, 0.55)])
    }

    /// `waves` are folded lines of a given length and phase; a few added together make a ridge.
    @MainActor private static func range(_ plan: NeonGridPlan, near: Float, height: Double, reach: Double,
                                         waves: [(length: Double, phase: Double)]) -> [NeonPeak] {
        let width = Double(plan.size.width), horizon = Double(plan.horizon), sky = horizon - Double(plan.top)
        guard sky > 12, width > 40 else { return [] }
        let weights = [0.55, 0.30, 0.15]
        func ridge(_ x: Double) -> Double {
            let away = abs(x - width / 2) - Double(plan.sunRadius) * 0.94
            let e = min(1, max(0, away / max(1, width * reach)))
            let shape = zip(waves, weights).reduce(0) { sum, wave in
                let t = x / wave.0.length + wave.0.phase
                return sum + wave.1 * (1 - abs(2 * (t - t.rounded(.down)) - 1))
            }
            return sky * height * e * (2 - e) * (0.35 + 0.80 * shape)
        }
        let step = 3.0, floor = Float(horizon)
        var vertices: [NeonPeak] = []
        for index in 0..<Int((width / step).rounded(.up)) {
            let x = Double(index) * step, a = ridge(x), b = ridge(x + step)
            guard max(a, b) > 0.2 else { continue }
            func top(_ x: Double, _ h: Double) -> NeonPeak { .init(position: SIMD2(Float(x), floor - Float(h)), crest: 0, range: near) }
            func foot(_ x: Double, _ h: Double) -> NeonPeak { .init(position: SIMD2(Float(x), floor), crest: Float(h), range: near) }
            vertices += [top(x, a), foot(x, a), top(x + step, b), top(x + step, b), foot(x, a), foot(x + step, b)]
        }
        return vertices
    }
}
#endif
