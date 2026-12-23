// JellyfishScene.swift
// rootshell

import CoreGraphics
import Foundation
import Metal
import simd

/// What the main thread decides about the picture.
nonisolated struct JellyfishLook: Sendable, Equatable {
    /// By species, then a few hue variations of each.
    var palettes: [[JellyfishPalette]] = []
    var ink = false
    var opacity: Float = 0
    var bloom: Float = 0
    var shimmer = true
    /// Battery Saver and Reduce Motion: fewer hairs and flecks.
    var economical = false

    func palette(_ jelly: Jellyfish) -> JellyfishPalette {
        guard palettes.indices.contains(Int(jelly.species.rawValue)) else { return jelly.species.naturalPalette }
        let choices = palettes[Int(jelly.species.rawValue)]
        return choices.isEmpty ? jelly.species.naturalPalette : choices[abs(jelly.colorIndex) % choices.count]
    }
}

/// Simulates and draws the animals. Knows nothing of views, so a harness can
/// run exactly what ships. Used on one thread.
nonisolated final class JellyfishScene {
    static let framesInFlight = 2
    static let perspective: Float = 13
    /// Glow is drawn at this many pixels per point whatever the screen.
    private static let glowScale: CGFloat = 0.5
    private static let bufferLength = 256 * 1024

    let assets: JellyfishAssets
    var look = JellyfishLook()
    private(set) var swarm = JellyfishSwarm()
    private var bodies: [UUID: JellyfishBody] = [:]
    private var time: TimeInterval = 0
    private var waterSize: CGSize?

    private let buffers: [MTLBuffer]
    private var bufferIndex = 0
    private var cursor = 0
    private var tissue: MTLTexture?
    private var glowScene: MTLTexture?
    private var glowSmall: MTLTexture?
    private var glowHaze: MTLTexture?
    private var glowMap: MTLTexture?
    /// Where the last glow lies, in points. A frame uses the one made after the
    /// frame before, so its own pass waits for nothing; a blur that old looks the same.
    private var glowArea: SIMD4<Float>?
    private var glowIsFresh = false
    private var glowIsStill = true

    init(assets: JellyfishAssets) throws {
        self.assets = assets
        buffers = try (0..<Self.framesInFlight).map { index in
            guard let buffer = assets.device.makeBuffer(length: Self.bufferLength, options: .storageModeShared) else {
                throw JellyfishFailure.unavailable("Frame buffer")
            }
            buffer.label = "Jellyfish frame \(index)"
            return buffer
        }
    }

    // MARK: Life

    var isEmpty: Bool { swarm.jellies.isEmpty }

    /// `spawnFrameTime` counts from now.
    func add(_ visitors: [Jellyfish]) {
        let room = JellyfishSwarm.maximumPopulation - swarm.jellies.count
        for var visitor in visitors.prefix(max(room, 0)) {
            visitor.delay(by: time)
            swarm.jellies.append(visitor)
        }
    }

    func removeAll() {
        swarm.jellies = []
        bodies = [:]
        time = 0
        waterSize = nil
        releaseTextures()
    }

    func setCalm(_ calm: Bool) {
        for i in swarm.jellies.indices where swarm.jellies[i].calmDrift != calm {
            swarm.jellies[i].calmDrift = calm
            bodies[swarm.jellies[i].id] = nil
        }
    }

    /// Moves everyone on by `dt` in water of this size. Returns how many have left it.
    func advance(dt: TimeInterval, size: CGSize, field: TextAvoidanceField?, lowPower: Bool) -> Int {
        guard size.width > 1, size.height > 1, !isEmpty else { return 0 }
        let dt = min(max(dt, 0), 0.1)
        if let old = waterSize, old != size {
            for jelly in swarm.jellies {
                let from = jelly.position(at: time, in: old), to = jelly.position(at: time, in: size)
                bodies[jelly.id]?.carry(by: SIMD2(Float(to.x - from.x), Float(to.y - from.y)))
            }
        }
        waterSize = size
        time += dt
        for i in swarm.jellies.indices where time >= swarm.jellies[i].spawnFrameTime {
            swarm.steer(index: i, frameTime: time, size: size, dt: dt, field: field, lowPower: lowPower)
            let jelly = swarm.jellies[i]
            let place = jelly.renderPosition(at: time, in: size), velocity = jelly.laneVelocity(in: size)
            bodies[jelly.id, default: JellyfishBody(jelly)].step(
                lane: SIMD2(Float(place.x), Float(place.y)), velocity: SIMD2(Float(velocity.dx), Float(velocity.dy)),
                lean: SIMD2(Float(jelly.avoidVel.dx), Float(jelly.avoidVel.dy)), dt: Float(max(dt, 1e-4)))
        }
        let before = swarm.jellies.count, now = time
        swarm.jellies.removeAll { jelly in
            guard jelly.isComplete(at: now, in: size) else { return false }
            bodies[jelly.id] = nil
            return true
        }
        if isEmpty { time = 0 }
        return before - swarm.jellies.count
    }

    // MARK: Area

    private struct Visible {
        let jelly: Jellyfish
        let body: JellyfishBody
        let area: SIMD4<Float>      // origin, size
    }

    /// Animals on screen, farthest first, with the part of the view each lights.
    private func visible(in size: CGSize) -> [Visible] {
        let limit = SIMD2(Float(size.width), Float(size.height))
        return swarm.jellies.sorted { $0.visualDepth < $1.visualDepth }.compactMap { jelly in
            guard let body = bodies[jelly.id], body.isPlaced else { return nil }
            let (low, high) = body.bounds(perspective: Self.perspective * body.radius)
            let a = simd_clamp(low, .zero, limit), b = simd_clamp(high, .zero, limit)
            guard b.x - a.x > 1, b.y - a.y > 1 else { return nil }
            return Visible(jelly: jelly, body: body, area: SIMD4(a.x, a.y, b.x - a.x, b.y - a.y))
        }
    }

    /// The part of the view with anything in it, in points.
    func area(in size: CGSize) -> CGRect? {
        let areas = visible(in: size).map { CGRect(x: CGFloat($0.area.x), y: CGFloat($0.area.y), width: CGFloat($0.area.z), height: CGFloat($0.area.w)) }
        guard let first = areas.first, look.opacity > 0 else { return nil }
        return areas.dropFirst().reduce(first) { $0.union($1) }
    }

    // MARK: Textures

    func releaseTextures() {
        tissue = nil; glowScene = nil; glowMap = nil
        glowSmall = nil; glowHaze = nil
        glowArea = nil
        assets.releaseSkins()
    }

    private func texture(_ width: Int, _ height: Int, _ usage: MTLTextureUsage, _ label: String, transient: Bool = false) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(width, 1), height: max(height, 1), mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .private
        // Lives in tile memory for one pass and never reaches RAM.
        if transient { descriptor.storageMode = .memoryless }
        guard let texture = assets.device.makeTexture(descriptor: descriptor) else { throw JellyfishFailure.unavailable(label) }
        texture.label = label
        return texture
    }

    private func prepareTissue(width: Int, height: Int) throws {
        if tissue?.width != width || tissue?.height != height {
            tissue = try texture(width, height, assets.readsTileMemory ? .renderTarget : [.renderTarget, .shaderRead],
                                 "Jellyfish tissue", transient: assets.readsTileMemory)
        }
    }

    private func prepareGlow(_ region: CGRect) throws {
        // Whole multiples of the quarter-size steps.
        let w = max(Int((region.width * Self.glowScale / 4).rounded(.up)), 1) * 4, h = max(Int((region.height * Self.glowScale / 4).rounded(.up)), 1) * 4
        guard glowMap?.width != w || glowMap?.height != h else { return }
        glowScene = try texture(w, h, [.renderTarget, .shaderRead], "Jellyfish glow source")
        glowSmall = try texture(w / 4, h / 4, [.shaderRead, .shaderWrite], "Jellyfish glow, small")
        glowHaze = try texture(w / 4, h / 4, [.shaderRead, .shaderWrite], "Jellyfish haze")
        glowMap = try texture(w, h, [.shaderRead, .shaderWrite], "Jellyfish glow")
    }

    // MARK: Records

    private func place<T>(_ values: [T]) -> Int {
        let start = cursor
        guard start + values.count * MemoryLayout<T>.stride <= Self.bufferLength else { return 0 }
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress { memcpy(buffers[bufferIndex].contents() + start, base, raw.count) }
        }
        cursor = (start + values.count * MemoryLayout<T>.stride + 255) & ~255
        return start
    }

    private struct Placed {
        var body: JellyfishBody
        var bodyOffset: Int
        var ringOffset: Int
        var nodeOffset: Int
        var armOffset: Int
        var backOffset: Int
        var backCount: Int
        var frontOffset: Int
        var frontCount: Int
        var skin: MTLTexture
    }

    /// How long ago this animal's light show began, while it lasts.
    private func flashAge(_ jelly: Jellyfish) -> TimeInterval? {
        guard look.shimmer, !jelly.calmDrift, !look.ink else { return nil }
        return jelly.shimmerTimes.lazy.map { [time] in time - $0 }.first { $0 >= 0 && $0 < Jellyfish.flashDuration }
    }

    private func record(_ item: Visible, pixelsPerPoint: Float) -> JellyfishBodyRecord {
        let jelly = item.jelly, body = item.body, anatomy = body.anatomy, palette = look.palette(jelly)
        let depth = Float(jelly.visualDepth), beat = max(body.contraction, 0)
        let appear = simd_smoothstep(Float(0), 1.6, body.age)
        var flash = SIMD4<Float>(-1, 0, jelly.colorIndex % 2 == 0 ? 1 : -1, anatomy.stain)
        if let age = flashAge(jelly) {
            flash.x = Float(age)
            flash.y = 0.95
        }
        let wobble = body.wobble
        return JellyfishBodyRecord(
            center: SIMD4(body.center.x, body.center.y, Self.perspective * body.radius, body.radius),
            side: SIMD4(body.side, body.contraction), front: SIMD4(body.front, anatomy.tipLight), down: SIMD4(body.down, body.seed),
            gel: SIMD4(palette.gel, anatomy.gelDensity), pigment: SIMD4(palette.pigment, anatomy.pigmentDensity),
            organ: SIMD4(palette.organ, anatomy.organLight * (0.82 + 0.36 * beat)),
            spark: SIMD4(palette.spark, anatomy.restingSpark * (0.75 + 0.25 * sin(body.age * 0.7))),
            form: SIMD4(anatomy.lappets, anatomy.lappetDepth, anatomy.relief, anatomy.gloss),
            sway: SIMD4(body.bend.x, body.bend.y, wobble.x, wobble.y),
            // Distant animals are a little soft and dim, like anything seen through water.
            optics: SIMD4((1 - depth) * 0.8 * pixelsPerPoint / 3, (0.62 + 0.38 * depth) * appear, anatomy.lightDepth, body.flare),
            flash: flash)
    }

    private func placeRecords(_ item: Visible, pixelsPerPoint: Float, command: MTLCommandBuffer) throws -> Placed {
        let body = item.body, anatomy = body.anatomy
        func strandRecord(_ strand: JellyfishBody.Strand, isArm: Bool) -> JellyfishStrandRecord {
            let width = (isArm ? anatomy.armWidth : anatomy.tentacleWidth) * body.radius
            return JellyfishStrandRecord(path: SIMD4(Float(strand.first), Float(strand.count), width, strand.phase),
                                         look: SIMD4(strand.turn, isArm ? anatomy.frill : anatomy.coil * body.radius,
                                                     isArm ? 0 : anatomy.beads, anatomy.coils))
        }
        // Strands rooted on the far side of the margin pass behind the bell.
        let back = body.tentacles.filter { body.margin($0.turn).place.z < 0 }, front = body.tentacles.filter { body.margin($0.turn).place.z >= 0 }
        return Placed(body: body, bodyOffset: place([record(item, pixelsPerPoint: pixelsPerPoint)]), ringOffset: place(body.rings),
                      nodeOffset: place(body.nodes), armOffset: place(body.arms.map { strandRecord($0, isArm: true) }),
                      backOffset: place(back.map { strandRecord($0, isArm: false) }), backCount: back.count,
                      frontOffset: place(front.map { strandRecord($0, isArm: false) }), frontCount: front.count,
                      skin: try assets.skin(body.species, command: command))
    }

    // MARK: Drawing

    private func draw(_ animals: [Placed], _ encoder: MTLRenderCommandEncoder, _ pipelines: JellyfishAssets.Pipelines, coarse: Bool) {
        let buffer = buffers[bufferIndex]
        for animal in animals {
            let anatomy = animal.body.anatomy, shellGrid = coarse ? assets.shellGlowGrid : assets.shellGrid
            encoder.setVertexBuffer(buffer, offset: animal.bodyOffset, index: 1)
            encoder.setFragmentBuffer(buffer, offset: animal.bodyOffset, index: 1)
            encoder.setFragmentTexture(animal.skin, index: 0)

            func tentacles(_ offset: Int, _ count: Int) {
                guard count > 0 else { return }
                var steps = UInt32((anatomy.tentacleNodes - 1) * (coarse ? 1 : 5))
                encoder.setCullMode(.none)
                encoder.setRenderPipelineState(pipelines.tentacle)
                encoder.setVertexBuffer(buffer, offset: animal.nodeOffset, index: 2)
                encoder.setVertexBuffer(buffer, offset: offset, index: 3)
                encoder.setVertexBytes(&steps, length: 4, index: 4)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: Int(steps + 1) * 2, instanceCount: count)
            }
            func shell(near: Bool) {
                var outerFirst: UInt32 = near ? 0 : 1, rings = UInt32(JellyfishBody.ringCount)
                encoder.setCullMode(near ? .front : .back)
                encoder.setRenderPipelineState(pipelines.shell)
                encoder.setVertexBuffer(buffer, offset: animal.ringOffset, index: 2)
                encoder.setVertexBytes(&outerFirst, length: 4, index: 3)
                encoder.setVertexBytes(&rings, length: 4, index: 4)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: shellGrid.count, indexType: .uint16,
                                              indexBuffer: shellGrid.indices, indexBufferOffset: 0, instanceCount: 2)
            }
            tentacles(animal.backOffset, animal.backCount)
            shell(near: false)
            if anatomy.arms > 0 {
                let grid = coarse ? assets.armGlowGrid : assets.armGrid
                var steps = UInt32(coarse ? JellyfishAssets.armSteps / 4 : JellyfishAssets.armSteps)
                encoder.setCullMode(.none)
                encoder.setRenderPipelineState(pipelines.arm)
                encoder.setVertexBuffer(buffer, offset: animal.nodeOffset, index: 2)
                encoder.setVertexBuffer(buffer, offset: animal.armOffset, index: 3)
                encoder.setVertexBytes(&steps, length: 4, index: 4)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: grid.count, indexType: .uint16,
                                              indexBuffer: grid.indices, indexBufferOffset: 0, instanceCount: anatomy.arms)
            }
            shell(near: true)
            tentacles(animal.frontOffset, animal.frontCount)
            if anatomy.fringe.x > 0, !coarse {
                var fringe = anatomy.fringe, steps: UInt32 = 6
                if look.economical { fringe.x = (fringe.x / 2).rounded() }
                encoder.setCullMode(.none)
                encoder.setRenderPipelineState(pipelines.fringe)
                encoder.setVertexBuffer(buffer, offset: animal.ringOffset + MemoryLayout<JellyfishRing>.stride * (JellyfishBody.ringCount - 1), index: 2)
                encoder.setVertexBytes(&fringe, length: 16, index: 3)
                encoder.setVertexBytes(&steps, length: 4, index: 4)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 14, instanceCount: Int(fringe.x))
            }
        }
    }

    /// Draws `region` of the view, in points, over the whole of `target`.
    func encode(into target: MTLTexture, region: CGRect, size: CGSize, command: MTLCommandBuffer) throws {
        let animals = visible(in: size), pixelsPerPoint = Float(target.width) / Float(max(region.width, 1))
        bufferIndex = (bufferIndex + 1) % buffers.count
        cursor = 0
        try prepareTissue(width: target.width, height: target.height)
        if glowMap == nil { try prepareGlow(region) }
        guard let tissue, let glowMap else { throw JellyfishFailure.unavailable("Textures") }
        let placed = try animals.map { try placeRecords($0, pixelsPerPoint: pixelsPerPoint, command: command) }
        let areas = place(animals.map(\.area))
        glowIsStill = !animals.contains { flashAge($0.jelly) != nil } && glowArea != nil
        let glows = look.bloom > 0 && !placed.isEmpty

        let bounds = SIMD4(Float(region.minX), Float(region.minY), Float(region.width), Float(region.height))
        var frame = JellyfishFrameRecord(region: bounds, target: SIMD4(Float(target.width), Float(target.height), pixelsPerPoint, Float(time)),
                                         look: SIMD4(look.opacity, look.ink ? 1 : 0, glowArea == nil ? 0 : look.bloom * (look.ink ? 0.5 : 1.3), 0),
                                         glow: glowArea ?? bounds)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tissue
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = assets.readsTileMemory ? .dontCare : .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        func present(_ attachment: MTLRenderPassColorAttachmentDescriptor) {
            attachment.texture = target
            attachment.loadAction = .clear
            attachment.storeAction = .store
            attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
        }
        if assets.readsTileMemory { present(pass.colorAttachments[1]) }
        guard var encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw JellyfishFailure.unavailable("Frame pass") }
        encoder.label = "Jellyfish frame"
        func bindFrame() {
            encoder.setVertexBytes(&frame, length: MemoryLayout<JellyfishFrameRecord>.stride, index: 0)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<JellyfishFrameRecord>.stride, index: 0)
        }
        if !placed.isEmpty {
            bindFrame()
            if glowArea != nil, glows, !look.economical {
                encoder.setRenderPipelineState(assets.snow)
                encoder.setFragmentTexture(glowMap, index: 0)
                for (index, animal) in placed.enumerated() {
                    encoder.setVertexBuffer(buffers[bufferIndex], offset: animal.bodyOffset, index: 1)
                    encoder.setVertexBuffer(buffers[bufferIndex], offset: areas + index * MemoryLayout<SIMD4<Float>>.stride, index: 2)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 90)
                }
            }
            draw(placed, encoder, assets.frame, coarse: false)
        }
        if !assets.readsTileMemory {
            encoder.endEncoding()
            let finish = MTLRenderPassDescriptor()
            present(finish.colorAttachments[0])
            guard let next = command.makeRenderCommandEncoder(descriptor: finish) else { throw JellyfishFailure.unavailable("Finish pass") }
            encoder = next
            encoder.label = "Jellyfish finish"
            encoder.setFragmentTexture(tissue, index: 1)
            bindFrame()
        }
        if !placed.isEmpty {
            encoder.setCullMode(.none)
            encoder.setRenderPipelineState(assets.finish)
            encoder.setVertexBuffer(buffers[bufferIndex], offset: areas, index: 1)
            encoder.setFragmentTexture(glowMap, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: placed.count)
        }
        encoder.endEncoding()

        // Every other frame is plenty for a blur, except while light races through someone.
        glowIsFresh = glows && glowIsStill && !glowIsFresh
        if !glows {
            glowArea = nil
        } else if !glowIsFresh {
            try prepareGlow(region)
            try encodeGlow(placed, frame: frame, command: command)
            glowArea = bounds
        }
    }

    /// Draws the animals small and coarse, then blurs them for the next frame.
    private func encodeGlow(_ placed: [Placed], frame: JellyfishFrameRecord, command: MTLCommandBuffer) throws {
        guard let glowScene, let glowSmall, let glowHaze, let glowMap else { throw JellyfishFailure.unavailable("Glow textures") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = glowScene
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw JellyfishFailure.unavailable("Glow pass") }
        encoder.label = "Jellyfish glow"
        var small = frame
        small.target = SIMD4(Float(glowScene.width), Float(glowScene.height), Float(glowScene.width) / frame.region.z, frame.target.w)
        encoder.setVertexBytes(&small, length: MemoryLayout<JellyfishFrameRecord>.stride, index: 0)
        encoder.setFragmentBytes(&small, length: MemoryLayout<JellyfishFrameRecord>.stride, index: 0)
        draw(placed, encoder, assets.glow, coarse: true)
        encoder.endEncoding()

        guard let blur = command.makeComputeCommandEncoder() else { throw JellyfishFailure.unavailable("Glow blur") }
        blur.label = "Jellyfish glow blur"
        func step(_ state: MTLComputePipelineState, _ textures: [MTLTexture]) {
            blur.setComputePipelineState(state)
            for (index, texture) in textures.enumerated() { blur.setTexture(texture, index: index) }
            guard let output = textures.last else { return }
            blur.dispatchThreadgroups(MTLSize(width: (output.width + 7) / 8, height: (output.height + 7) / 8, depth: 1),
                                      threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        step(assets.glowGather, [glowScene, glowSmall])
        step(assets.glowHaze, [glowSmall, glowHaze])
        step(assets.glowBlend, [glowScene, glowHaze, glowMap])
        blur.endEncoding()
    }
}
