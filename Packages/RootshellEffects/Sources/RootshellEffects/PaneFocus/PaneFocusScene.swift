import CoreGraphics
import Metal
import os
import simd

/// Matches PictureUniforms in PaneFocusShared.h.
nonisolated struct PaneFocusPictureUniforms {
    var size = SIMD2<Float>.zero
    var time: Float = 0
    var seed: Float = 0
    var origin = SIMD2<Float>.zero
    var direction = SIMD2<Float>(1, 0)
    var scale: Float = 1
    var strength: Float = 1
    var gaining: Float = 1
    var touched: Float = 0
    var tint = SIMD4<Float>(0.3, 0.6, 1, 1)
    var paper = SIMD4<Float>(0, 0, 0, 0)
    var extended: Float = 0
}

/// Matches LightUniforms in PaneFocusShared.h. Rects are in points.
nonisolated struct PaneFocusLightUniforms {
    var size = SIMD2<Float>.zero
    var time: Float = 0
    var seed: Float = 0
    var from = SIMD4<Float>.zero
    var to = SIMD4<Float>.zero
    var direction = SIMD2<Float>(1, 0)
    var exit = SIMD2<Float>.zero
    var entry = SIMD2<Float>.zero
    var radius = SIMD2<Float>.zero
    var plays = SIMD2<Float>(1, 1)
    var standIn = SIMD2<Float>.zero
    var tint = SIMD4<Float>(0.3, 0.6, 1, 1)
    var paper = SIMD4<Float>(0, 0, 0, 0)
    var scale: Float = 1
    var strength: Float = 1
    var touched: Float = 0
    var iridescent: Float = 0
}

/// Where a focus change starts, ends and travels, in one coordinate space.
nonisolated struct PaneFocusPath: Equatable {
    /// Unit vector from the old pane to the new one.
    var direction: SIMD2<Float>
    /// On the old pane's outline, facing the new one.
    var exit: CGPoint
    /// On the new pane's outline, facing the old one.
    var entry: CGPoint

    init(from: CGRect, to: CGRect) {
        // Side by side panes face each other across the span they share.
        func facing(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> (a: CGFloat, b: CGFloat) {
            let low = max(a.lowerBound, b.lowerBound), high = min(a.upperBound, b.upperBound)
            if low < high { return ((low + high) / 2, (low + high) / 2) }
            return a.upperBound <= b.lowerBound ? (a.upperBound, b.lowerBound) : (a.lowerBound, b.upperBound)
        }
        let x = facing(from.minX...from.maxX, to.minX...to.maxX)
        let y = facing(from.minY...from.maxY, to.minY...to.maxY)
        let apartX = max(to.minX - from.maxX, from.minX - to.maxX)
        let apartY = max(to.minY - from.maxY, from.minY - to.maxY)
        if apartX >= apartY {
            let right = to.midX >= from.midX
            exit = CGPoint(x: right ? from.maxX : from.minX, y: y.a)
            entry = CGPoint(x: right ? to.minX : to.maxX, y: y.b)
            direction = SIMD2(right ? 1 : -1, 0)
        } else {
            let down = to.midY >= from.midY
            exit = CGPoint(x: x.a, y: down ? from.maxY : from.minY)
            entry = CGPoint(x: x.b, y: down ? to.minY : to.maxY)
            direction = SIMD2(0, down ? 1 : -1)
        }
        // Panes that only meet at a corner, or overlap, take the line between them.
        let line = SIMD2(Float(to.midX - from.midX), Float(to.midY - from.midY))
        if (apartX > 0 && apartY > 0) || max(apartX, apartY) < 0, simd_length(line) > 1 {
            direction = simd_normalize(line)
        }
    }
}

/// Compiled programs, kept for the life of the app.
final class PaneFocusAssets {
    static let shared: PaneFocusAssets? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary() else { return nil }
        return PaneFocusAssets(device: device, library: library)
    }()

    nonisolated static let logger = Logger(subsystem: "com.rootshell", category: "PaneFocusEffect")

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let library: MTLLibrary
    private var pipelines: [String: MTLRenderPipelineState] = [:]

    init?(device: MTLDevice, library: MTLLibrary) {
        guard let queue = device.makeCommandQueue() else { return nil }
        queue.label = "Pane focus"
        self.device = device
        self.queue = queue
        self.library = library
    }

    func warm(_ effect: PaneFocusEffect) {
        _ = PaneFocusPictureScene(assets: self, effect: effect, format: .bgra8Unorm)
        _ = PaneFocusLightScene(assets: self, effect: effect, standsIn: false)
        if effect.redrawsPicture { _ = PaneFocusLightScene(assets: self, effect: effect, standsIn: true) }
    }

    func pipeline(vertex: String = "closeScreenVertex", fragment: String, format: MTLPixelFormat,
                  blends: Bool) -> MTLRenderPipelineState? {
        let key = "\(vertex)/\(fragment)/\(format.rawValue)"
        if let cached = pipelines[key] { return cached }
        guard let vertexFunction = library.makeFunction(name: vertex),
              let fragmentFunction = library.makeFunction(name: fragment) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = format
        color.isBlendingEnabled = blends
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do {
            let state = try device.makeRenderPipelineState(descriptor: descriptor)
            pipelines[key] = state
            return state
        } catch {
            Self.logger.error("\(fragment, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// Redraws one terminal's frame. Built on the main actor, then used by one thread.
nonisolated final class PaneFocusPictureScene {
    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let blurs: Bool
    private let halfSizeBlur: MTLRenderPipelineState?
    private var softened: MTLTexture?
    private var blurred: MTLTexture?

    @MainActor
    init?(assets: PaneFocusAssets, effect: PaneFocusEffect, format: MTLPixelFormat) {
        let fragment: String
        switch effect {
        case .rackFocus: fragment = "focusRackFragment"
        case .jelly: fragment = "focusJellyFragment"
        case .ripple: fragment = "focusRippleFragment"
        case .foil: fragment = "focusFoilFragment"
        case .foggedGlass: fragment = "focusFogFragment"
        case .degauss: fragment = "focusDegaussFragment"
        case .doze: fragment = "focusDozeFragment"
        case .off, .autofocus, .pixieDust, .smoke, .embers: return nil
        }
        guard let pipeline = assets.pipeline(fragment: fragment, format: format, blends: false) else { return nil }
        if effect == .rackFocus {
            guard let blur = assets.pipeline(fragment: "focusRackBlurFragment", format: .rgba16Float, blends: false) else { return nil }
            halfSizeBlur = blur
        } else {
            halfSizeBlur = nil
        }
        self.pipeline = pipeline
        device = assets.device
        blurs = effect == .rackFocus || effect == .foggedGlass
    }

    func encode(_ command: MTLCommandBuffer, source: MTLTexture, target: MTLTexture,
                uniforms: PaneFocusPictureUniforms) -> Bool {
        var picture = source
        if blurs {
            guard let copy = softenedCopy(of: source, command: command) else { return false }
            picture = copy
        }
        var u = uniforms
        u.size = SIMD2(Float(target.width), Float(target.height))
        var blur: MTLTexture?
        if let halfSizeBlur {
            guard let half = halfSizeTarget(for: target),
                  draw(command, halfSizeBlur, into: half, reading: [picture], uniforms: &u) else { return false }
            blur = half
        }
        return draw(command, pipeline, into: target, reading: [picture, blur], uniforms: &u)
    }

    private func draw(_ command: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, into target: MTLTexture,
                      reading textures: [MTLTexture?], uniforms: inout PaneFocusPictureUniforms) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout.stride(ofValue: uniforms), index: 0)
        for (index, texture) in textures.enumerated() { encoder.setFragmentTexture(texture, index: index) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    private func halfSizeTarget(for target: MTLTexture) -> MTLTexture? {
        let width = max(1, target.width / 2), height = max(1, target.height / 2)
        if let blurred, blurred.width == width, blurred.height == height { return blurred }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget, .shaderRead]
        blurred = device.makeTexture(descriptor: descriptor)
        return blurred
    }

    /// Wide blurs read from a mip chain, which the terminal's surface has no room for.
    private func softenedCopy(of source: MTLTexture, command: MTLCommandBuffer) -> MTLTexture? {
        if softened?.width != source.width || softened?.height != source.height || softened?.pixelFormat != source.pixelFormat {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: source.pixelFormat, width: source.width, height: source.height, mipmapped: true)
            descriptor.mipmapLevelCount = min(descriptor.mipmapLevelCount, 6)
            descriptor.storageMode = .private
            descriptor.usage = .shaderRead
            softened = device.makeTexture(descriptor: descriptor)
        }
        guard let softened, let blit = command.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: source.width, height: source.height, depth: 1),
                  to: softened, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        if softened.mipmapLevelCount > 1 { blit.generateMipmaps(for: softened) }
        blit.endEncoding()
        return softened
    }
}

/// Draws around and between both panes. Built on the main actor, then used by one thread.
nonisolated final class PaneFocusLightScene {
    static let format = MTLPixelFormat.bgra8Unorm

    private struct Layer {
        let pipeline: MTLRenderPipelineState
        /// Zero for a full-screen pass.
        var sprites = 0
    }
    private let layers: [Layer]

    @MainActor
    init?(assets: PaneFocusAssets, effect: PaneFocusEffect, standsIn: Bool) {
        var programs: [(vertex: String, fragment: String, sprites: Int)] = []
        if standsIn { programs.append(("closeScreenVertex", "focusSheenFragment", 0)) }
        switch effect {
        case .autofocus: programs.append(("closeScreenVertex", "focusReticleFragment", 0))
        case .smoke: programs.append(("closeScreenVertex", "focusSmokeFragment", 0))
        case .pixieDust:
            programs.append(("closeScreenVertex", "focusTrailFragment", 0))
            programs.append(("focusDustVertex", "focusDustFragment", 310))
        case .embers:
            programs.append(("closeScreenVertex", "focusEmberFragment", 0))
            programs.append(("focusSparkVertex", "focusSparkFragment", 176))
        case .doze: programs.append(("focusSnoozeVertex", "focusSnoozeFragment", 3))
        case .off, .rackFocus, .jelly, .ripple, .foil, .foggedGlass, .degauss: break
        }
        guard !programs.isEmpty else { return nil }
        var layers: [Layer] = []
        for program in programs {
            guard let pipeline = assets.pipeline(vertex: program.vertex, fragment: program.fragment,
                                                 format: Self.format, blends: true) else { return nil }
            layers.append(Layer(pipeline: pipeline, sprites: program.sprites))
        }
        self.layers = layers
    }

    func encode(_ command: MTLCommandBuffer, target: MTLTexture, uniforms: PaneFocusLightUniforms) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var u = uniforms
        u.size = SIMD2(Float(target.width), Float(target.height))
        encoder.setVertexBytes(&u, length: MemoryLayout.stride(ofValue: u), index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout.stride(ofValue: u), index: 0)
        for layer in layers {
            encoder.setRenderPipelineState(layer.pipeline)
            if layer.sprites > 0 {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: layer.sprites)
            } else {
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        encoder.endEncoding()
        return true
    }
}
